import SwiftUI
import MapKit
import NexCore
import NexUI

/// Media › Metadata Viewer and Stripper.
public enum MetadataTool {
    public static let id = "media.metadata"
    public static let info = ToolInfo(
        id: id,
        title: "Metadata Viewer and Cleaner",
        subtitle: "See every EXIF, GPS and IPTC field; remove location or edit dates, place and captions",
        symbol: "info.square",
        category: .media,
        keywords: ["exif", "metadata", "gps", "location", "strip", "remove", "privacy", "iptc", "xmp", "date taken",
                   "camera", "lens", "time shift", "clean", "geotag", "video metadata"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { MetadataView() } }

    static var builtInPresets: [(String, ImageMetadata.Changes)] {
        var privacy = ImageMetadata.Changes(); privacy.policy = .stripPrivate
        var all = ImageMetadata.Changes(); all.policy = .stripAll
        var loc = ImageMetadata.Changes(); loc.policy = .stripLocation
        return [("Privacy clean (location, device, owner)", privacy), ("Remove everything", all), ("Remove location only", loc)]
    }
}

struct MetadataView: View {
    @State private var urls: [URL] = []
    @State private var selected: URL?
    @State private var report: MetadataReport?
    @State private var changes: ImageMetadata.Changes = {
        var c = ImageMetadata.Changes(); c.policy = .stripPrivate; return c
    }()
    @State private var editDate = false
    @State private var date = Date()
    @State private var shift = false
    @State private var shiftHours = 0
    @State private var shiftMinutes = 0
    @State private var editLocation = false
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var editText = false
    @State private var title = ""
    @State private var caption = ""
    @State private var keywords = ""
    @State private var copyright = ""
    @State private var author = ""
    @State private var results: [ImageResult] = []
    @State private var error: String?
    @State private var filter = ""

    var body: some View {
        ToolScreen(runTitle: urls.count > 1 ? "Save \(urls.count) Clean Copies" : "Save Clean Copy", canRun: !urls.isEmpty, run: { await run() }) {
            ImagePickerBar(urls: $urls, kinds: [.images, .videos]) { results = [] }
            ImageStrip(urls: $urls) { results = [] }
            if urls.count > 1 {
                Picker("Inspect", selection: $selected) {
                    ForEach(urls, id: \.self) { Text($0.lastPathComponent).tag(URL?.some($0)) }
                }
            }
            if urls.isEmpty {
                Text("Pick photos or videos to see what they reveal: location, camera, dates and more.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let report { reportView(report) }
        } options: {
            PresetMenu(toolID: MetadataTool.id, builtIn: MetadataTool.builtInPresets, options: $changes)
            Picker("Remove", selection: $changes.policy) {
                ForEach(MetadataPolicy.allCases) { Text($0 == .keep ? "Nothing" : $0.title).tag($0) }
            }
            Text(changes.policy.detail).font(.caption).foregroundStyle(.secondary)
            OptionGroup("Edit photos") {
                Toggle("Set date taken", isOn: $editDate)
                if editDate { DatePicker("Date", selection: $date) }
                Toggle("Shift dates (wrong camera clock)", isOn: $shift)
                if shift {
                    Stepper("Hours: \(shiftHours > 0 ? "+" : "")\(shiftHours)", value: $shiftHours, in: -48...48)
                    Stepper("Minutes: \(shiftMinutes > 0 ? "+" : "")\(shiftMinutes)", value: $shiftMinutes, in: -59...59)
                }
                Toggle("Set location", isOn: $editLocation)
                if editLocation {
                    TextField("Latitude, e.g. 48.2082", text: $latitude).keyboardType(.numbersAndPunctuation)
                    TextField("Longitude, e.g. 16.3738", text: $longitude).keyboardType(.numbersAndPunctuation)
                    if let c = report?.coordinate {
                        Button("Use this photo's location") { latitude = String(format: "%.6f", c.latitude); longitude = String(format: "%.6f", c.longitude) }
                    }
                }
                Toggle("Title, caption, keywords, copyright", isOn: $editText)
                if editText {
                    TextField("Title", text: $title)
                    TextField("Caption", text: $caption, axis: .vertical)
                    TextField("Keywords, comma separated", text: $keywords)
                    TextField("Copyright", text: $copyright)
                    TextField("Author", text: $author)
                }
            }
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: MetadataTool.id)
            ImageResultsView(results)
            if results.isEmpty && error == nil {
                Text("Copies are written to NexUtility Output › Cleaned. Photos are rewritten without re-compressing when the format allows; videos are copied without re-encoding.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .acceptsFileDrops { urls.append(contentsOf: $0.filter { !urls.contains($0) }) }
        .onAppear { if DemoMode.isActive && urls.isEmpty { urls = Array(ImageDemo.samples().prefix(1)) } }
        .onChange(of: urls) { if selected == nil || !urls.contains(selected!) { selected = urls.first } }
        .task(id: selected) { await load() }
    }

    @ViewBuilder private func reportView(_ r: MetadataReport) -> some View {
        if r.privateItems.isEmpty {
            Label("No location, device or owner data found.", systemImage: "checkmark.shield.fill").foregroundStyle(.green)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Label("This file reveals:", systemImage: "exclamationmark.shield.fill").foregroundStyle(.orange).font(.subheadline.weight(.semibold))
                ForEach(r.privateItems, id: \.self) { Text("• \($0)").font(.callout) }
            }
        }
        if let c = r.coordinate {
            let coord = CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude)
            Map(initialPosition: .region(MKCoordinateRegion(center: coord, latitudinalMeters: 3000, longitudinalMeters: 3000))) {
                Marker(selected?.lastPathComponent ?? "Photo", coordinate: coord)
            }
            .frame(height: 200)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .id("\(c.latitude),\(c.longitude)")
        }
        ForEach(r.summary) { f in
            LabeledContent(f.key) { Text(f.value).multilineTextAlignment(.trailing).textSelection(.enabled) }
        }
        DisclosureGroup("All fields (\(r.groups.reduce(0) { $0 + $1.fields.count }))") {
            TextField("Filter", text: $filter).autocorrectionDisabled().textInputAutocapitalization(.never)
            ForEach(r.groups) { g in
                let fields = g.fields.filter { filter.isEmpty || $0.key.localizedCaseInsensitiveContains(filter) || $0.value.localizedCaseInsensitiveContains(filter) }
                if !fields.isEmpty {
                    Text(g.title).font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(fields) { f in ValueRow(f.key, f.value) }
                }
            }
            Button("Copy All as Text") {
                Clipboard.copy(r.groups.flatMap { g in g.fields.map { "\(g.title) › \($0.key): \($0.value)" } }.joined(separator: "\n"))
                Haptics.success()
            }
        }
    }

    private func load() async {
        guard let url = selected else { report = nil; return }
        if ImageTypes.isImage(url) {
            report = await Task.detached(priority: .userInitiated) {
                SecurityScoped.access(url) { MetadataReader.imageReport(ImageIOKit.properties(url: url), url: url) }
            }.value
        } else {
            report = await MetadataReader.avReport(url)
        }
    }

    private func buildChanges() throws -> ImageMetadata.Changes {
        var c = changes
        c.dateTaken = editDate ? date : nil
        c.shiftSeconds = shift ? Double(shiftHours * 3600 + shiftMinutes * 60) : nil
        if editLocation {
            guard let lat = Double(latitude.replacingOccurrences(of: ",", with: ".")),
                  let lon = Double(longitude.replacingOccurrences(of: ",", with: ".")),
                  ImageMetadata.Coordinate(latitude: lat, longitude: lon).isValid else {
                throw JobFailure("Enter a latitude between −90 and 90 and a longitude between −180 and 180.")
            }
            c.location = .init(latitude: lat, longitude: lon)
        } else { c.location = nil }
        if editText {
            c.title = title.isEmpty ? nil : title
            c.caption = caption.isEmpty ? nil : caption
            let k = keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            c.keywords = k.isEmpty ? nil : k
            c.copyright = copyright.isEmpty ? nil : copyright
            c.author = author.isEmpty ? nil : author
        } else { c.title = nil; c.caption = nil; c.keywords = nil; c.copyright = nil; c.author = nil }
        return c
    }

    private func run() async {
        error = nil; results = []
        do {
            let c = try buildChanges()
            results = try await JobRunner.shared.run(MetadataOperation(urls: urls), options: c,
                                                     title: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files") {
                JobSummary("Wrote \($0.count) clean cop\($0.count == 1 ? "y" : "ies")", outputs: $0.map(\.output))
            }
            Haptics.success()
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}
