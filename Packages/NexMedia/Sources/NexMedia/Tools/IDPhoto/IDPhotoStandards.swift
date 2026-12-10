import Foundation

/// A passport or ID photo specification. Sizes in millimetres; head = chin to top of hair.
public struct IDPhotoStandard: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var widthMM: Double
    public var heightMM: Double
    public var headMinMM: Double
    public var headMaxMM: Double
    /// Share of the free space above the head (the rest is below the chin).
    public var topShare: Double
    public var note: String

    public var headTargetMM: Double { (headMinMM + headMaxMM) / 2 }
    public var sizeText: String {
        widthMM == heightMM && abs(widthMM - 50.8) < 0.5 ? "2 × 2 in (51 × 51 mm)"
            : "\(Self.mm(widthMM)) × \(Self.mm(heightMM)) mm"
    }
    static func mm(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

    public func pixels(dpi: Double) -> (width: Int, height: Int) {
        (Int((widthMM / 25.4 * dpi).rounded()), Int((heightMM / 25.4 * dpi).rounded()))
    }
}

public enum IDPhotoStandards {
    /// Official sizes (ICAO 9303 based). Head height ranges from each authority's photo guidelines.
    public static let all: [IDPhotoStandard] = [
        IDPhotoStandard(id: "at", name: "Austria passport / ID", widthMM: 35, heightMM: 45, headMinMM: 32, headMaxMM: 36, topShare: 0.42,
                        note: "Plain light background, neutral expression, eyes open, no tilt."),
        IDPhotoStandard(id: "eu", name: "EU passport (ICAO 35 × 45)", widthMM: 35, heightMM: 45, headMinMM: 32, headMaxMM: 36, topShare: 0.42,
                        note: "Germany, Italy, Spain, France and most EU countries."),
        IDPhotoStandard(id: "schengen", name: "Schengen visa", widthMM: 35, heightMM: 45, headMinMM: 32, headMaxMM: 36, topShare: 0.42,
                        note: "Light grey or white background."),
        IDPhotoStandard(id: "uk", name: "UK passport", widthMM: 35, heightMM: 45, headMinMM: 29, headMaxMM: 34, topShare: 0.45,
                        note: "Plain cream or light grey background."),
        IDPhotoStandard(id: "us", name: "US passport / visa", widthMM: 50.8, heightMM: 50.8, headMinMM: 25.4, headMaxMM: 34.9, topShare: 0.37,
                        note: "White or off-white background; eyes 28–35 mm from the bottom."),
        IDPhotoStandard(id: "ca", name: "Canada passport", widthMM: 50, heightMM: 70, headMinMM: 31, headMaxMM: 36, topShare: 0.45,
                        note: "Plain white or light background."),
        IDPhotoStandard(id: "cn", name: "China passport / visa", widthMM: 33, heightMM: 48, headMinMM: 28, headMaxMM: 33, topShare: 0.3,
                        note: "White background, ears visible."),
        IDPhotoStandard(id: "in", name: "India passport / visa", widthMM: 50.8, heightMM: 50.8, headMinMM: 25.4, headMaxMM: 34.9, topShare: 0.37,
                        note: "White background."),
        IDPhotoStandard(id: "jp", name: "Japan passport", widthMM: 35, heightMM: 45, headMinMM: 32, headMaxMM: 36, topShare: 0.4,
                        note: "Plain background."),
        IDPhotoStandard(id: "au", name: "Australia passport", widthMM: 35, heightMM: 45, headMinMM: 32, headMaxMM: 36, topShare: 0.42,
                        note: "Plain white or light grey background."),
        IDPhotoStandard(id: "ch", name: "Switzerland passport", widthMM: 35, heightMM: 45, headMinMM: 29, headMaxMM: 34, topShare: 0.42,
                        note: "Plain light background."),
        IDPhotoStandard(id: "driving-at", name: "Austria driving licence", widthMM: 35, heightMM: 45, headMinMM: 32, headMaxMM: 36, topShare: 0.42,
                        note: "Same rules as the passport."),
    ]

    public static func standard(id: String) -> IDPhotoStandard { all.first { $0.id == id } ?? all[0] }
}

/// Paper for the print sheet.
public enum PrintSheet: String, CaseIterable, Codable, Sendable, Identifiable {
    case photo10x15, a4, none
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .photo10x15: "10 × 15 cm photo print"
        case .a4: "A4 paper"
        case .none: "No print sheet"
        }
    }
    /// Portrait size in millimetres.
    public var sizeMM: (Double, Double) {
        switch self {
        case .photo10x15: (101.6, 152.4)
        case .a4: (210, 297)
        case .none: (0, 0)
        }
    }

    /// How many photos fit (columns, rows) with `gapMM` between them and a `marginMM` border.
    public func layout(for s: IDPhotoStandard, gapMM: Double = 2, marginMM: Double = 4) -> (cols: Int, rows: Int) {
        let (w, h) = sizeMM
        guard w > 0 else { return (0, 0) }
        let cols = Int(((w - 2 * marginMM + gapMM) / (s.widthMM + gapMM)).rounded(.down))
        let rows = Int(((h - 2 * marginMM + gapMM) / (s.heightMM + gapMM)).rounded(.down))
        return (max(cols, 0), max(rows, 0))
    }
}
