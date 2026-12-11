import UIKit
import NexCore

/// Sample pictures for the UI tour (DemoMode), drawn on device into a temp folder.
enum ImageDemo {
    static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("NexMediaDemo", isDirectory: true) }

    /// A landscape "photo" and a chat-style screenshot with a phone number, email and card number.
    static func samples() -> [URL] {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let photo = folder.appendingPathComponent("Lake.jpg")
        let shot = folder.appendingPathComponent("Screenshot.png")
        if !FileManager.default.fileExists(atPath: photo.path) { try? landscape().jpegData(compressionQuality: 0.9)?.write(to: photo) }
        if !FileManager.default.fileExists(atPath: shot.path) { try? screenshot().pngData()?.write(to: shot) }
        return [photo, shot].filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func landscape(size: CGSize = CGSize(width: 1600, height: 1067)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let c = ctx.cgContext
            let sky = CGGradient(colorsSpace: ImageIOKit.sRGB, colors: [UIColor(red: 0.98, green: 0.62, blue: 0.35, alpha: 1).cgColor,
                                                                       UIColor(red: 0.36, green: 0.26, blue: 0.55, alpha: 1).cgColor] as CFArray,
                                 locations: [0, 1])!
            c.drawLinearGradient(sky, start: CGPoint(x: 0, y: size.height * 0.62), end: .zero, options: [])
            UIColor(red: 1, green: 0.85, blue: 0.55, alpha: 1).setFill()
            c.fillEllipse(in: CGRect(x: size.width * 0.62, y: size.height * 0.34, width: 170, height: 170))
            UIColor(red: 0.16, green: 0.14, blue: 0.3, alpha: 1).setFill()
            let hills = UIBezierPath()
            hills.move(to: CGPoint(x: 0, y: size.height * 0.62))
            hills.addCurve(to: CGPoint(x: size.width, y: size.height * 0.55), controlPoint1: CGPoint(x: size.width * 0.3, y: size.height * 0.4),
                           controlPoint2: CGPoint(x: size.width * 0.6, y: size.height * 0.7))
            hills.addLine(to: CGPoint(x: size.width, y: size.height)); hills.addLine(to: CGPoint(x: 0, y: size.height)); hills.close()
            hills.fill()
            let water = CGGradient(colorsSpace: ImageIOKit.sRGB, colors: [UIColor(red: 0.2, green: 0.35, blue: 0.6, alpha: 1).cgColor,
                                                                         UIColor(red: 0.05, green: 0.1, blue: 0.25, alpha: 1).cgColor] as CFArray,
                                   locations: [0, 1])!
            c.saveGState()
            c.clip(to: CGRect(x: 0, y: size.height * 0.72, width: size.width, height: size.height * 0.28))
            c.drawLinearGradient(water, start: CGPoint(x: 0, y: size.height * 0.72), end: CGPoint(x: 0, y: size.height), options: [])
            c.restoreGState()
        }
    }

    static func screenshot(size: CGSize = CGSize(width: 1179, height: 1400)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor(white: 0.07, alpha: 1).setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            let bubbles: [(String, Bool)] = [
                ("Hi! Here are the details for Friday.", false),
                ("Call me at +43 660 1234567", false),
                ("or mail anna.berger@example.com", false),
                ("Card for the deposit: 4111 1111 1111 1111", true),
                ("IBAN AT61 1904 3002 3457 3201", true),
                ("Address: Mariahilfer Strasse 1, 1060 Wien", false),
            ]
            var y: CGFloat = 120
            let font = UIFont.systemFont(ofSize: 46, weight: .regular)
            for (text, mine) in bubbles {
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
                let bounds = (text as NSString).boundingRect(with: CGSize(width: size.width - 220, height: 400), options: .usesLineFragmentOrigin,
                                                             attributes: attrs, context: nil)
                let w = bounds.width + 56, h = bounds.height + 40
                let x = mine ? size.width - w - 40 : 40
                (mine ? UIColor.systemBlue : UIColor(white: 0.22, alpha: 1)).setFill()
                UIBezierPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: 36).fill()
                (text as NSString).draw(with: CGRect(x: x + 28, y: y + 20, width: bounds.width + 2, height: bounds.height + 2),
                                        options: .usesLineFragmentOrigin, attributes: attrs, context: nil)
                y += h + 34
            }
        }
    }
}
