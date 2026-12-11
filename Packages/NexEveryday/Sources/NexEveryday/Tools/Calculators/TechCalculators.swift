import Foundation

public enum ElectricMath {
    /// Solves Ohm's law and power from any two known values (pass nil for unknowns).
    public static func ohm(volts: Double?, amps: Double?, ohms: Double?, watts: Double?) -> (v: Double, i: Double, r: Double, p: Double)? {
        switch (volts, amps, ohms, watts) {
        case let (v?, i?, _, _): return (v, i, v / i, v * i)
        case let (v?, _, r?, _): return (v, v / r, r, v * v / r)
        case let (v?, _, _, p?): return (v, p / v, v * v / p, p)
        case let (_, i?, r?, _): return (i * r, i, r, i * i * r)
        case let (_, i?, _, p?): return (p / i, i, p / (i * i), p)
        case let (_, _, r?, p?): let i = (p / r).squareRoot(); return (i * r, i, r, p)
        default: return nil
        }
    }

    public static func parallel(_ rs: [Double]) -> Double {
        let s = rs.filter { $0 > 0 }.reduce(0) { $0 + 1 / $1 }
        return s > 0 ? 1 / s : .nan
    }

    /// E-series nearest standard resistor values.
    public static let e24: [Double] = [1.0, 1.1, 1.2, 1.3, 1.5, 1.6, 1.8, 2.0, 2.2, 2.4, 2.7, 3.0, 3.3, 3.6, 3.9, 4.3, 4.7, 5.1, 5.6, 6.2, 6.8, 7.5, 8.2, 9.1]
    public static func nearestE24(_ r: Double, above: Bool = true) -> Double {
        guard r > 0, r.isFinite else { return .nan }
        let decade = pow(10, floor(log10(r)))
        let candidates = (e24.map { $0 * decade }) + [10 * decade]
        if above { return candidates.first { $0 >= r * 0.9999 } ?? 10 * decade }
        return candidates.min { abs($0 - r) < abs($1 - r) } ?? r
    }

    public static func formatOhms(_ r: Double) -> String {
        guard r.isFinite else { return "–" }
        if r >= 1_000_000 { return CalcFormat.number(r / 1_000_000, decimals: 3) + " MΩ" }
        if r >= 1000 { return CalcFormat.number(r / 1000, decimals: 3) + " kΩ" }
        return CalcFormat.number(r, decimals: 3) + " Ω"
    }

    static let colorNames = ["Black", "Brown", "Red", "Orange", "Yellow", "Green", "Blue", "Violet", "Grey", "White"]

    /// Color bands for a 4-band resistor (2 digits, multiplier, gold tolerance).
    public static func colorBands(_ r: Double) -> [String]? {
        guard r >= 1, r < 1e11 else { return nil }
        var exp = Int(floor(log10(r))) - 1
        var digits = Int((r / pow(10, Double(exp))).rounded())
        if digits >= 100 { digits /= 10; exp += 1 }
        guard exp >= -2, exp <= 9 else { return nil }
        let mult = exp == -1 ? "Gold" : exp == -2 ? "Silver" : colorNames[exp]
        return [colorNames[digits / 10], colorNames[digits % 10], mult, "Gold (±5%)"]
    }

    /// Voltage drop over a copper cable (both conductors), in volts.
    public static func voltageDrop(amps: Double, lengthM: Double, areaMM2: Double, copper: Bool = true) -> Double {
        let rho = copper ? 0.0178 : 0.0282  // Ω·mm²/m
        return 2 * lengthM * rho * amps / areaMM2
    }
}

extension CalculatorGroup {
    public static let engineering = CalculatorGroup(calculators: [
        Calculator("ohm", "Ohm's Law and Power", symbol: "bolt",
                   footnote: "Fill in any two values and leave the others at 0.",
                   fields: [.number("v", "Voltage", unit: "V", 12), .number("i", "Current", unit: "A", 0.5),
                            .number("r", "Resistance", unit: "Ω", 0), .number("p", "Power", unit: "W", 0)]) { v in
            func opt(_ k: String) -> Double? { v[k] != 0 ? v[k] : nil }
            let known = ["v", "i", "r", "p"].filter { v[$0] != 0 }.count
            guard known == 2, let s = ElectricMath.ohm(volts: opt("v"), amps: opt("i"), ohms: opt("r"), watts: opt("p")) else {
                return [.warning("Fill in exactly two values.")]
            }
            return [.value("Voltage", s.v, "V", decimals: 4), .value("Current", s.i, "A", decimals: 5),
                    CalcOutput("Resistance", ElectricMath.formatOhms(s.r)), .value("Power", s.p, "W", decimals: 4)]
        },
        Calculator("resistors", "Resistors in Series and Parallel", symbol: "line.3.horizontal",
                   footnote: "Leave unused resistors at 0.",
                   fields: [.number("r1", "R1", unit: "Ω", 1000), .number("r2", "R2", unit: "Ω", 2200),
                            .number("r3", "R3", unit: "Ω", 0), .number("r4", "R4", unit: "Ω", 0)]) { v in
            let rs = ["r1", "r2", "r3", "r4"].map { v[$0] }.filter { $0 > 0 }
            guard !rs.isEmpty else { return [.warning("Enter at least one resistor.")] }
            return [CalcOutput("Series", ElectricMath.formatOhms(rs.reduce(0, +)), style: .primary),
                    CalcOutput("Parallel", ElectricMath.formatOhms(ElectricMath.parallel(rs)), style: .primary)]
        },
        Calculator("divider", "Voltage Divider", symbol: "divide",
                   fields: [.number("vin", "Input voltage", unit: "V", 5), .number("r1", "R1 (top)", unit: "Ω", 10000),
                            .number("r2", "R2 (bottom)", unit: "Ω", 4700), .number("load", "Load resistance (0 = none)", unit: "Ω", 0)]) { v in
            let r2 = v["load"] > 0 ? ElectricMath.parallel([v["r2"], v["load"]]) : v["r2"]
            let total = v["r1"] + r2
            guard total > 0 else { return [.warning("Enter R1 and R2.")] }
            let vout = v["vin"] * r2 / total
            return [.value("Output voltage", vout, "V", decimals: 4, primary: true), .value("Current", v["vin"] / total * 1000, "mA", decimals: 4),
                    .value("Ratio", r2 / total, decimals: 4)]
        },
        Calculator("led", "LED Resistor", symbol: "lightbulb",
                   fields: [.number("vs", "Supply voltage", unit: "V", 5), .number("vf", "LED forward voltage", unit: "V", 2.0),
                            .number("ma", "LED current", unit: "mA", 20), .integer("n", "LEDs in series", 1, range: 1...50)]) { v in
            let drop = v["vs"] - v["vf"] * max(1, v["n"])
            guard drop > 0, v["ma"] > 0 else { return [.warning("The supply voltage must be higher than the LEDs need.")] }
            let r = drop / (v["ma"] / 1000)
            let std = ElectricMath.nearestE24(r)
            return [CalcOutput("Resistor", ElectricMath.formatOhms(r), style: .primary),
                    CalcOutput("Next standard value (E24)", ElectricMath.formatOhms(std)),
                    .value("Resistor power", drop * drop / std * 1000, "mW", decimals: 1),
                    .note("Use a resistor rated for at least twice that power.")]
        },
        Calculator("color-code", "Resistor Color Code", symbol: "barcode",
                   fields: [.number("r", "Resistance", unit: "Ω", 4700)]) { v in
            guard let bands = ElectricMath.colorBands(v["r"]) else { return [.warning("Enter a value from 1 Ω to 99 GΩ.")] }
            return [CalcOutput("Bands", bands.joined(separator: " · "), style: .primary),
                    CalcOutput("Nearest E24", ElectricMath.formatOhms(ElectricMath.nearestE24(v["r"], above: false)))]
        },
        Calculator("rc", "RC Time Constant", symbol: "waveform.path",
                   fields: [.number("r", "Resistance", unit: "Ω", 10000), .number("c", "Capacitance", unit: "µF", 100)]) { v in
            let tau = v["r"] * v["c"] / 1_000_000
            return [.value("Time constant τ", tau, "s", decimals: 5, primary: true), .value("Charged to 99% (5τ)", tau * 5, "s", decimals: 4),
                    .value("Cutoff frequency", tau > 0 ? 1 / (2 * .pi * tau) : .nan, "Hz", decimals: 4)]
        },
        Calculator("energy-cost", "Electricity Cost", symbol: "powerplug",
                   fields: [.number("watts", "Power", unit: "W", 60), .number("hours", "Hours per day", 5),
                            .number("price", "Price per kWh", unit: "€", 0.25)]) { v in
            let kwhDay = v["watts"] * v["hours"] / 1000
            return [.money("Per year", kwhDay * 365 * v["price"], primary: true), .money("Per month", kwhDay * 365 / 12 * v["price"]),
                    .money("Per day", kwhDay * v["price"]), .value("Energy per year", kwhDay * 365, "kWh", decimals: 1)]
        },
        Calculator("battery", "Battery Runtime", symbol: "battery.75percent",
                   footnote: "Usable capacity is lower than printed; 80% is a fair guess for lithium packs.",
                   fields: [.number("mah", "Capacity", unit: "mAh", 10000), .number("v", "Battery voltage", unit: "V", 3.7),
                            .number("load", "Device draws", unit: "W", 2), .number("eff", "Usable", unit: "%", 80)]) { v in
            let wh = v["mah"] / 1000 * v["v"]
            guard v["load"] > 0 else { return [.warning("Enter the device's power.")] }
            return [CalcOutput("Runtime", CalcFormat.duration(hours: wh * v["eff"] / 100 / v["load"]), style: .primary),
                    .value("Energy", wh, "Wh", decimals: 1)]
        },
        Calculator("voltage-drop", "Cable Voltage Drop", symbol: "cable.connector",
                   fields: [.number("v", "Voltage", unit: "V", 230), .number("a", "Current", unit: "A", 10), .number("len", "Cable length (one way)", unit: "m", 25),
                            .choice("area", "Wire size", [1.0, 1.5, 2.5, 4, 6, 10, 16].map { CalcChoice("\(CalcFormat.number($0)) mm²", $0) }, 1.5),
                            .choice("metal", "Conductor", [CalcChoice("Copper", 1), CalcChoice("Aluminium", 0)])]) { v in
            let drop = ElectricMath.voltageDrop(amps: v["a"], lengthM: v["len"], areaMM2: v["area"], copper: v.flag("metal"))
            let pct = drop / max(v["v"], 0.0001) * 100
            return [.value("Voltage drop", drop, "V", decimals: 2, primary: true), .value("Drop", pct, "%", decimals: 2),
                    pct > 3 ? .warning("Above 3%: consider a thicker cable.") : .note("Within the usual 3% limit."),
                    .value("Power lost", drop * v["a"], "W", decimals: 1)]
        },
    ])

    public static let home = CalculatorGroup(calculators: [
        Calculator("paint", "Paint", symbol: "paintbrush",
                   fields: [.number("length", "Room length", unit: "m", 4.5), .number("width", "Room width", unit: "m", 3.5), .number("height", "Wall height", unit: "m", 2.6),
                            .integer("doors", "Doors", 1), .integer("windows", "Windows", 2), .integer("coats", "Coats", 2, range: 1...5),
                            .number("coverage", "Coverage", unit: "m²/l", 8), .toggle("ceiling", "Paint the ceiling too")]) { v in
            var area = 2 * (v["length"] + v["width"]) * v["height"] - v["doors"] * 1.9 - v["windows"] * 1.5
            if v.flag("ceiling") { area += v["length"] * v["width"] }
            area = max(0, area)
            let liters = area * v["coats"] / max(v["coverage"], 0.1)
            return [.value("Paint needed", liters * 1.1, "l", decimals: 1, primary: true), .value("Area to paint", area, "m²", decimals: 1),
                    .note("Includes 10% extra. Doors count as 1.9 m², windows as 1.5 m².")]
        },
        Calculator("tiles", "Tiles and Flooring", symbol: "square.grid.3x3",
                   fields: [.number("length", "Area length", unit: "m", 4), .number("width", "Area width", unit: "m", 3),
                            .number("tileL", "Tile or plank length", unit: "cm", 60), .number("tileW", "Tile or plank width", unit: "cm", 30),
                            .number("waste", "Extra for cuts", unit: "%", 10), .number("perBox", "Per box", unit: "m²", 1.44)]) { v in
            let area = v["length"] * v["width"]
            let tileArea = v["tileL"] * v["tileW"] / 10_000
            guard tileArea > 0 else { return [.warning("Enter the tile size.")] }
            let tiles = (area * (1 + v["waste"] / 100) / tileArea).rounded(.up)
            var out: [CalcOutput] = [.value("Tiles or planks", tiles, decimals: 0, primary: true), .value("Floor area", area, "m²", decimals: 2)]
            if v["perBox"] > 0 { out.append(.value("Boxes", (tiles * tileArea / v["perBox"]).rounded(.up), decimals: 0)) }
            return out
        },
        Calculator("wallpaper", "Wallpaper Rolls", symbol: "rectangle.split.3x1",
                   fields: [.number("perimeter", "Wall length (all walls)", unit: "m", 14), .number("height", "Wall height", unit: "m", 2.5),
                            .number("rollL", "Roll length", unit: "m", 10.05), .number("rollW", "Roll width", unit: "cm", 53),
                            .number("repeat", "Pattern repeat", unit: "cm", 0)]) { v in
            let stripHeight = v["height"] + 0.1 + v["repeat"] / 100
            let stripsPerRoll = floor(v["rollL"] / max(stripHeight, 0.1))
            let strips = (v["perimeter"] / max(v["rollW"] / 100, 0.01)).rounded(.up)
            guard stripsPerRoll > 0 else { return [.warning("The roll is shorter than one strip.")] }
            return [.value("Rolls", (strips / stripsPerRoll).rounded(.up), decimals: 0, primary: true), .value("Strips", strips, decimals: 0),
                    .value("Strips per roll", stripsPerRoll, decimals: 0)]
        },
        Calculator("concrete", "Concrete", symbol: "cube",
                   fields: [.number("length", "Length", unit: "m", 3), .number("width", "Width", unit: "m", 2), .number("depth", "Thickness", unit: "cm", 12),
                            .number("bag", "Bag size", unit: "kg", 25)]) { v in
            let m3 = v["length"] * v["width"] * v["depth"] / 100
            let kg = m3 * 2200   // dry ready-mix needed per m³ of finished concrete
            return [.value("Volume", m3, "m³", decimals: 3, primary: true), .value("Ready-mix bags", (kg / max(v["bag"], 1)).rounded(.up), decimals: 0),
                    .value("Weight", kg, "kg", decimals: 0), .note("About 2,200 kg of dry mix per m³, plus 5–10% extra.")]
        },
        Calculator("stairs", "Stairs", symbol: "stairs",
                   footnote: "Comfort rule: 2 risers + 1 tread ≈ 63 cm.",
                   fields: [.number("rise", "Total height", unit: "cm", 270), .number("target", "Ideal riser", unit: "cm", 17.5)]) { v in
            let steps = max(1, (v["rise"] / max(v["target"], 1)).rounded())
            let riser = v["rise"] / steps
            let tread = 63 - 2 * riser
            return [.value("Steps", steps, decimals: 0, primary: true), .value("Riser height", riser, "cm", decimals: 1),
                    .value("Tread depth", tread, "cm", decimals: 1), .value("Run length", tread * (steps - 1), "cm", decimals: 0),
                    .value("Angle", atan(riser / max(tread, 1)) * 180 / .pi, "°", decimals: 1)]
        },
        Calculator("heating", "Room Heating Power", symbol: "heater.vertical",
                   fields: [.number("area", "Floor area", unit: "m²", 20), .number("height", "Ceiling height", unit: "m", 2.6),
                            .choice("insulation", "Insulation", [CalcChoice("New building, well insulated", 30), CalcChoice("Renovated", 40),
                                                                  CalcChoice("Older building", 55), CalcChoice("Poor / old windows", 70)], 40)]) { v in
            let w = v["area"] * v["height"] * v["insulation"]
            return [.value("Heating power", w, "W", decimals: 0, primary: true), .value("Room volume", v["area"] * v["height"], "m³", decimals: 1),
                    .note("Rule of thumb in W per m³. Ask a heating engineer for a heat load calculation.")]
        },
    ])

    public static let work = CalculatorGroup(calculators: [
        Calculator("fuel-cost", "Trip Fuel Cost", symbol: "fuelpump",
                   fields: [.number("km", "Distance", unit: "km", 320), .number("use", "Consumption", unit: "l/100 km", 6.5),
                            .number("price", "Fuel price", unit: "€/l", 1.65), .integer("people", "People sharing", 1, range: 1...20),
                            .toggle("return", "Return trip")]) { v in
            let km = v["km"] * (v.flag("return") ? 2 : 1)
            let liters = km * v["use"] / 100
            let cost = liters * v["price"]
            return [.money("Fuel cost", cost, primary: true), .value("Fuel", liters, "l", decimals: 1),
                    .money("Per person", cost / max(1, v["people"])), .money("Per km", km > 0 ? cost / km : .nan)]
        },
        Calculator("consumption", "Fuel Consumption", symbol: "gauge",
                   fields: [.number("km", "Distance driven", unit: "km", 540), .number("liters", "Fuel used", unit: "l", 34)]) { v in
            guard v["km"] > 0, v["liters"] > 0 else { return [.warning("Enter distance and fuel.")] }
            let l100 = v["liters"] / v["km"] * 100
            return [.value("Consumption", l100, "l/100 km", decimals: 2, primary: true), .value("Kilometres per litre", v["km"] / v["liters"], "km/l", decimals: 2),
                    .value("US mpg", 235.215 / l100, "mpg", decimals: 1), .value("UK mpg", 282.481 / l100, "mpg", decimals: 1)]
        },
        Calculator("travel-time", "Travel Time", symbol: "car",
                   fields: [.number("km", "Distance", unit: "km", 250), .number("speed", "Average speed", unit: "km/h", 95),
                            .integer("breaks", "Breaks", 1), .integer("breakMin", "Minutes per break", 15)]) { v in
            guard v["speed"] > 0 else { return [.warning("Enter a speed.")] }
            let h = v["km"] / v["speed"] + v["breaks"] * v["breakMin"] / 60
            let arrive = Date().addingTimeInterval(h * 3600)
            return [CalcOutput("Travel time", CalcFormat.duration(hours: h), style: .primary),
                    CalcOutput("Leaving now, you arrive", arrive.formatted(date: .omitted, time: .shortened))]
        },
        Calculator("overtime", "Overtime Pay", symbol: "clock.badge.exclamationmark",
                   fields: [.number("rate", "Hourly rate", unit: "€", 22), .number("hours", "Overtime hours", 6),
                            .number("bonus", "Overtime bonus", unit: "%", 50), .number("regular", "Regular hours", 38.5)]) { v in
            let ot = v["rate"] * (1 + v["bonus"] / 100) * v["hours"]
            let reg = v["rate"] * v["regular"]
            return [.money("Overtime pay", ot, primary: true), .money("Regular pay", reg), .money("Total", ot + reg)]
        },
        Calculator("hours", "Hours to Decimal", symbol: "clock",
                   fields: [.integer("h", "Hours", 7), .integer("m", "Minutes", 45), .number("rate", "Hourly rate (optional)", unit: "€", 0)]) { v in
            let d = v["h"] + v["m"] / 60
            var out: [CalcOutput] = [.value("Decimal hours", d, "h", decimals: 2, primary: true), .value("Minutes", d * 60, "min", decimals: 0)]
            if v["rate"] > 0 { out.append(.money("Pay", d * v["rate"])) }
            return out
        },
        Calculator("shipping", "Parcel Size and Volume Weight", symbol: "shippingbox",
                   footnote: "Carriers bill the higher of real and volume weight. Divisor 5000 is common for parcels (DHL, UPS, FedEx); some use 4000 or 6000.",
                   fields: [.number("l", "Length", unit: "cm", 60), .number("w", "Width", unit: "cm", 40), .number("h", "Height", unit: "cm", 30),
                            .number("kg", "Actual weight", unit: "kg", 8), .integer("qty", "Parcels", 1),
                            .choice("div", "Divisor", [CalcChoice("5000", 5000), CalcChoice("4000", 4000), CalcChoice("6000", 6000)])]) { v in
            let vol = v["l"] * v["w"] * v["h"]
            let volKg = vol / v["div"] * v["qty"]
            let actual = v["kg"] * v["qty"]
            return [.value("Billable weight", max(volKg, actual), "kg", decimals: 2, primary: true), .value("Volume weight", volKg, "kg", decimals: 2),
                    .value("Volume", vol * v["qty"] / 1_000_000, "m³", decimals: 4), .value("Girth + length", v["l"] + 2 * (v["w"] + v["h"]), "cm", decimals: 0)]
        },
        Calculator("pallet", "Boxes per Pallet", symbol: "square.stack.3d.up",
                   fields: [.number("pl", "Pallet length", unit: "cm", 120), .number("pw", "Pallet width", unit: "cm", 80), .number("maxH", "Max load height", unit: "cm", 150),
                            .number("bl", "Box length", unit: "cm", 40), .number("bw", "Box width", unit: "cm", 30), .number("bh", "Box height", unit: "cm", 25)]) { v in
            guard v["bl"] > 0, v["bw"] > 0, v["bh"] > 0 else { return [.warning("Enter the box size.")] }
            let a = floor(v["pl"] / v["bl"]) * floor(v["pw"] / v["bw"])
            let b = floor(v["pl"] / v["bw"]) * floor(v["pw"] / v["bl"])
            let perLayer = max(a, b)
            let layers = floor(v["maxH"] / v["bh"])
            return [.value("Boxes", perLayer * layers, decimals: 0, primary: true), .value("Per layer", perLayer, decimals: 0),
                    .value("Layers", layers, decimals: 0), .note(a >= b ? "Boxes lengthwise along the pallet." : "Boxes turned 90°.")]
        },
    ])
}
