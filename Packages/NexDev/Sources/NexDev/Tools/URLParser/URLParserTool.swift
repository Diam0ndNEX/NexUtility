import SwiftUI
import NexCore
import NexUI

public struct URLParts: Equatable, Sendable {
    public var scheme = ""
    public var user = ""
    public var password = ""
    public var host = ""
    public var port = ""
    public var path = ""
    public var query: [QueryItem] = []
    public var fragment = ""

    public struct QueryItem: Equatable, Sendable, Identifiable {
        public var id = UUID()
        public var name: String
        public var value: String?
        public static func == (a: QueryItem, b: QueryItem) -> Bool { a.name == b.name && a.value == b.value }
    }

    public init() {}

    /// Splits a URL into decoded parts. Hosts keep IPv6 brackets off; encoded slashes in the path stay encoded.
    public init?(_ string: String) {
        let s = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, let c = URLComponents(string: s) ?? URLComponents(string: s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(["#", "%"])) ?? "") else { return nil }
        scheme = c.scheme ?? ""
        user = c.user ?? ""
        password = c.password ?? ""
        host = c.host ?? ""
        port = c.port.map(String.init) ?? ""
        path = c.path
        query = (c.queryItems ?? []).map { QueryItem(name: $0.name, value: $0.value) }
        fragment = c.fragment ?? ""
    }

    /// Rebuilds the URL, encoding each part as needed.
    public var string: String {
        var c = URLComponents()
        if !scheme.isEmpty { c.scheme = scheme }
        if !user.isEmpty { c.user = user }
        if !password.isEmpty { c.password = password }
        if !host.isEmpty { c.host = host }
        if let p = Int(port) { c.port = p }
        c.path = (!host.isEmpty && !path.isEmpty && !path.hasPrefix("/")) ? "/" + path : path
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.name, value: $0.value) } }
        if !fragment.isEmpty { c.fragment = fragment }
        return c.string ?? ""
    }
}

/// Developer › URL Parser and Builder.
public enum URLParserTool {
    public static let id = "developer.url-parser"
    public static let info = ToolInfo(
        id: id, title: "URL Parser and Builder",
        subtitle: "Split a URL into scheme, host, port, path, query and fragment, edit the parts, rebuild it",
        symbol: "link.badge.plus", category: .developer,
        keywords: ["url", "uri", "parse url", "query string", "parameters", "host", "port", "path", "fragment", "build url", "decode url"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { URLParserView() } }
}

struct URLParserView: View {
    @State private var input = DemoMode.isActive ? "https://user@example.com:8443/docs/path%20one/index.html?lang=de&q=n%C3%A4he&empty#section-2" : ""
    @State private var parts = URLParts()
    @State private var valid = false

    var body: some View {
        ToolScreen {
            TextField("Paste a URL", text: $input, axis: .vertical)
                .lineLimit(1...5).font(.callout.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                .keyboardType(.URL)
            HStack {
                Button("Paste") { if let s = Clipboard.string { input = s } }
                Spacer()
                if !input.isEmpty { Button("Clear", role: .destructive) { input = "" } }
            }
            .buttonStyle(.borderless)
        } result: {
            if input.isEmpty {
                HintText("Paste a URL to split it into editable parts.")
            } else if !valid {
                ErrorText("This isn't a URL I can read.")
            } else {
                Group {
                    field("Scheme", $parts.scheme)
                    field("User", $parts.user)
                    field("Password", $parts.password)
                    field("Host", $parts.host)
                    field("Port", $parts.port)
                    field("Path (decoded)", $parts.path)
                    field("Fragment", $parts.fragment)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Query parameters (\(parts.query.count))").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button { parts.query.append(.init(name: "", value: "")) } label: { Image(systemName: "plus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("Add parameter")
                    }
                    ForEach($parts.query) { $item in
                        HStack {
                            TextField("name", text: $item.name).font(.callout.monospaced())
                            Text("=").foregroundStyle(.secondary)
                            TextField("value", text: Binding(get: { item.value ?? "" }, set: { item.value = $0 })).font(.callout.monospaced())
                            Button { parts.query.removeAll { $0.id == item.id } } label: { Image(systemName: "minus.circle").foregroundStyle(.red) }
                                .buttonStyle(.borderless).accessibilityLabel("Remove parameter")
                        }
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    }
                }
                let rebuilt = parts.string
                ValueRow("Rebuilt URL", rebuilt)
                if let url = URL(string: rebuilt), ["http", "https"].contains(parts.scheme.lowercased()) {
                    Link(destination: url) { Label("Open in Safari", systemImage: "safari") }
                }
            }
        }
        .onChange(of: input, initial: true) {
            if let p = URLParts(input) { parts = p; valid = true } else { valid = false }
        }
    }

    private func field(_ label: String, _ binding: Binding<String>) -> some View {
        HStack {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            TextField("—", text: binding).font(.callout.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
        }
    }
}
