import SwiftUI
import UniformTypeIdentifiers
import NexCore
import NexUI
#if canImport(UIKit)
import UIKit
#endif

extension RGBColor {
    var swiftUI: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }

    init(_ color: Color) {
        #if canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(r: Double(r), g: Double(g), b: Double(b), a: Double(a))
        #else
        self.init(r: 0, g: 0, b: 0)
        #endif
    }

    /// Black or white text, whichever reads better on this color.
    var readableText: Color { RGBColor.contrast(self, RGBColor(r: 1, g: 1, b: 1)) >= RGBColor.contrast(self, RGBColor(r: 0, g: 0, b: 0)) ? .white : .black }
}

/// Developer › Color Converter and Palette.
public enum ColorTool {
    public static let id = "developer.color"
    public static let info = ToolInfo(
        id: id, title: "Color Converter and Palette",
        subtitle: "HEX, RGB, HSL, CMYK, Lab, OKLCH, P3 and code; harmonies, shades, contrast check, color blindness, palettes",
        symbol: "paintpalette", category: .developer,
        keywords: ["color", "colour", "hex", "rgb", "hsl", "hsv", "cmyk", "lab", "oklch", "display p3", "picker", "eyedropper",
                   "palette", "harmony", "complementary", "contrast", "wcag", "accessibility", "color blind", "tints", "shades",
                   "css color", "swiftui color", "ase", "swatch"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ColorToolView() } }
}

struct ColorToolView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case formats = "Formats", harmony = "Harmony", scale = "Shades", contrast = "Contrast", vision = "Vision", palette = "Palette"
        var id: String { rawValue }
    }

    @AppStorage("dev.color.current") private var currentHex = "#22D3EE"
    @AppStorage("dev.color.palette") private var paletteHex = ""
    @AppStorage("dev.color.background") private var backgroundHex = "#0B0B0F"
    @State private var text = ""
    @State private var tab: Tab = .formats
    @State private var harmony: ColorHarmony = .complementary
    @State private var savingName = ""
    @State private var saving = false
    @State private var exportItem: ExportItem?
    @State private var stores = LibraryStores.shared

    private var color: RGBColor { RGBColor(hex: currentHex) ?? RGBColor(r: 0.13, g: 0.83, b: 0.93) }
    private var background: RGBColor { RGBColor(hex: backgroundHex) ?? RGBColor(r: 0, g: 0, b: 0) }
    private var palette: [String] { paletteHex.split(separator: ",").map(String.init).filter { RGBColor(hex: $0) != nil } }

    var body: some View {
        ToolScreen {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(color.swiftUI)
                    .frame(width: 84, height: 84)
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.15)))
                    .overlay { Text(color.hex).font(.caption.monospaced().weight(.semibold)).foregroundStyle(color.readableText) }
                    .accessibilityLabel("Current color \(color.hex), \(NamedColors.nearest(color).name)")
                VStack(alignment: .leading, spacing: 8) {
                    ColorPicker("Pick", selection: Binding(get: { color.swiftUI }, set: { currentHex = RGBColor($0).hex }), supportsOpacity: true)
                        .font(.subheadline.weight(.semibold))
                    let n = NamedColors.nearest(color)
                    Text(n.distance < 0.005 ? n.name : "close to \(n.name)").font(.caption).foregroundStyle(.secondary)
                    Button { addToPalette(color.hex) } label: { Label("Add to Palette", systemImage: "plus.square.on.square") }
                        .font(.caption).buttonStyle(.borderless)
                }
            }
            TextField("Type #hex, rgb(), hsl(), oklch() or a name", text: $text)
                .font(.callout.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                .onSubmit { apply() }
                .onChange(of: text) { if ColorFormatter.parse(text) != nil { apply() } }
            if !text.isEmpty && ColorFormatter.parse(text) == nil {
                Text("Not a color yet").font(.caption).foregroundStyle(.secondary)
            }
        } options: {
            Picker("Harmony", selection: $harmony) { ForEach(ColorHarmony.allCases) { Text($0.title).tag($0) } }
            ColorPicker("Contrast background", selection: Binding(get: { background.swiftUI }, set: { backgroundHex = RGBColor($0).hex }))
            Button { let t = currentHex; currentHex = backgroundHex; backgroundHex = t } label: {
                Label("Swap Color and Background", systemImage: "arrow.left.arrow.right")
            }
        } result: {
            Picker("Show", selection: $tab) { ForEach(Tab.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            switch tab {
            case .formats:
                let formats = ColorFormatter.all(color)
                ForEach(formats.indices, id: \.self) { i in ValueRow(formats[i].0, formats[i].1) }
                if !color.isInGamut { Text("Outside sRGB; shown clipped.").font(.caption).foregroundStyle(.orange) }
            case .harmony:
                swatchRow(harmony.colors(for: color))
            case .scale:
                let steps = ColorScale.steps(for: color)
                ForEach(steps.indices, id: \.self) { i in
                    let step = steps[i]
                    Button { currentHex = step.1.hex } label: {
                        HStack {
                            Text(step.0).font(.caption.monospaced()).frame(width: 34, alignment: .leading)
                            RoundedRectangle(cornerRadius: 6).fill(step.1.swiftUI).frame(height: 28)
                            Text(step.1.hex).font(.caption.monospaced()).frame(width: 74, alignment: .trailing)
                        }
                    }
                    .buttonStyle(.plain)
                }
                CopyButton(ColorScale.steps(for: color).map { "--color-\($0.0): \($0.1.hex);" }.joined(separator: "\n"), title: "Copy as CSS")
            case .contrast:
                contrastView
            case .vision:
                ForEach(VisionSimulation.allCases) { v in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(v.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            ForEach(Array(([color] + harmony.colors(for: color).dropFirst()).enumerated()), id: \.offset) { _, c in
                                RoundedRectangle(cornerRadius: 6).fill(v.apply(c).swiftUI).frame(height: 30)
                            }
                        }
                    }
                }
                Text("Simulations use the Machado 2009 model. Check that colors you rely on stay different.").font(.caption).foregroundStyle(.secondary)
            case .palette:
                paletteView
            }
        }
        .alert("Save Palette", isPresented: $saving) {
            TextField("Name", text: $savingName)
            Button("Save") {
                try? stores.savePreset(ColorPalette(name: savingName.isEmpty ? "Palette" : savingName, colors: palette),
                                       name: savingName.isEmpty ? "Palette" : savingName, toolID: ColorTool.id)
                savingName = ""
            }
            Button("Cancel", role: .cancel) {}
        }
        .fileExporter(isPresented: Binding(get: { exportItem != nil }, set: { if !$0 { exportItem = nil } }),
                      document: exportItem.map { BinaryDocument(data: $0.data) }, contentType: exportItem?.type ?? .data,
                      defaultFilename: exportItem?.name ?? "Palette") { _ in exportItem = nil }
    }

    struct ExportItem { let data: Data; let type: UTType; let name: String }

    private func apply() {
        if let c = ColorFormatter.parse(text) { currentHex = c.hex }
    }

    private func addToPalette(_ hex: String) {
        var p = palette
        if !p.contains(hex) { p.append(hex) }
        paletteHex = p.suffix(24).joined(separator: ",")
        Haptics.tap()
    }

    private func swatchRow(_ colors: [RGBColor]) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(Array(colors.enumerated()), id: \.offset) { _, c in
                    Button { currentHex = c.hex } label: {
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(c.swiftUI).frame(height: 64)
                            Text(c.hex).font(.caption2.monospaced())
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Copy \(c.hex)") { Clipboard.copy(c.hex) }
                        Button("Add to Palette") { addToPalette(c.hex) }
                    }
                }
            }
            HStack {
                CopyButton(colors.map(\.hex).joined(separator: ", "), title: "Copy All")
                Spacer()
                Button { colors.forEach { addToPalette($0.hex) } } label: { Label("Add All to Palette", systemImage: "plus") }
            }
            .buttonStyle(.borderless).font(.subheadline)
        }
    }

    @ViewBuilder private var contrastView: some View {
        let ratio = RGBColor.contrast(color, background)
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(background.swiftUI)
            .frame(height: 96)
            .overlay {
                VStack(spacing: 4) {
                    Text("Sample text Aa").font(.title2.weight(.semibold))
                    Text("Small body text for reading").font(.footnote)
                }
                .foregroundStyle(color.swiftUI)
            }
        HStack {
            Text(String(format: "%.2f : 1", ratio)).font(.title.weight(.bold).monospacedDigit())
            Spacer()
            Text("text \(color.hex) on \(background.hex)").font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow { Text(""); Text("AA").bold(); Text("AAA").bold() }
            GridRow { Text("Normal text"); pass(ratio >= 4.5); pass(ratio >= 7) }
            GridRow { Text("Large text (18pt+)"); pass(ratio >= 3); pass(ratio >= 4.5) }
            GridRow { Text("Icons and UI"); pass(ratio >= 3); Text("—").foregroundStyle(.secondary) }
        }
        .font(.callout)
        if ratio < 4.5 {
            let fix = suggestion()
            if let fix {
                Button { currentHex = fix.hex } label: {
                    Label("Use \(fix.hex) (\(String(format: "%.1f", RGBColor.contrast(fix, background))):1, passes AA)", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func pass(_ ok: Bool) -> some View {
        Label(ok ? "Pass" : "Fail", systemImage: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(ok ? .green : .red).labelStyle(.titleAndIcon)
    }

    /// Nearest lighter or darker version of the color that reaches 4.5:1 on the background.
    private func suggestion() -> RGBColor? {
        let base = color.oklch
        for step in 1...60 {
            for dir in [1.0, -1.0] {
                let l = base.l + dir * Double(step) * 0.01
                guard (0...1).contains(l) else { continue }
                let c = RGBColor(oklch: (l, base.c, base.h)).clamped
                if RGBColor.contrast(c, background) >= 4.5 { return c }
            }
        }
        return nil
    }

    @ViewBuilder private var paletteView: some View {
        let cols = palette.compactMap(RGBColor.init(hex:))
        if cols.isEmpty {
            HintText("Add colors with “Add to Palette”, from harmonies or shades. Saved palettes sync with your other device.")
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 6)], spacing: 6) {
                ForEach(Array(cols.enumerated()), id: \.offset) { i, c in
                    Button { currentHex = c.hex } label: {
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 8).fill(c.swiftUI).frame(height: 44)
                            Text(c.hex).font(.system(size: 9, design: .monospaced))
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Remove", role: .destructive) {
                            var p = palette; p.remove(at: i); paletteHex = p.joined(separator: ",")
                        }
                    }
                }
            }
            let pal = ColorPalette(name: "NexUtility Palette", colors: palette)
            HStack(spacing: 14) {
                Button("Save") { saving = true }
                Menu("Export") {
                    Button("Adobe Swatch (.ase)") { exportItem = ExportItem(data: pal.ase, type: UTType(filenameExtension: "ase") ?? .data, name: "Palette.ase") }
                    Button("JSON") { exportItem = ExportItem(data: Data(pal.json.utf8), type: .json, name: "Palette.json") }
                    Button("CSS variables") { exportItem = ExportItem(data: Data(pal.css.utf8), type: .plainText, name: "palette.css") }
                    Button("Swatch image (PNG)") { if let png = swatchPNG(cols) { exportItem = ExportItem(data: png, type: .png, name: "Palette.png") } }
                }
                CopyButton(palette.joined(separator: ", "), title: "Copy")
                Spacer()
                Button("Clear", role: .destructive) { paletteHex = "" }
            }
            .buttonStyle(.borderless).font(.subheadline)
        }
        let saved = stores.presets(for: ColorTool.id)
        if !saved.isEmpty {
            Text("Saved palettes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(saved) { p in
                if let pal = LibraryStores.decodeOptions(ColorPalette.self, from: p.optionsJSON) {
                    Button { paletteHex = pal.colors.joined(separator: ",") } label: {
                        HStack {
                            Text(p.name)
                            Spacer()
                            HStack(spacing: 2) {
                                ForEach(Array(pal.rgbColors.prefix(8).enumerated()), id: \.offset) { _, c in
                                    RoundedRectangle(cornerRadius: 3).fill(c.swiftUI).frame(width: 16, height: 16)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions { Button("Delete", role: .destructive) { stores.presets.delete(id: p.id) } }
                }
            }
        }
    }

    @MainActor private func swatchPNG(_ cols: [RGBColor]) -> Data? {
        let view = VStack(spacing: 0) {
            ForEach(Array(cols.enumerated()), id: \.offset) { _, c in
                HStack {
                    Text(c.hex).font(.system(size: 22, weight: .semibold, design: .monospaced)).foregroundStyle(c.readableText)
                    Spacer()
                    let rgb = c.rgb255
                    Text("RGB \(rgb.0) \(rgb.1) \(rgb.2)").font(.system(size: 16, design: .monospaced)).foregroundStyle(c.readableText.opacity(0.8))
                }
                .padding(.horizontal, 24)
                .frame(width: 600, height: 90)
                .background(c.swiftUI)
            }
        }
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        #if canImport(UIKit)
        return renderer.uiImage?.pngData()
        #else
        return nil
        #endif
    }
}
