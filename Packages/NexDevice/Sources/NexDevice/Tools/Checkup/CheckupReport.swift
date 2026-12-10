import Foundation
import UIKit
import NexCore

/// The guided checkup's report as plain text and PDF.
public enum CheckupReport {
    public struct Line: Equatable, Sendable {
        public var title: String
        public var verdict: TestVerdict?
        public var note: String
        public var date: Date?
    }

    public static func lines(results: [String: TestRecord], tests: [HardwareTestInfo] = HardwareTests.all) -> [Line] {
        tests.map { t in
            let r = results[t.id]
            return Line(title: t.title, verdict: r?.verdict, note: r?.note ?? "", date: r?.date)
        }
    }

    public static func summary(_ lines: [Line]) -> String {
        let passed = lines.filter { $0.verdict == .passed }.count
        let failed = lines.filter { $0.verdict == .failed }.count
        let notRun = lines.filter { $0.verdict == nil }.count
        var parts = ["\(passed) passed", "\(failed) failed"]
        let other = lines.count - passed - failed - notRun
        if other > 0 { parts.append("\(other) skipped or not available") }
        if notRun > 0 { parts.append("\(notRun) not run") }
        return parts.joined(separator: ", ")
    }

    public static func text(device: String, date: Date, info: [InfoSection], lines: [Line]) -> String {
        var out = ["NexUtility device report", device, "Created \(date.formatted(date: .long, time: .shortened))", "",
                   "== Hardware tests ==", summary(lines)]
        for l in lines {
            let v = l.verdict?.title ?? "Not run"
            out.append("\(l.title): \(v)" + (l.note.isEmpty ? "" : " (\(l.note))"))
        }
        out.append("")
        out.append(InfoText.render(info))
        return out.joined(separator: "\n")
    }

    /// A4 PDF with a header, the test table and the info sections.
    @MainActor
    public static func pdf(device: String, date: Date, info: [InfoSection], lines: [Line], to url: URL) throws {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let margin: CGFloat = 44
        let renderer = UIGraphicsPDFRenderer(bounds: page)
        let title: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 22, weight: .bold)]
        let h2: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14, weight: .semibold)]
        let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10.5), .foregroundColor: UIColor.darkGray]
        let label: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10.5, weight: .medium)]
        try renderer.writePDF(to: url) { ctx in
            var y = margin
            func newPageIfNeeded(_ height: CGFloat) {
                if y + height > page.height - margin { ctx.beginPage(); y = margin }
            }
            func draw(_ s: String, _ attrs: [NSAttributedString.Key: Any], x: CGFloat = margin, width: CGFloat = page.width - 2 * margin) -> CGFloat {
                let str = NSAttributedString(string: s, attributes: attrs)
                let r = str.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil)
                str.draw(with: CGRect(x: x, y: y, width: width, height: ceil(r.height)), options: [.usesLineFragmentOrigin], context: nil)
                return ceil(r.height)
            }
            func row(_ l: String, _ v: String, color: UIColor = .darkGray) {
                var attrs = body
                attrs[.foregroundColor] = color
                let h = max(NSAttributedString(string: v, attributes: attrs).boundingRect(with: CGSize(width: 300, height: 2000), options: [.usesLineFragmentOrigin], context: nil).height, 13)
                newPageIfNeeded(h + 4)
                _ = draw(l, label, width: 200)
                _ = draw(v, attrs, x: margin + 210, width: page.width - 2 * margin - 210)
                y += ceil(h) + 4
            }
            ctx.beginPage()
            y += draw("NexUtility device report", title) + 4
            y += draw("\(device) · \(date.formatted(date: .long, time: .shortened))", body) + 18
            y += draw("Hardware tests", h2) + 4
            y += draw(summary(lines), body) + 8
            for l in lines {
                let color: UIColor = switch l.verdict {
                case .passed: .systemGreen
                case .failed: .systemRed
                default: .darkGray
                }
                row(l.title, (l.verdict?.title ?? "Not run") + (l.note.isEmpty ? "" : " · \(l.note)"), color: color)
            }
            for section in info {
                y += 14
                newPageIfNeeded(40)
                y += draw(section.title, h2) + 4
                for r in section.rows { row(r.label, r.value) }
            }
        }
    }
}
