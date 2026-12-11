import Foundation

/// What a code contains. Every case turns into the exact text standard scanners understand.
public enum QRContentType: String, Codable, CaseIterable, Sendable, Identifiable {
    case url, text, wifi, contact, email, sms, phone, location, event, social, crypto
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .url: "Link"
        case .text: "Text"
        case .wifi: "Wi-Fi"
        case .contact: "Contact"
        case .email: "Email"
        case .sms: "SMS"
        case .phone: "Phone"
        case .location: "Location"
        case .event: "Event"
        case .social: "Social"
        case .crypto: "Crypto"
        }
    }
    public var symbol: String {
        switch self {
        case .url: "link"
        case .text: "text.alignleft"
        case .wifi: "wifi"
        case .contact: "person.crop.rectangle"
        case .email: "envelope"
        case .sms: "message"
        case .phone: "phone"
        case .location: "mappin.and.ellipse"
        case .event: "calendar"
        case .social: "person.2"
        case .crypto: "bitcoinsign.circle"
        }
    }
}

public enum WiFiSecurity: String, Codable, CaseIterable, Sendable, Identifiable {
    case wpa = "WPA", wep = "WEP", none = "nopass"
    public var id: String { rawValue }
    public var title: String { self == .wpa ? "WPA/WPA2/WPA3" : self == .wep ? "WEP" : "None (open)" }
}

public enum SocialPlatform: String, Codable, CaseIterable, Sendable, Identifiable {
    case instagram, tiktok, x, youtube, linkedin, whatsapp, telegram, facebook, threads, github, mastodon
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .instagram: "Instagram"
        case .tiktok: "TikTok"
        case .x: "X"
        case .youtube: "YouTube"
        case .linkedin: "LinkedIn"
        case .whatsapp: "WhatsApp"
        case .telegram: "Telegram"
        case .facebook: "Facebook"
        case .threads: "Threads"
        case .github: "GitHub"
        case .mastodon: "Mastodon"
        }
    }
    public var placeholder: String {
        switch self {
        case .whatsapp: "Phone with country code, e.g. 436601234567"
        case .mastodon: "@user@server.social"
        case .linkedin: "Profile name from the link (in/…)"
        default: "Username"
        }
    }

    /// Universal links that open the app when it's installed and the website otherwise.
    public func url(for raw: String) -> String {
        var h = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.lowercased().hasPrefix("http") { return h }
        if h.hasPrefix("@") && self != .mastodon { h.removeFirst() }
        let e = h.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? h
        switch self {
        case .instagram: return "https://www.instagram.com/\(e)"
        case .tiktok: return "https://www.tiktok.com/@\(e)"
        case .x: return "https://x.com/\(e)"
        case .youtube: return "https://www.youtube.com/@\(e)"
        case .linkedin: return "https://www.linkedin.com/in/\(e)"
        case .whatsapp: return "https://wa.me/\(h.filter(\.isNumber))"
        case .telegram: return "https://t.me/\(e)"
        case .facebook: return "https://www.facebook.com/\(e)"
        case .threads: return "https://www.threads.net/@\(e)"
        case .github: return "https://github.com/\(e)"
        case .mastodon:
            let parts = h.split(separator: "@").map(String.init)
            if parts.count == 2 { return "https://\(parts[1])/@\(parts[0])" }
            return "https://mastodon.social/@\(e)"
        }
    }
}

public struct QRContent: Codable, Hashable, Sendable {
    public var type: QRContentType = .url
    public var text = ""
    // Wi-Fi
    public var ssid = ""
    public var password = ""
    public var security: WiFiSecurity = .wpa
    public var hidden = false
    // Contact
    public var firstName = ""
    public var lastName = ""
    public var organization = ""
    public var jobTitle = ""
    public var phone = ""
    public var mobile = ""
    public var email = ""
    public var website = ""
    public var street = ""
    public var city = ""
    public var postalCode = ""
    public var country = ""
    public var note = ""
    // Email / SMS
    public var subject = ""
    public var body = ""
    // Location
    public var latitude = ""
    public var longitude = ""
    public var placeName = ""
    public var useAppleMaps = true
    // Event
    public var eventTitle = ""
    public var eventStart = Date()
    public var eventEnd = Date().addingTimeInterval(3600)
    public var allDay = false
    public var eventLocation = ""
    // Social / crypto
    public var platform: SocialPlatform = .instagram
    public var coin = "bitcoin"
    public var amount = ""

    public init(type: QRContentType = .url) { self.type = type }

    public var isEmpty: Bool { payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || missing != nil }

    /// What still needs filling in before the code makes sense.
    public var missing: String? {
        switch type {
        case .url, .text: return text.isEmpty ? "Type the content." : nil
        case .wifi: return ssid.isEmpty ? "Type the network name." : (security != .none && password.isEmpty ? "Type the password." : nil)
        case .contact: return (firstName + lastName + organization).isEmpty ? "Type a name or company." : nil
        case .email: return email.isEmpty ? "Type the address." : nil
        case .sms, .phone: return phone.isEmpty ? "Type the number." : nil
        case .location: return Double(latitude) == nil || Double(longitude) == nil ? "Type latitude and longitude." : nil
        case .event: return eventTitle.isEmpty ? "Type a title." : nil
        case .social: return text.isEmpty ? "Type the username." : nil
        case .crypto: return text.isEmpty ? "Type the wallet address." : nil
        }
    }

    public var payload: String {
        switch type {
        case .url:
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty || t.contains("://") || t.hasPrefix("mailto:") || t.hasPrefix("tel:") { return t }
            return "https://" + t
        case .text: return text
        case .wifi:
            var s = "WIFI:T:\(security.rawValue);S:\(Self.wifiEscape(ssid));"
            if security != .none { s += "P:\(Self.wifiEscape(password));" }
            if hidden { s += "H:true;" }
            return s + ";"
        case .contact: return vCard
        case .email:
            var c = URLComponents()
            c.scheme = "mailto"
            c.path = email.trimmingCharacters(in: .whitespaces)
            var items: [URLQueryItem] = []
            if !subject.isEmpty { items.append(URLQueryItem(name: "subject", value: subject)) }
            if !body.isEmpty { items.append(URLQueryItem(name: "body", value: body)) }
            if !items.isEmpty { c.queryItems = items }
            return c.string ?? "mailto:\(email)"
        case .sms:
            let n = Self.phoneDigits(phone)
            return body.isEmpty ? "SMSTO:\(n)" : "SMSTO:\(n):\(body)"
        case .phone: return "tel:\(Self.phoneDigits(phone))"
        case .location:
            let lat = latitude.trimmingCharacters(in: .whitespaces), lon = longitude.trimmingCharacters(in: .whitespaces)
            if useAppleMaps {
                var s = "https://maps.apple.com/?ll=\(lat),\(lon)"
                if !placeName.isEmpty { s += "&q=" + (placeName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "") }
                return s
            }
            return "geo:\(lat),\(lon)" + (placeName.isEmpty ? "" : "?q=\(lat),\(lon)(\(placeName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))")
        case .event: return vEvent
        case .social: return platform.url(for: text)
        case .crypto:
            let addr = text.trimmingCharacters(in: .whitespaces)
            return "\(coin):\(addr)" + (amount.isEmpty ? "" : "?amount=\(amount.replacingOccurrences(of: ",", with: "."))")
        }
    }

    static func wifiEscape(_ s: String) -> String {
        var out = ""
        for c in s {
            if "\\;,:\"".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }

    static func phoneDigits(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        return (t.hasPrefix("+") ? "+" : "") + t.filter(\.isNumber)
    }

    static func vEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: "\n", with: "\\n")
    }

    var vCard: String {
        var l = ["BEGIN:VCARD", "VERSION:3.0", "N:\(Self.vEscape(lastName));\(Self.vEscape(firstName));;;"]
        let full = [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ")
        l.append("FN:\(Self.vEscape(full.isEmpty ? organization : full))")
        if !organization.isEmpty { l.append("ORG:\(Self.vEscape(organization))") }
        if !jobTitle.isEmpty { l.append("TITLE:\(Self.vEscape(jobTitle))") }
        if !phone.isEmpty { l.append("TEL;TYPE=WORK,VOICE:\(phone)") }
        if !mobile.isEmpty { l.append("TEL;TYPE=CELL:\(mobile)") }
        if !email.isEmpty { l.append("EMAIL;TYPE=INTERNET:\(email)") }
        if !website.isEmpty { l.append("URL:\(website)") }
        if !(street + city + postalCode + country).isEmpty {
            l.append("ADR;TYPE=WORK:;;\(Self.vEscape(street));\(Self.vEscape(city));;\(Self.vEscape(postalCode));\(Self.vEscape(country))")
        }
        if !note.isEmpty { l.append("NOTE:\(Self.vEscape(note))") }
        l.append("END:VCARD")
        return l.joined(separator: "\n")
    }

    var vEvent: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = allDay ? "yyyyMMdd" : "yyyyMMdd'T'HHmmss'Z'"
        var l = ["BEGIN:VEVENT", "SUMMARY:\(Self.vEscape(eventTitle))"]
        if allDay {
            let local = DateFormatter()
            local.locale = Locale(identifier: "en_US_POSIX"); local.dateFormat = "yyyyMMdd"
            l.append("DTSTART;VALUE=DATE:\(local.string(from: eventStart))")
            l.append("DTEND;VALUE=DATE:\(local.string(from: Calendar.current.date(byAdding: .day, value: 1, to: eventEnd) ?? eventEnd))")
        } else {
            l.append("DTSTART:\(f.string(from: eventStart))")
            l.append("DTEND:\(f.string(from: max(eventEnd, eventStart)))")
        }
        if !eventLocation.isEmpty { l.append("LOCATION:\(Self.vEscape(eventLocation))") }
        if !note.isEmpty { l.append("DESCRIPTION:\(Self.vEscape(note))") }
        l.append("END:VEVENT")
        return l.joined(separator: "\n")
    }

    /// A short line for the library list.
    public var summary: String {
        switch type {
        case .wifi: return ssid
        case .contact: return [firstName, lastName, organization].filter { !$0.isEmpty }.joined(separator: " ")
        case .email: return email
        case .sms, .phone: return phone
        case .location: return placeName.isEmpty ? "\(latitude), \(longitude)" : placeName
        case .event: return eventTitle
        case .social: return "\(platform.title) \(text)"
        default: return text.count > 80 ? String(text.prefix(80)) + "…" : text
        }
    }
}
