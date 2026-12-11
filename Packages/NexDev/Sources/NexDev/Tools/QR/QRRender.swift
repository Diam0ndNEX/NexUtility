import SwiftUI
import CoreGraphics
import Vision
#if canImport(UIKit)
import UIKit
#endif

/// The full picture of a code: background, margin, symbol, logo and caption, laid out in module units.
struct CodeLayout {
    let geometry: CodeGeometry
    var style: CodeStyle { geometry.style }

    var quietH: Double { Double(max(0, style.quietZone)) }
    var quietV: Double { geometry.matrix.isLinear ? Double(max(0, style.quietZone)) / 2 : Double(max(0, style.quietZone)) }

    var captionText: String {
        style.caption.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var captionHeight: Double {
        let lines = Double(max(1, captionText.components(separatedBy: "\n").count))
        return captionText.isEmpty ? 0 : max(2.5, geometry.symbolSize.width * 0.075) * (1 + (lines - 1) * 0.85) + quietV * 0.25
    }

    var totalSize: CGSize {
        let s = geometry.symbolSize
        return CGSize(width: s.width + quietH * 2, height: s.height + quietV * 2 + captionHeight)
    }

    var symbolOrigin: CGPoint {
        CGPoint(x: quietH, y: quietV + (style.captionBelow ? 0 : captionHeight))
    }

    var aspect: Double { totalSize.width / totalSize.height }

    func color(_ hex: String) -> Color { (RGBColor(hex: hex) ?? RGBColor(r: 0, g: 0, b: 0)).swiftUI }

    func foregroundShading(_ rect: CGRect) -> GraphicsContext.Shading {
        let a = color(style.foreground), b = color(style.foreground2)
        switch style.fill {
        case .solid: return .color(a)
        case .linear:
            let rad = style.gradientAngle * .pi / 180
            let c = CGPoint(x: rect.midX, y: rect.midY)
            let half = max(rect.width, rect.height) / 2
            let d = CGVector(dx: cos(rad) * half, dy: sin(rad) * half)
            return .linearGradient(Gradient(colors: [a, b]), startPoint: CGPoint(x: c.x - d.dx, y: c.y - d.dy),
                                   endPoint: CGPoint(x: c.x + d.dx, y: c.y + d.dy))
        case .radial:
            return .radialGradient(Gradient(colors: [a, b]), center: CGPoint(x: rect.midX, y: rect.midY),
                                   startRadius: 0, endRadius: max(rect.width, rect.height) * 0.72)
        }
    }

    func draw(in ctx: GraphicsContext, size: CGSize, logo: Image?) {
        let unit = min(size.width / totalSize.width, size.height / totalSize.height)
        if !style.transparentBackground {
            let bg = Path(roundedRect: CGRect(origin: .zero, size: size),
                          cornerRadius: style.cornerRadius / 100 * min(size.width, size.height) / 2, style: .continuous)
            ctx.fill(bg, with: .color(color(style.background)))
        }
        var c = ctx
        c.translateBy(x: symbolOrigin.x * unit, y: symbolOrigin.y * unit)
        c.scaleBy(x: unit, y: unit)
        let symbolRect = CGRect(origin: .zero, size: geometry.symbolSize)
        let shading = foregroundShading(symbolRect)
        c.fill(Path(geometry.dataPath), with: shading)
        let eyeShading: GraphicsContext.Shading = style.customEyeColor ? .color(color(style.eyeColor)) : shading
        c.fill(Path(geometry.eyeFramePath), with: eyeShading, style: FillStyle(eoFill: true))
        c.fill(Path(geometry.eyeBallPath), with: eyeShading)
        if let logo, let r = geometry.logoRect {
            if style.clearBehindLogo && !style.transparentBackground {
                c.fill(Path(roundedRect: r, cornerRadius: r.width * 0.18, style: .continuous), with: .color(color(style.background)))
            }
            let inset = style.clearBehindLogo ? r.width * 0.08 : 0
            c.draw(logo, in: r.insetBy(dx: inset, dy: inset))
        }
        if !captionText.isEmpty {
            let font = max(2.5, geometry.symbolSize.width * 0.075) * unit * 0.62
            let y = style.captionBelow
                ? (symbolOrigin.y + geometry.symbolSize.height + captionHeight / 2 + quietV * 0.25) * unit
                : (quietV + captionHeight / 2) * unit
            let text = Text(captionText).font(.system(size: font, weight: .semibold, design: .rounded))
                .foregroundStyle(style.fill == .solid ? color(style.foreground) : color(style.foreground2))
            ctx.draw(text, at: CGPoint(x: size.width / 2, y: y), anchor: .center)
        }
    }

    // MARK: SVG

    func svg(logoPNG: Data?) -> String {
        let t = totalSize
        let w = fmt(t.width), h = fmt(t.height)
        var s = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(w) \(h)\" width=\"\(fmt(t.width * 10))\" height=\"\(fmt(t.height * 10))\" shape-rendering=\"\(style.moduleShape == .square ? "crispEdges" : "geometricPrecision")\">\n"
        let o = symbolOrigin, sz = geometry.symbolSize
        var fillRef = style.foreground
        if style.fill != .solid {
            if style.fill == .linear {
                let rad = style.gradientAngle * .pi / 180
                let cx = o.x + sz.width / 2, cy = o.y + sz.height / 2, half = max(sz.width, sz.height) / 2
                s += "<defs><linearGradient id=\"g\" gradientUnits=\"userSpaceOnUse\" x1=\"\(fmt(cx - cos(rad) * half))\" y1=\"\(fmt(cy - sin(rad) * half))\" x2=\"\(fmt(cx + cos(rad) * half))\" y2=\"\(fmt(cy + sin(rad) * half))\"><stop offset=\"0\" stop-color=\"\(style.foreground)\"/><stop offset=\"1\" stop-color=\"\(style.foreground2)\"/></linearGradient></defs>\n"
            } else {
                s += "<defs><radialGradient id=\"g\" gradientUnits=\"userSpaceOnUse\" cx=\"\(fmt(o.x + sz.width / 2))\" cy=\"\(fmt(o.y + sz.height / 2))\" r=\"\(fmt(max(sz.width, sz.height) * 0.72))\"><stop offset=\"0\" stop-color=\"\(style.foreground)\"/><stop offset=\"1\" stop-color=\"\(style.foreground2)\"/></radialGradient></defs>\n"
            }
            fillRef = "url(#g)"
        }
        if !style.transparentBackground {
            let r = style.cornerRadius / 100 * min(t.width, t.height) / 2
            s += "<rect width=\"\(w)\" height=\"\(h)\" rx=\"\(fmt(r))\" fill=\"\(style.background)\"/>\n"
        }
        s += "<path fill=\"\(fillRef)\" d=\"\(SVGPath.data(geometry.dataPath, offset: o))\"/>\n"
        let eyeFill = style.customEyeColor ? style.eyeColor : fillRef
        let frame = SVGPath.data(geometry.eyeFramePath, offset: o)
        if !frame.isEmpty {
            s += "<path fill=\"\(eyeFill)\" fill-rule=\"evenodd\" d=\"\(frame)\"/>\n"
            s += "<path fill=\"\(eyeFill)\" d=\"\(SVGPath.data(geometry.eyeBallPath, offset: o))\"/>\n"
        }
        if let logoPNG, let r = geometry.logoRect {
            let rr = r.offsetBy(dx: o.x, dy: o.y)
            if style.clearBehindLogo && !style.transparentBackground {
                s += "<rect x=\"\(fmt(rr.minX))\" y=\"\(fmt(rr.minY))\" width=\"\(fmt(rr.width))\" height=\"\(fmt(rr.height))\" rx=\"\(fmt(rr.width * 0.18))\" fill=\"\(style.background)\"/>\n"
            }
            let i = style.clearBehindLogo ? rr.width * 0.08 : 0
            let ir = rr.insetBy(dx: i, dy: i)
            s += "<image x=\"\(fmt(ir.minX))\" y=\"\(fmt(ir.minY))\" width=\"\(fmt(ir.width))\" height=\"\(fmt(ir.height))\" href=\"data:image/png;base64,\(logoPNG.base64EncodedString())\"/>\n"
        }
        if !captionText.isEmpty {
            let fontSize = max(2.5, sz.width * 0.075) * 0.62
            let lines = captionText.components(separatedBy: "\n")
            let centerY = style.captionBelow ? o.y + sz.height + captionHeight / 2 + quietV * 0.25 : quietV + captionHeight / 2
            let firstY = centerY - Double(lines.count - 1) * fontSize * 1.2 / 2
            let color = style.fill == .solid ? style.foreground : style.foreground2
            for (i, line) in lines.enumerated() {
                s += "<text x=\"\(fmt(t.width / 2))\" y=\"\(fmt(firstY + Double(i) * fontSize * 1.2))\" font-family=\"-apple-system, Helvetica, Arial, sans-serif\" font-weight=\"600\" font-size=\"\(fmt(fontSize))\" text-anchor=\"middle\" dominant-baseline=\"central\" fill=\"\(color)\">\(xmlEscape(line))</text>\n"
            }
        }
        return s + "</svg>\n"
    }

    private func fmt(_ v: Double) -> String {
        let r = (v * 1000).rounded() / 1000
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    private func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// Draws a code at any size.
struct CodeImageView: View {
    let layout: CodeLayout
    var logo: Image?

    var body: some View {
        Canvas { ctx, size in layout.draw(in: ctx, size: size, logo: logo) }
            .aspectRatio(layout.aspect, contentMode: .fit)
    }
}

extension CodeStyle {
    var logoImage: Image? {
        #if canImport(UIKit)
        guard let d = logoPNG, let ui = UIImage(data: d) else { return nil }
        return Image(uiImage: ui)
        #else
        return nil
        #endif
    }
}

@MainActor
enum CodeExporter {
    /// Pixel size of the longer side.
    static func png(_ layout: CodeLayout, longSide: Double) -> Data? {
        guard let cg = cgImage(layout, longSide: longSide) else { return nil }
        #if canImport(UIKit)
        return UIImage(cgImage: cg).pngData()
        #else
        return nil
        #endif
    }

    static func cgImage(_ layout: CodeLayout, longSide: Double) -> CGImage? {
        let size = pixelSize(layout, longSide: longSide)
        let renderer = ImageRenderer(content: CodeImageView(layout: layout, logo: layout.style.logoImage)
            .frame(width: size.width, height: size.height))
        renderer.scale = 1
        renderer.isOpaque = !layout.style.transparentBackground && layout.style.cornerRadius == 0
        return renderer.cgImage
    }

    static func pixelSize(_ layout: CodeLayout, longSide: Double) -> CGSize {
        let t = layout.totalSize
        let k = longSide / max(t.width, t.height)
        return CGSize(width: (t.width * k).rounded(), height: (t.height * k).rounded())
    }

    /// Vector PDF, sized in points (long side in points).
    static func pdf(_ layout: CodeLayout, longSide: Double = 288) -> Data? {
        let size = pixelSize(layout, longSide: longSide)
        let renderer = ImageRenderer(content: CodeImageView(layout: layout, logo: layout.style.logoImage)
            .frame(width: size.width, height: size.height))
        let data = NSMutableData()
        renderer.render { s, draw in
            var box = CGRect(origin: .zero, size: s)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            pdf.beginPDFPage(nil)
            draw(pdf)
            pdf.endPDFPage()
            pdf.closePDF()
        }
        return data.length > 0 ? data as Data : nil
    }

    /// Reads the rendered code back with Vision, the way a phone camera would.
    nonisolated static func scan(_ image: CGImage) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let request = VNDetectBarcodesRequest()
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do { try handler.perform([request]) } catch { return [] }
            return (request.results ?? []).compactMap(\.payloadStringValue)
        }.value
    }
}
