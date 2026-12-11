import Foundation
import CryptoKit

/// Offline password strength estimate in the spirit of zxcvbn: looks for common passwords, words,
/// keyboard runs, sequences, repeats and dates, and estimates how many guesses an attacker needs.
public struct PasswordReport: Sendable, Equatable {
    public let score: Int            // 0 (very weak) … 4 (very strong)
    public let log10Guesses: Double
    public let entropyBits: Double
    public let warnings: [String]
    public let suggestions: [String]

    public var label: String { ["Very weak", "Weak", "Fair", "Strong", "Very strong"][score] }

    /// Seconds to crack at a given guess rate.
    public func seconds(guessesPerSecond: Double) -> Double { pow(10, log10Guesses) / 2 / guessesPerSecond }
}

public enum PasswordStrength {
    static let common: Set<String> = [
        "123456", "password", "12345678", "qwerty", "123456789", "12345", "1234", "111111", "1234567", "dragon", "123123",
        "baseball", "abc123", "football", "monkey", "letmein", "696969", "shadow", "master", "666666", "qwertyuiop", "123321",
        "mustang", "1234567890", "michael", "654321", "superman", "1qaz2wsx", "7777777", "121212", "000000", "qazwsx", "123qwe",
        "killer", "trustno1", "jordan", "jennifer", "zxcvbnm", "asdfgh", "hunter", "buster", "soccer", "harley", "batman", "andrew",
        "tigger", "sunshine", "iloveyou", "2000", "charlie", "robert", "thomas", "hockey", "ranger", "daniel", "starwars", "klaster",
        "112233", "george", "computer", "michelle", "jessica", "pepper", "1111", "zxcvbn", "555555", "11111111", "131313", "freedom",
        "777777", "pass", "maggie", "159753", "aaaaaa", "ginger", "princess", "joshua", "cheese", "amanda", "summer", "love", "ashley",
        "nicole", "chelsea", "biteme", "matthew", "access", "yankees", "987654321", "dallas", "austin", "thunder", "taylor", "matrix",
        "welcome", "passw0rd", "password1", "password123", "admin", "admin123", "login", "qwerty123", "1q2w3e4r", "1q2w3e", "secret",
        "hallo", "hallo123", "passwort", "schatz", "geheim", "ficken", "fussball", "schalke", "master123", "test", "test123",
        "guest", "changeme", "default", "root", "toor", "qwertz", "qwertz123", "asdf", "asdf1234", "abcd1234", "iloveyou1", "princess1",
        "flower", "hello", "hello123", "whatever", "nothing", "starwars1", "pokemon", "minecraft", "fortnite", "samsung", "apple",
        "google", "facebook", "instagram", "linkedin", "winter", "spring", "autumn", "summer2024", "winter2024", "lovely", "babygirl",
    ]

    static let words: Set<String> = [
        "love", "baby", "angel", "happy", "sweet", "dragon", "monkey", "tiger", "lion", "bear", "wolf", "eagle", "star", "moon", "sun",
        "blue", "red", "green", "black", "white", "pink", "purple", "orange", "yellow", "summer", "winter", "spring", "autumn", "music",
        "rock", "metal", "game", "player", "gamer", "magic", "secret", "money", "power", "super", "hello", "world", "house", "home",
        "family", "friend", "heart", "soul", "life", "dream", "night", "light", "dark", "shadow", "fire", "water", "earth", "wind",
        "storm", "snow", "rain", "cat", "dog", "kitty", "puppy", "horse", "fish", "bird", "king", "queen", "prince", "princess", "lady",
        "boy", "girl", "man", "woman", "admin", "user", "pass", "word", "login", "welcome", "test", "guest", "master", "account",
        "apple", "banana", "cherry", "lemon", "mango", "coffee", "cookie", "chocolate", "pizza", "beer", "wine", "vienna", "wien",
        "berlin", "london", "paris", "austria", "germany", "football", "soccer", "hockey", "tennis", "golf", "basketball", "baseball",
        "january", "february", "march", "april", "june", "july", "august", "september", "october", "november", "december",
        "monday", "friday", "sunday", "schatz", "hallo", "liebe", "sonne", "mond", "stern", "katze", "hund", "maus", "passwort",
        "computer", "internet", "iphone", "ipad", "windows", "linux", "android", "google", "samsung", "nintendo", "playstation",
        "jesus", "christ", "god", "angel", "devil", "hell", "heaven", "michael", "daniel", "thomas", "anna", "maria", "laura", "julia",
        "lukas", "david", "peter", "paul", "max", "felix", "sophie", "lena", "emma", "mia", "leon", "jonas", "elias", "noah",
    ]

    static let keyboardRows = ["qwertyuiop", "asdfghjkl", "zxcvbnm", "qwertzuiop", "yxcvbnm", "1234567890", "azertyuiop", "qsdfghjklm", "wxcvbn"]
    static let leet: [Character: Character] = ["0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "8": "b", "@": "a", "$": "s", "!": "i", "|": "l", "9": "g"]

    public static func charsetSize(_ p: String) -> Int {
        var n = 0
        if p.contains(where: { $0.isLowercase }) { n += 26 }
        if p.contains(where: { $0.isUppercase }) { n += 26 }
        if p.contains(where: { $0.isNumber }) { n += 10 }
        if p.contains(where: { !$0.isLetter && !$0.isNumber && $0.isASCII }) { n += 33 }
        if p.contains(where: { !$0.isASCII }) { n += 100 }
        return max(n, 1)
    }

    /// ASCII code, or a value far from any neighbour for other characters.
    static func code(_ c: Character) -> Int { c.asciiValue.map(Int.init) ?? -1000 }

    static func unleet(_ s: String) -> String { String(s.lowercased().map { leet[$0] ?? $0 }) }

    public static func evaluate(_ password: String) -> PasswordReport {
        let p = password
        guard !p.isEmpty else { return PasswordReport(score: 0, log10Guesses: 0, entropyBits: 0, warnings: [], suggestions: ["Type a password to check it."]) }
        let lower = p.lowercased()
        let chars = Array(lower)
        let length = chars.count
        let entropy = Double(length) * log2(Double(charsetSize(p)))
        var warnings: [String] = [], suggestions: [String] = []

        // Bits each character really adds; patterns knock positions down to almost nothing.
        var weight = Array(repeating: 1.0, count: length)
        func cover(_ range: Range<Int>, cost: Double) {
            for i in range where i < length { weight[i] = min(weight[i], cost) }
        }

        let stripped = unleet(p)
        let edges = CharacterSet.decimalDigits.union(.punctuationCharacters).union(.symbols)
        let core = stripped.trimmingCharacters(in: edges)
        let lowerCore = lower.trimmingCharacters(in: edges)
        if common.contains(lower) || common.contains(stripped) || common.contains(core) || common.contains(lowerCore) {
            return PasswordReport(score: 0, log10Guesses: 2, entropyBits: entropy,
                                  warnings: ["This is one of the most used passwords."],
                                  suggestions: ["Pick something nobody else would choose, ideally a phrase of 4 or more random words."])
        }

        // Dictionary words (also with l33t substitutions), longest first.
        let un = Array(stripped)
        var foundWord = false
        for len in stride(from: min(length, 12), through: 3, by: -1) {
            var i = 0
            while i + len <= length {
                let w = String(un[i..<i + len])
                if words.contains(w) || common.contains(w) {
                    cover(i..<i + len, cost: 0.25); foundWord = true
                    i += len
                } else { i += 1 }
            }
        }
        if foundWord { warnings.append("Contains common words or names.") }

        // Keyboard runs and sequences (abc, 1234, 9876).
        var i = 0
        var foundRun = false, foundSeq = false
        while i < length - 2 {
            let step = code(chars[i + 1]) - code(chars[i])
            var j = i + 1
            if abs(step) == 1 {
                while j < length && code(chars[j]) - code(chars[j - 1]) == step { j += 1 }
            }
            if j - i >= 3 { cover(i..<j, cost: 0.1); foundSeq = true; i = j } else { i += 1 }
        }
        for row in keyboardRows {
            let r = Array(row)
            for len in stride(from: min(length, r.count), through: 4, by: -1) {
                for s in 0...(r.count - len) {
                    let pat = String(r[s..<s + len])
                    var search = lower.startIndex
                    while let range = lower.range(of: pat, range: search..<lower.endIndex) {
                        let a = lower.distance(from: lower.startIndex, to: range.lowerBound)
                        cover(a..<a + len, cost: 0.1); foundRun = true
                        search = range.upperBound
                    }
                }
            }
        }
        if foundRun { warnings.append("Contains a keyboard pattern like qwerty.") }
        if foundSeq { warnings.append("Contains a sequence like abc or 123.") }

        // Repeats: aaa, ababab.
        i = 0
        var foundRepeat = false
        while i < length - 2 {
            var j = i + 1
            while j < length && chars[j] == chars[i] { j += 1 }
            if j - i >= 3 { cover(i + 1..<j, cost: 0.05); foundRepeat = true; i = j } else { i += 1 }
        }
        if length >= 6 {
            for unit in 2...max(2, length / 2) {
                let u = String(chars.prefix(unit))
                if String(repeating: u, count: length / unit) + String(chars.prefix(length % unit)) == lower {
                    cover(unit..<length, cost: 0.05); foundRepeat = true; break
                }
            }
        }
        if foundRepeat { warnings.append("Repeated characters are easy to guess.") }

        // Years and dates.
        if let re = try? NSRegularExpression(pattern: "(19|20)\\d\\d|\\d{1,2}[./-]?\\d{1,2}[./-]?(19|20)?\\d\\d") {
            let ns = lower as NSString
            for m in re.matches(in: lower, range: NSRange(location: 0, length: ns.length)) {
                cover(m.range.location..<m.range.location + m.range.length, cost: 0.2)
                if !warnings.contains("Dates and years are easy to guess.") { warnings.append("Dates and years are easy to guess.") }
            }
        }

        let perChar = log2(Double(charsetSize(p)))
        var bits = weight.reduce(0) { $0 + $1 * perChar }
        // Predictable shape: one capital at the start and digits or a symbol at the end.
        if let f = p.first, f.isUppercase, p.dropFirst().allSatisfy({ !$0.isUppercase }) { bits -= 1 }
        if p.last.map({ $0.isNumber || $0.isPunctuation || $0.isSymbol }) == true, p.dropLast().contains(where: \.isLetter) { bits -= 1 }
        bits = max(bits, 4)
        let log10Guesses = bits * log10(2.0)

        let score: Int = switch log10Guesses {
        case ..<3: 0
        case ..<6: 1
        case ..<8: 2
        case ..<10: 3
        default: 4
        }
        if length < 12 { suggestions.append("Use at least 12 characters; length helps more than symbols.") }
        if charsetSize(p) <= 26 && length < 20 { suggestions.append("Mix in other kinds of characters, or make it much longer.") }
        if foundWord || foundRun || foundSeq || foundRepeat { suggestions.append("Avoid words, names, patterns and dates people can guess.") }
        if score >= 3 && suggestions.isEmpty { suggestions.append("Good. Use it for one account only.") }
        if score < 3 && !suggestions.contains(where: { $0.contains("phrase") }) {
            suggestions.append("A passphrase of 5 random words is strong and easy to remember.")
        }
        return PasswordReport(score: score, log10Guesses: log10Guesses, entropyBits: entropy, warnings: warnings, suggestions: suggestions)
    }

    public static func crackTime(_ seconds: Double) -> String {
        switch seconds {
        case ..<1: return "instantly"
        case ..<60: return "\(Int(seconds)) seconds"
        case ..<3600: return "\(Int(seconds / 60)) minutes"
        case ..<86_400: return "\(Int(seconds / 3600)) hours"
        case ..<(86_400 * 31): return "\(Int(seconds / 86_400)) days"
        case ..<(86_400 * 365): return "\(Int(seconds / 86_400 / 30.4)) months"
        case ..<(86_400 * 365 * 100): return "\(Int(seconds / 86_400 / 365)) years"
        case ..<(86_400 * 365 * 1_000_000): return "centuries"
        default: return "longer than the universe has existed"
        }
    }

    /// SHA-1 prefix and suffix for the Have I Been Pwned range API (k-anonymity: only 5 hex chars leave the device).
    public static func pwnedHash(_ password: String) -> (prefix: String, suffix: String) {
        let hex = Insecure.SHA1.hash(data: Data(password.utf8)).map { String(format: "%02X", $0) }.joined()
        return (String(hex.prefix(5)), String(hex.dropFirst(5)))
    }

    /// Times this password appears in known breaches, via the HIBP range API.
    public static func pwnedCount(_ password: String) async throws -> Int {
        let h = pwnedHash(password)
        var req = URLRequest(url: URL(string: "https://api.pwnedpasswords.com/range/\(h.prefix)")!)
        req.setValue("true", forHTTPHeaderField: "Add-Padding")
        req.setValue("NexUtility", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":")
            if parts.count == 2, parts[0].uppercased() == h.suffix { return Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0 }
        }
        return 0
    }
}

/// Random passwords and passphrases from the system's secure random generator.
public enum PasswordGenerator {
    public struct Options: Codable, Hashable, Sendable {
        public var length = 20
        public var lower = true, upper = true, digits = true, symbols = true
        public var avoidAmbiguous = true
        public var words = 6
        public var separator = "-"
        public var capitalize = true
        public var addNumber = true
        public init() {}
    }

    static let ambiguous = Set("Il1O0o|`'\"")

    public static func password(_ o: Options) -> String {
        var sets: [[Character]] = []
        if o.lower { sets.append(Array("abcdefghijklmnopqrstuvwxyz")) }
        if o.upper { sets.append(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")) }
        if o.digits { sets.append(Array("0123456789")) }
        if o.symbols { sets.append(Array("!@#$%^&*()-_=+[]{};:,.?/~")) }
        if sets.isEmpty { sets = [Array("abcdefghijklmnopqrstuvwxyz")] }
        if o.avoidAmbiguous { sets = sets.map { $0.filter { !ambiguous.contains($0) } } }
        let all = sets.flatMap { $0 }
        let n = max(o.length, sets.count)
        var g = SystemRandomNumberGenerator()
        // One from each chosen set, the rest from all, then shuffle.
        var chars = sets.map { $0.randomElement(using: &g)! }
        while chars.count < n { chars.append(all.randomElement(using: &g)!) }
        chars.shuffle(using: &g)
        return String(chars)
    }

    public static func passphrase(_ o: Options) -> String {
        var g = SystemRandomNumberGenerator()
        var ws = (0..<max(2, o.words)).map { _ in PassphraseWords.list.randomElement(using: &g)! }
        if o.capitalize { ws = ws.map { $0.prefix(1).uppercased() + $0.dropFirst() } }
        if o.addNumber { let i = Int.random(in: 0..<ws.count, using: &g); ws[i] += String(Int.random(in: 0...9, using: &g)) }
        return ws.joined(separator: o.separator)
    }

    public static func passwordBits(_ o: Options) -> Double {
        var n = 0
        if o.lower { n += 26 }; if o.upper { n += 26 }; if o.digits { n += 10 }; if o.symbols { n += 25 }
        if o.avoidAmbiguous { n -= (o.lower ? 1 : 0) + (o.upper ? 2 : 0) + (o.digits ? 2 : 0) }
        return Double(o.length) * log2(Double(max(n, 2)))
    }

    public static func passphraseBits(_ o: Options) -> Double {
        Double(max(2, o.words)) * log2(Double(PassphraseWords.list.count)) + (o.addNumber ? log2(10 * Double(max(2, o.words))) : 0)
    }
}
