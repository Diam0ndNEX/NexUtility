import SwiftUI
import Photos
import NexCore
import NexUI

/// Media › Photo Cleaner.
public enum PhotoCleanerTool {
    public static let id = "media.photo-cleaner"
    public static let info = ToolInfo(
        id: id,
        title: "Photo Cleaner",
        subtitle: "Find duplicate and similar photos, screenshots, blurry shots, bursts and large videos, then review what to delete",
        symbol: "sparkles.rectangle.stack",
        category: .media,
        keywords: ["cleaner", "clean up", "duplicates", "duplicate photos", "similar", "screenshots", "blurry", "bursts",
                   "large videos", "free space", "storage", "photo library"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { PhotoCleanerView() } }
}

struct PhotoCleanerView: View {
    @State private var options = PhotoCleanerScan.Options()
    @State private var report: CleanerReport?
    @State private var selected: Set<String> = []
    @State private var selectedBytes: Int64 = 0
    @State private var error: String?
    @State private var deleting = false
    @State private var message: String?

    var body: some View {
        ToolScreen(runTitle: "Scan library", canRun: !options.categories.isEmpty, run: { await scan() }) {
            Text("Scans your photo library on this device. Nothing is deleted until you review the results and confirm; deleted items stay in Recently Deleted for 30 days.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(CleanerCategory.allCases) { c in
                Toggle(isOn: Binding(get: { options.categories.contains(c) },
                                     set: { if $0 { options.categories.insert(c) } else { options.categories.remove(c) } })) {
                    Label(c.title, systemImage: c.symbol)
                }
            }
        } options: {
            Picker("Photos to scan", selection: $options.scope) {
                ForEach(PhotoCleanerScan.Scope.allCases) { Text($0.title).tag($0) }
            }
            if options.categories.contains(.similar) {
                Picker("Match", selection: $options.strictness) {
                    ForEach(PhotoCleanerScan.Strictness.allCases) { Text($0.title).tag($0) }
                }
            }
            if options.categories.contains(.blurry) {
                ValueSlider("Blur sensitivity", value: $options.blurThreshold, in: 20...150, step: 5) { "\(Int($0))" }
            }
            if options.categories.contains(.largeVideos) {
                Picker("Videos from", selection: $options.videoMinMB) {
                    ForEach([50, 100, 200, 500, 1000], id: \.self) { Text(ByteCountFormatter.string(fromByteCount: Int64($0) * 1_000_000, countStyle: .file)).tag($0) }
                }
            }
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: PhotoCleanerTool.id)
            if let message { Label(message, systemImage: "checkmark.circle").foregroundStyle(.green) }
            if let report {
                if report.groups.isEmpty {
                    ContentUnavailableView("Nothing to clean", systemImage: "checkmark.seal",
                                           description: Text("Scanned \(report.scanned) photos."))
                } else {
                    deleteBar
                    ForEach(CleanerCategory.allCases) { c in
                        let groups = report.groups(c)
                        if !groups.isEmpty { CleanerSection(category: c, groups: groups, selected: $selected) }
                    }
                }
            }
        }
        .task(id: selected) {
            let ids = Array(selected)
            selectedBytes = await Task.detached(priority: .utility) { PhotoAssetSize.bytes(ids: ids) }.value
        }
    }

    private var deleteBar: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("\(selected.count) selected").font(.headline)
                if selectedBytes > 0 {
                    Text("About \(ByteCountFormatter.string(fromByteCount: selectedBytes, countStyle: .file))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(role: .destructive) { Task { await delete() } } label: {
                if deleting { ProgressView() } else { Label("Delete", systemImage: "trash") }
            }
            .buttonStyle(.borderedProminent)
            .disabled(selected.isEmpty || deleting)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func scan() async {
        error = nil; message = nil; report = nil; selected = []
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            error = "NexUtility needs access to your photos to scan them. Allow it in Settings › Privacy › Photos."
            return
        }
        do {
            let r = try await JobRunner.shared.run(PhotoCleanerScan(), options: options, title: "Photo library scan", background: true) { r in
                let n = r.groups.reduce(0) { $0 + $1.suggested.count }
                return JobSummary("Found \(r.groups.count) groups, \(n) suggested to remove")
            }
            report = r
            selected = r.groups.reduce(into: Set<String>()) { $0.formUnion($1.suggested) }
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    private func delete() async {
        let ids = Array(selected)
        guard !ids.isEmpty else { return }
        deleting = true
        defer { deleting = false }
        do {
            // iOS asks for confirmation itself; items go to Recently Deleted.
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil))
            }
            let gone = Set(ids)
            if var r = report {
                r.groups = r.groups.compactMap { g in
                    let left = g.assetIDs.filter { !gone.contains($0) }
                    guard left.count > (g.category == .similar || g.category == .bursts ? 1 : 0) else { return nil }
                    return CleanerGroup(id: g.id, category: g.category, assetIDs: left, suggested: g.suggested.subtracting(gone),
                                        bytes: g.bytes, labels: g.labels)
                }
                report = r
            }
            selected.subtract(gone)
            message = "Moved \(ids.count) item\(ids.count == 1 ? "" : "s") to Recently Deleted."
            Haptics.success()
        } catch {
            // Tapping "Don't Allow" in the system prompt lands here too.
            self.error = (error as NSError).code == 3072 ? nil : error.localizedDescription
        }
    }
}

struct CleanerSection: View {
    let category: CleanerCategory
    let groups: [CleanerGroup]
    @Binding var selected: Set<String>
    @State private var expanded = true

    private var all: [String] { groups.flatMap(\.assetIDs) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { withAnimation { expanded.toggle() } } label: {
                    Label("\(category.title) (\(all.count))", systemImage: category.symbol).font(.headline)
                }
                .buttonStyle(.plain)
                Spacer()
                let allSelected = all.allSatisfy(selected.contains)
                Button(allSelected ? "Deselect all" : "Select all") {
                    if allSelected { selected.subtract(all) } else { selected.formUnion(all) }
                }
                .font(.caption)
            }
            if expanded {
                ForEach(groups.prefix(category == .similar || category == .bursts ? 200 : 1)) { g in
                    AssetGrid(group: g, selected: $selected)
                    if category == .similar || category == .bursts { Divider() }
                }
            }
        }
    }
}

struct AssetGrid: View {
    let group: CleanerGroup
    @Binding var selected: Set<String>
    @State private var limit = 60

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 4)], spacing: 4) {
            ForEach(group.assetIDs.prefix(limit), id: \.self) { id in
                AssetCell(id: id, label: group.labels[id], isSelected: selected.contains(id))
                    .onTapGesture { if selected.contains(id) { selected.remove(id) } else { selected.insert(id) } }
            }
        }
        if group.assetIDs.count > limit {
            Button("Show \(min(60, group.assetIDs.count - limit)) more") { limit += 60 }.font(.caption)
        }
    }
}

struct AssetCell: View {
    let id: String
    let label: String?
    let isSelected: Bool
    @State private var image: UIImage?

    var body: some View {
        Color.secondary.opacity(0.15)
            .aspectRatio(1, contentMode: .fit)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(isSelected ? .red : .white).shadow(radius: 2).padding(4)
            }
            .overlay(alignment: .bottomLeading) {
                if let label {
                    Text(label).font(.caption2.weight(.semibold)).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white).padding(4)
                }
            }
            .overlay { if isSelected { RoundedRectangle(cornerRadius: 8).stroke(.red, lineWidth: 2) } }
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel(label ?? "Photo")
            .accessibilityValue(isSelected ? "Selected for deletion" : "Kept")
            .accessibilityAddTraits(.isButton)
            .task(id: id) { image = await Self.thumbnail(id) }
    }

    static func thumbnail(_ id: String) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.isNetworkAccessAllowed = true
        options.resizeMode = .fast
        return await withCheckedContinuation { c in
            var done = false
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 220, height: 220), contentMode: .aspectFill,
                                                  options: options) { img, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                guard !done, !degraded || img == nil else { return }
                done = true
                c.resume(returning: img)
            }
        }
    }
}
