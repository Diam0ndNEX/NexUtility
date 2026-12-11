import SwiftUI
import UIKit
import NexCore
import NexUI

/// Device › Installed Fonts.
public enum FontsTool {
    public static let id = "device.fonts"
    public static let info = ToolInfo(
        id: id, title: "Installed Fonts",
        subtitle: "Every font on this device with a live preview of your own text",
        symbol: "textformat", category: .device,
        keywords: ["fonts", "typeface", "font family", "postscript name", "preview", "typography", "installed fonts"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { FontsView() } }
}

public struct FontFamily: Identifiable, Equatable, Sendable {
    public var name: String
    public var faces: [String]
    public var id: String { name }

    /// All families with their PostScript face names, sorted. Filters by family or face name.
    @MainActor public static func all(matching query: String = "") -> [FontFamily] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return UIFont.familyNames.sorted().compactMap { family in
            let faces = UIFont.fontNames(forFamilyName: family).sorted()
            guard q.isEmpty || family.localizedCaseInsensitiveContains(q) || faces.contains(where: { $0.localizedCaseInsensitiveContains(q) }) else { return nil }
            return FontFamily(name: family, faces: faces)
        }
    }
}

struct FontsView: View {
    @State private var query = ""
    @State private var sample = "The quick brown fox jumps over the lazy dog 0123456789"
    @State private var size: Double = 20
    @State private var families: [FontFamily] = []

    var body: some View {
        List {
            Section {
                TextField("Sample text", text: $sample, axis: .vertical).lineLimit(1...3)
                HStack {
                    Image(systemName: "textformat.size.smaller")
                    Slider(value: $size, in: 10...60)
                    Image(systemName: "textformat.size.larger")
                }
            } footer: {
                Text("\(families.count) families, \(families.reduce(0) { $0 + $1.faces.count }) fonts").monospacedDigit()
            }
            ForEach(families) { family in
                NavigationLink {
                    FontFamilyDetail(family: family, sample: sample, size: size)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(family.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Text("\(family.faces.count)").font(.caption2).foregroundStyle(.tertiary)
                        }
                        Text(sample.isEmpty ? family.name : sample)
                            .font(.custom(family.faces.first ?? family.name, size: size))
                            .lineLimit(2)
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search fonts")
        .onAppear { families = FontFamily.all(matching: query) }
        .onChange(of: query) { families = FontFamily.all(matching: query) }
    }
}

struct FontFamilyDetail: View {
    let family: FontFamily
    @State var sample: String
    @State var size: Double

    var body: some View {
        List {
            Section {
                TextField("Sample text", text: $sample, axis: .vertical).lineLimit(1...4)
                Slider(value: $size, in: 10...80)
            }
            ForEach(family.faces, id: \.self) { face in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(face).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        Spacer()
                        CopyButton(face).labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                    Text(sample).font(.custom(face, size: size))
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle(family.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
