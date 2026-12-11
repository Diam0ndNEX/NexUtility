import Foundation

public enum HealthMath {
    public static func bmi(weightKg w: Double, heightCm h: Double) -> Double { w / pow(h / 100, 2) }

    public static func bmiCategory(_ b: Double) -> String {
        switch b {
        case ..<16: "Severely underweight"
        case ..<18.5: "Underweight"
        case ..<25: "Normal weight"
        case ..<30: "Overweight"
        case ..<35: "Obesity class I"
        case ..<40: "Obesity class II"
        default: "Obesity class III"
        }
    }

    /// Mifflin–St Jeor, kcal/day.
    public static func bmr(weightKg w: Double, heightCm h: Double, age: Double, male: Bool) -> Double {
        10 * w + 6.25 * h - 5 * age + (male ? 5 : -161)
    }

    /// US Navy body fat estimate, percent. Measurements in cm.
    public static func navyBodyFat(male: Bool, heightCm h: Double, neckCm n: Double, waistCm w: Double, hipCm hip: Double) -> Double {
        if male {
            return 495 / (1.0324 - 0.19077 * log10(w - n) + 0.15456 * log10(h)) - 450
        }
        return 495 / (1.29579 - 0.35004 * log10(w + hip - n) + 0.22100 * log10(h)) - 450
    }

    public static func bodyFatCategory(_ bf: Double, male: Bool) -> String {
        let limits: [Double] = male ? [6, 14, 18, 25] : [14, 21, 25, 32]
        let names = ["Essential fat", "Athletic", "Fit", "Average"]
        for (i, l) in limits.enumerated() where bf < l { return names[i] }
        return "High"
    }

    /// Devine formula, kg.
    public static func idealWeight(heightCm h: Double, male: Bool) -> Double {
        let inchesOver5ft = h / 2.54 - 60
        return (male ? 50 : 45.5) + 2.3 * inchesOver5ft
    }
}

extension CalculatorGroup {
    static let sex = CalcField.choice("sex", "Sex", [CalcChoice("Female", 0), CalcChoice("Male", 1)])

    public static let health = CalculatorGroup(calculators: [
        Calculator("bmi", "BMI", symbol: "figure.stand",
                   footnote: "BMI is a rough screening number. It doesn't tell muscle from fat.",
                   fields: [.number("weight", "Weight", unit: "kg", 70, range: 1...500), .number("height", "Height", unit: "cm", 175, range: 30...260)]) { v in
            let b = HealthMath.bmi(weightKg: v["weight"], heightCm: v["height"])
            let lo = 18.5 * pow(v["height"] / 100, 2), hi = 24.9 * pow(v["height"] / 100, 2)
            return [.value("BMI", b, decimals: 1, primary: true), CalcOutput("Category", HealthMath.bmiCategory(b)),
                    CalcOutput("Healthy weight for your height", "\(CalcFormat.number(lo, decimals: 1))–\(CalcFormat.number(hi, decimals: 1)) kg")]
        },
        Calculator("bmr", "Calories (BMR and TDEE)", symbol: "flame",
                   footnote: "Mifflin–St Jeor equation. Daily needs vary; treat as a starting point.",
                   fields: [sex, .number("weight", "Weight", unit: "kg", 70), .number("height", "Height", unit: "cm", 175),
                            .integer("age", "Age", unit: "years", 30, range: 10...120),
                            .choice("activity", "Activity", [CalcChoice("Sitting most of the day", 1.2), CalcChoice("Light exercise 1–3 days/week", 1.375),
                                                              CalcChoice("Moderate 3–5 days/week", 1.55), CalcChoice("Hard 6–7 days/week", 1.725),
                                                              CalcChoice("Very hard or physical job", 1.9)], 1.375)]) { v in
            let b = HealthMath.bmr(weightKg: v["weight"], heightCm: v["height"], age: v["age"], male: v.flag("sex"))
            let t = b * v["activity"]
            return [.value("Daily calories to keep weight", t, "kcal", decimals: 0, primary: true),
                    .value("Resting (BMR)", b, "kcal", decimals: 0),
                    .value("To lose about 0.5 kg a week", t - 500, "kcal", decimals: 0),
                    .value("To gain about 0.25 kg a week", t + 250, "kcal", decimals: 0),
                    .value("Protein (1.6 g/kg)", v["weight"] * 1.6, "g", decimals: 0)]
        },
        Calculator("body-fat", "Body Fat", symbol: "figure.arms.open",
                   footnote: "US Navy tape method. Measure the neck below the larynx, the waist at the navel (men) or narrowest point (women), hips at the widest point.",
                   fields: [sex, .number("height", "Height", unit: "cm", 175), .number("neck", "Neck", unit: "cm", 37),
                            .number("waist", "Waist", unit: "cm", 85), .number("hip", "Hips (women)", unit: "cm", 98),
                            .number("weight", "Weight", unit: "kg", 70)]) { v in
            let male = v.flag("sex")
            let bf = HealthMath.navyBodyFat(male: male, heightCm: v["height"], neckCm: v["neck"], waistCm: v["waist"], hipCm: v["hip"])
            guard bf.isFinite, bf > 0, bf < 75 else { return [.warning("These measurements don't give a sensible result. Check waist is larger than neck.")] }
            let fatKg = v["weight"] * bf / 100
            let cat = HealthMath.bodyFatCategory(bf, male: male)
            return [.value("Body fat", bf, "%", decimals: 1, primary: true), CalcOutput("Category", cat),
                    .value("Fat mass", fatKg, "kg", decimals: 1), .value("Lean mass", v["weight"] - fatKg, "kg", decimals: 1)]
        },
        Calculator("water", "Water Intake", symbol: "drop",
                   footnote: "About 33 ml per kg, plus 0.5 l per hour of exercise and more in hot weather. Food covers part of it.",
                   fields: [.number("weight", "Weight", unit: "kg", 70), .number("exercise", "Exercise", unit: "h/day", 0.5),
                            .toggle("hot", "Hot weather")]) { v in
            let l = v["weight"] * 0.033 + v["exercise"] * 0.5 + (v.flag("hot") ? 0.5 : 0)
            return [.value("Water per day", l, "l", decimals: 1, primary: true),
                    .value("Glasses (250 ml)", (l / 0.25).rounded(.up), decimals: 0)]
        },
        Calculator("ideal-weight", "Ideal Weight", symbol: "scalemass",
                   fields: [sex, .number("height", "Height", unit: "cm", 175)]) { v in
            let male = v.flag("sex"), h = v["height"]
            return [.value("Devine formula", HealthMath.idealWeight(heightCm: h, male: male), "kg", decimals: 1, primary: true),
                    CalcOutput("BMI 18.5–24.9 range", "\(CalcFormat.number(18.5 * pow(h / 100, 2), decimals: 1))–\(CalcFormat.number(24.9 * pow(h / 100, 2), decimals: 1)) kg")]
        },
        Calculator("heart-rate", "Heart Rate Zones", symbol: "heart",
                   footnote: "Karvonen method with max heart rate 208 − 0.7 × age (Tanaka).",
                   fields: [.integer("age", "Age", unit: "years", 30), .integer("rest", "Resting heart rate", unit: "bpm", 60)]) { v in
            let maxHR = 208 - 0.7 * v["age"], reserve = maxHR - v["rest"]
            let zones: [(String, Double, Double)] = [("Zone 1 recovery", 0.5, 0.6), ("Zone 2 endurance", 0.6, 0.7), ("Zone 3 tempo", 0.7, 0.8),
                                                     ("Zone 4 threshold", 0.8, 0.9), ("Zone 5 max", 0.9, 1.0)]
            var out: [CalcOutput] = [.value("Max heart rate", maxHR, "bpm", decimals: 0, primary: true)]
            for z in zones {
                let lo = Int((v["rest"] + reserve * z.1).rounded()), hi = Int((v["rest"] + reserve * z.2).rounded())
                out.append(CalcOutput(z.0, "\(lo)–\(hi) bpm"))
            }
            return out
        },
        Calculator("pace", "Running Pace", symbol: "figure.run",
                   fields: [.number("distance", "Distance", unit: "km", 10), .integer("h", "Hours", 0), .integer("m", "Minutes", 50),
                            .integer("s", "Seconds", 0)]) { v in
            let minutes = v["h"] * 60 + v["m"] + v["s"] / 60
            guard v["distance"] > 0, minutes > 0 else { return [.warning("Enter a distance and a time.")] }
            let pace = minutes / v["distance"]
            let speed = v["distance"] / (minutes / 60)
            func predict(_ km: Double) -> String { CalcFormat.duration(hours: minutes * pow(km / v["distance"], 1.06) / 60) }
            return [CalcOutput("Pace", CalcFormat.pace(minutesPerKm: pace), style: .primary), .value("Speed", speed, "km/h", decimals: 1),
                    CalcOutput("5 km (Riegel)", predict(5)), CalcOutput("10 km", predict(10)),
                    CalcOutput("Half marathon", predict(21.0975)), CalcOutput("Marathon", predict(42.195))]
        },
    ])
}
