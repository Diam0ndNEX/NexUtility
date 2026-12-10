import SwiftUI
import NexCore
import NexUI

/// Media › Image Color Extractor.
public enum ColorExtractTool {
    public static let id = "media.color-extract"
    public static let info = ToolInfo(
        id: id,
        title: "Image Color Extractor",
        subtitle: "Pick any pixel's colour and extract a 3 to 12 colour palette from a photo",
        symbol: "eyedropper.halffull",
        category: .media,
        keywords: ["color", "colour", "palette", "eyedropper", "picker", "hex", "rgb", "hsl", "swatch", "dominant", "extract", "theme"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ColorExtractView() } }
}

struct ColorExtractView: View {
    @State private var urls: [URL] = []
    @State private var image: UIImage?
    @State private var sample: PixelSample?
    @State private var count = 6.0
    @State private var palette: [PaletteColor] = []
    @State private var pickPoint: CGPoint?
    @State private var picked: RGB?
    @State private var cardURL: URL?
    @State private var error: String?

    var body: some View {
        ToolScreen {
            ImagePickerBar(urls: $urls, multiple: false, kinds: [.images, .pdf])
            if let image {
                GeometryReader { geo in
                    let fitted = fittedRect(image.size, in: geo.size)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: image).resizable().scaledToFit().frame(width: geo.size.width, height: geo.size.height)
                        if let p = pickPoint {
                            Loupe(color: picked.map { Color(hex: $0.hex) } ?? .clear)
                                .position(x: fitted.minX + p.x * fitted.width, y: fitted.minY + p.y * fitted.height)
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        let u = CGPoint(x: (v.location.x - fitted.minX) / fitted.width, y: (v.location.y - fitted.minY) / fitted.height)
                        guard (0...1).contains(u.x), (0...1).contains(u.y) else { return }
                        pickPoint = u
                        picked = sample?.color(atUnit: u, radius: 1)
                    }.onEnded { _ in Haptics.tap() })
                }
                .frame(height: 340)
                .accessibilityLabel("Image. Drag to pick a colour.")
                Text("Touch and drag on the image to pick a colour.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Pick a photo, screenshot or design to sample its colours.").font(.callout).foregroundStyle(.secondary)
            }
        } options: {
            ValueSlider("Palette colours", value: $count, in: 3...12)
        } result: {
            if let error { ErrorText(error) }
            if let picked { ColorDetail(title: "Picked colour", rgb: picked) }
            if !palette.isEmpty {
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ForEach(palette) { c in
                            Rectangle().fill(Color(hex: c.rgb.hex))
                                .frame(width: geo.size.width * c.share)
                                .onTapGesture { Clipboard.copy(c.rgb.hex); Haptics.success() }
                                .accessibilityLabel("\(c.rgb.hex), \(Int((c.share * 100).rounded())) percent")
                        }
                    }
                }
                .frame(height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                ForEach(palette) { c in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 8).fill(Color(hex: c.rgb.hex)).frame(width: 36, height: 36)
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.15)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.rgb.hex).font(.body.monospaced().weight(.semibold))
                            let (r, g, b) = c.rgb.bytes
                            Text("RGB \(r), \(g), \(b) · \(Int((c.share * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        CopyButton(c.rgb.hex).labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                HStack {
                    Menu {
                        Button("HEX list") { Clipboard.copy(palette.map(\.rgb.hex).joined(separator: "\n")) }
                        Button("CSS variables") { Clipboard.copy(ColorExtractor.css(palette.map(\.rgb))) }
                        Button("JSON") { Clipboard.copy(ColorExtractor.json(palette)) }
                    } label: { Label("Copy As", systemImage: "doc.on.doc") }
                    Spacer()
                    if let cardURL {
                        ShareLink(item: cardURL) { Label("Swatch Card", systemImage: "square.and.arrow.up") }
                    }
                }
                .buttonStyle(.borderless)
            }
        }
        .acceptsFileDrops { urls = Array($0.prefix(1)) }
        .onAppear { if DemoMode.isActive && urls.isEmpty { urls = Array(ImageDemo.samples().prefix(1)) } }
        .task(id: urls.first) { await load() }
        .task(id: count) { await extract() }
    }

    private func fittedRect(_ size: CGSize, in box: CGSize) -> CGRect {
        let s = min(box.width / max(size.width, 1), box.height / max(size.height, 1))
        let w = size.width * s, h = size.height * s
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    private func load() async {
        error = nil; picked = nil; pickPoint = nil; palette = []; cardURL = nil
        guard let url = urls.first else { image = nil; sample = nil; return }
        let loaded = await Task.detached(priority: .userInitiated) { () -> (UIImage, PixelSample)? in
            guard let item = ImageItem.expand([url]).first, let cg = try? item.load(maxPixel: 1600) else { return nil }
            return (UIImage(cgImage: cg), PixelSample(cg, maxSide: 1024))
        }.value
        guard let loaded else { error = "This image can't be opened."; image = nil; return }
        image = loaded.0; sample = loaded.1
        await extract()
    }

    private func extract() async {
        guard let sample else { return }
        let k = Int(count)
        let small = await Task.detached(priority: .userInitiated) { () -> ([PaletteColor], URL?) in
            // Re-sample small for clustering speed.
            let pal = ColorExtractor.palette(from: Self.downsample(sample), count: k)
            var url: URL?
            if let card = try? ColorExtractor.swatchCard(pal.map(\.rgb)),
               let data = try? ImageIOKit.encode(card, as: .png) {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NexPalette", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let u = dir.appendingPathComponent("Palette.png")
                if (try? data.write(to: u)) != nil { url = u }
            }
            return (pal, url)
        }.value
        palette = small.0
        cardURL = small.1
    }

    /// Every n-th pixel so clustering runs on about 10,000 points.
    nonisolated static func downsample(_ s: PixelSample) -> PixelSample { s.strided(maxPixels: 10_000) }
}

extension PixelSample {
    /// A smaller sample taking every n-th pixel (fast palette extraction from a big sample).
    func strided(maxPixels: Int) -> PixelSample {
        let step = max(1, Int((Double(width * height) / Double(maxPixels)).squareRoot().rounded(.up)))
        guard step > 1 else { return self }
        let w = width / step, h = height / step
        var out = [UInt8](); out.reserveCapacity(w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let i = ((y * step) * width + x * step) * 4
            out.append(contentsOf: rgba[i..<(i + 4)])
        } }
        return PixelSample(width: w, height: h, rgba: out)
    }

    init(width: Int, height: Int, rgba: [UInt8]) { self.width = width; self.height = height; self.rgba = rgba }
}

/// HEX, RGB, HSL and a large swatch, each copyable.
struct ColorDetail: View {
    let title: String
    let rgb: RGB
    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 12).fill(Color(hex: rgb.hex)).frame(width: 64, height: 64)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.15)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(rgb.hex).font(.title3.monospaced().weight(.semibold))
            }
            Spacer()
            CopyButton(rgb.hex).labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        let (r, g, b) = rgb.bytes
        let hsl = rgb.hsl
        ValueRow("RGB", "rgb(\(r), \(g), \(b))")
        ValueRow("HSL", "hsl(\(Int(hsl.h.rounded())), \(Int(hsl.s.rounded()))%, \(Int(hsl.l.rounded()))%)")
    }
}

/// A magnifier ring showing the picked colour.
struct Loupe: View {
    let color: Color
    var body: some View {
        ZStack {
            Circle().fill(color).frame(width: 54, height: 54)
            Circle().strokeBorder(.white, lineWidth: 3).frame(width: 54, height: 54)
            Circle().strokeBorder(.black.opacity(0.4), lineWidth: 1).frame(width: 58, height: 58)
            Image(systemName: "plus").font(.caption2.bold()).foregroundStyle(.white).shadow(radius: 1)
        }
        .offset(y: -48)
        .shadow(radius: 4)
    }
}
