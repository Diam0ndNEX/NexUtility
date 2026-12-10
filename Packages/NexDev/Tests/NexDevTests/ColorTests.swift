import Foundation
import Testing
@testable import NexDev

@Suite struct ColorTests {
    func close(_ a: Double, _ b: Double, _ eps: Double = 0.01) -> Bool { abs(a - b) <= eps }

    @Test func hexParsing() {
        #expect(RGBColor(hex: "#f00")?.hex == "#FF0000")
        let rgb = RGBColor(hex: "22D3EE")?.rgb255
        #expect(rgb?.0 == 34 && rgb?.1 == 211 && rgb?.2 == 238)
        #expect(RGBColor(hex: "#11223380")?.hex == "#11223380")
        #expect(RGBColor(hex: "#12345") == nil)
    }

    @Test func conversions() {
        let c = RGBColor(hex: "#3366CC")!
        let hsl = c.hsl
        #expect(close(hsl.h, 220, 0.5) && close(hsl.s, 0.6) && close(hsl.l, 0.5))
        let back = RGBColor(h: hsl.h, s: hsl.s, l: hsl.l)
        #expect(back.hex == "#3366CC")
        let hsb = c.hsb
        #expect(RGBColor(h: hsb.h, s: hsb.s, v: hsb.b).hex == "#3366CC")
        let k = c.cmyk
        #expect(close(k.c, 0.75) && close(k.m, 0.5) && close(k.y, 0) && close(k.k, 0.2))
        // Lab of pure red (D65): L 53.24, a 80.09, b 67.20
        let lab = RGBColor(r: 1, g: 0, b: 0).lab
        #expect(close(lab.l, 53.24, 0.05) && close(lab.a, 80.09, 0.1) && close(lab.b, 67.20, 0.1))
        #expect(RGBColor(lab: lab).hex == "#FF0000")
        // OKLCH of pure red: 0.628 0.2577 29.23
        let ok = RGBColor(r: 1, g: 0, b: 0).oklch
        #expect(close(ok.l, 0.628, 0.002) && close(ok.c, 0.2577, 0.002) && close(ok.h, 29.23, 0.1))
        #expect(RGBColor(oklch: ok).hex == "#FF0000")
        // sRGB red in Display P3 ≈ 0.9175 0.2003 0.1386
        let p3 = RGBColor(r: 1, g: 0, b: 0).displayP3
        #expect(close(p3.r, 0.9175, 0.002) && close(p3.g, 0.2003, 0.002) && close(p3.b, 0.1386, 0.002))
    }

    @Test func parseNotations() {
        #expect(ColorFormatter.parse("rgb(255, 0, 128)")?.hex == "#FF0080")
        #expect(ColorFormatter.parse("rgba(0 0 0 / 50%)")?.hex == "#00000080")
        #expect(ColorFormatter.parse("hsl(120, 100%, 50%)")?.hex == "#00FF00")
        #expect(ColorFormatter.parse("rebeccapurple")?.hex == "#663399")
        #expect(ColorFormatter.parse("Light Grey")?.hex == "#D3D3D3")
        #expect(ColorFormatter.parse("0.5, 0.5, 0.5")?.hex == "#808080")
        #expect(ColorFormatter.parse("cmyk(0%, 100%, 100%, 0%)")?.hex == "#FF0000")
        #expect(ColorFormatter.parse("oklch(62.8% 0.2577 29.23)")?.hex == "#FF0000")
        #expect(ColorFormatter.parse("nonsense") == nil)
    }

    @Test func wcagContrast() {
        let white = RGBColor(r: 1, g: 1, b: 1), black = RGBColor(r: 0, g: 0, b: 0)
        #expect(close(RGBColor.contrast(white, black), 21))
        #expect(close(RGBColor.contrast(RGBColor(hex: "#777777")!, white), 4.48, 0.01))
        #expect(close(RGBColor.contrast(white, white), 1))
    }

    @Test func harmonies() {
        let c = RGBColor(hex: "#FF0000")!
        #expect(ColorHarmony.complementary.colors(for: c).map(\.hex) == ["#FF0000", "#00FFFF"])
        #expect(ColorHarmony.triadic.colors(for: c).map(\.hex) == ["#FF0000", "#00FF00", "#0000FF"])
        #expect(ColorScale.steps(for: c).count == 11)
    }

    @Test func names() {
        #expect(NamedColors.exact(RGBColor(hex: "#FF6347")!) == "tomato")
        #expect(NamedColors.nearest(RGBColor(hex: "#FE6348")!).name == "tomato")
    }

    @Test func vision() {
        let gray = VisionSimulation.achromatopsia.apply(RGBColor(hex: "#FF0000")!)
        #expect(close(gray.r, gray.g, 0.001) && close(gray.g, gray.b, 0.001))
        #expect(VisionSimulation.normal.apply(RGBColor(hex: "#3366CC")!).hex == "#3366CC")
    }

    @Test func aseExport() {
        let d = ColorPalette(name: "P", colors: ["#FF0000", "#00FF00"]).ase
        #expect(d.prefix(4) == Data("ASEF".utf8))
        // header 12 + 2 blocks × (6 + 2 + 16 + 4 + 12 + 2)
        #expect(d.count == 12 + 2 * 42)
        #expect(ColorPalette(name: "My Colors", colors: ["#FF0000"]).css.contains("--my-colors-1: #FF0000;"))
    }
}
