import Foundation

/// Removes tracking parameters and unwraps redirect and AMP links. Everything offline except `expand`.
public enum LinkCleaner {
    /// Parameters removed on every site.
    static let globalParams: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid", "li_fat_id",
        "igshid", "igsh", "mc_cid", "mc_eid", "mkt_tok", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking",
        "oly_anon_id", "oly_enc_id", "rb_clickid", "s_cid", "vero_conv", "vero_id", "wickedid", "_openstat", "spm", "scm",
        "zanpid", "ncid", "sr_share", "ref_src", "ref_url", "cmpid", "cmp", "trk", "trkcampaign", "trackingid", "mibextid",
        "si", "share_id", "_branch_match_id", "_branch_referrer", "ga_source", "ga_medium", "ga_campaign", "ga_content",
        "ga_term", "piwik_campaign", "piwik_kwd", "pk_campaign", "pk_kwd", "pk_source", "pk_medium", "matomo_campaign",
        "mtm_campaign", "mtm_source", "mtm_medium", "mtm_keyword", "mtm_content", "_ga", "_gl", "epik", "ef_id", "s_kwcid",
        "srsltid", "redirect_log_mongo_id", "redirect_mongo_id", "sb_referer_host", "ss_source", "ss_campaign_id",
        "click_id", "clickid", "campaign_id", "ad_id", "adset_id", "irclickid", "irgwc", "awc", "cjevent", "cjdata",
        "at_medium", "at_campaign", "at_custom1", "at_custom2", "at_custom3", "at_custom4", "wt_mc", "wt_zmc", "itm_source",
        "itm_medium", "itm_campaign", "int_source", "int_medium", "int_campaign", "hootPostID", "ml_subscriber", "ml_subscriber_hash",
    ]
    /// Parameter prefixes removed everywhere.
    static let globalPrefixes = ["utm_", "pk_", "mtm_", "hsa_", "ga_", "__s", "_hs", "oly_", "vero_", "stm_"]

    /// Extra parameters for specific sites (host suffix → names).
    static let siteParams: [String: Set<String>] = [
        "youtube.com": ["feature", "pp", "si", "ab_channel", "embeds_referring_euri", "source_ve_path"],
        "youtu.be": ["feature", "si", "pp"],
        "x.com": ["s", "t", "ref_src", "ref_url"],
        "twitter.com": ["s", "t", "ref_src", "ref_url"],
        "instagram.com": ["igsh", "igshid", "img_index", "utm_source"],
        "tiktok.com": ["_t", "_r", "is_from_webapp", "sender_device", "sender_web_id", "is_copy_url", "share_app_id", "share_link_id", "tt_from", "u_code", "timestamp", "user_id", "sec_user_id", "social_share_type", "source", "refer"],
        "spotify.com": ["si", "context", "nd", "dl_branch", "utm_source"],
        "amazon.": ["tag", "ref", "ref_", "psc", "pd_rd_r", "pd_rd_w", "pd_rd_wg", "pd_rd_i", "pf_rd_r", "pf_rd_p", "pf_rd_s", "pf_rd_t", "pf_rd_i", "pf_rd_m", "content-id", "crid", "dib", "dib_tag", "sprefix", "sr", "qid", "linkCode", "linkId", "th", "smid", "_encoding", "creativeASIN", "ascsubtag", "camp", "creative", "keywords"],
        "google.": ["ved", "ei", "sa", "usg", "oq", "gs_lcp", "gs_lp", "sclient", "uact", "bih", "biw", "sxsrf", "rlz", "sourceid", "aqs", "iflsig", "sca_esv", "sca_upv", "source", "uds", "client", "gs_l", "gs_ssp", "dpr", "fbs"],
        "facebook.com": ["mibextid", "rdid", "share_url", "__tn__", "__cft__", "eav", "paipv", "sfnsn", "extid", "ref", "fref", "hc_ref", "comment_tracking", "acontext"],
        "linkedin.com": ["trk", "trackingId", "lipi", "lici", "midToken", "midSig", "trkEmail", "eid", "refId", "originalSubdomain", "rcm"],
        "reddit.com": ["share_id", "ref", "ref_source", "rdt", "context"],
        "aliexpress.": ["spm", "scm", "aff_platform", "aff_trace_key", "algo_expid", "algo_pvid", "btsid", "ws_ab_test", "pdp_npi", "sk", "aff_fcid", "aff_fsk", "terminal_id", "gatewayAdapt", "_randl_shipto", "pdp_ext_f", "srcSns", "spreadType", "bizType", "social_params", "tt", "aff_short_key", "businessType", "platform", "templateId", "shareId"],
        "ebay.": ["_trkparms", "_trksid", "hash", "amdata", "mkevt", "mkcid", "mkrid", "campid", "toolid", "customid", "_from", "_sacat", "itmmeta"],
        "bing.com": ["form", "sp", "pq", "sc", "qs", "sk", "cvid", "ghsh", "ghacc", "ghpl"],
        "medium.com": ["source", "sk"],
        "etsy.com": ["click_key", "click_sum", "ref", "pro", "frs", "sts", "ga_order", "ga_search_type", "ga_view_type", "ga_search_query", "organic_search_click", "plkey"],
    ]

    public struct Result: Sendable, Equatable {
        public let original: String
        public let cleaned: String
        public let removed: [String]
        public var changed: Bool { original != cleaned }
    }

    public static func clean(_ raw: String) -> Result {
        let original = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var removed: [String] = []
        var current = original
        // Unwrap redirect wrappers (up to 3 levels).
        for _ in 0..<3 {
            guard let unwrapped = unwrap(current) else { break }
            removed.append("redirect wrapper")
            current = unwrapped
        }
        if let deAMP = unAMP(current) { current = deAMP; removed.append("AMP") }
        guard var c = URLComponents(string: current), let host = c.host?.lowercased() else {
            return Result(original: original, cleaned: current, removed: removed)
        }
        var extra = Set<String>()
        for (site, params) in siteParams where hostMatches(host, site) {
            extra.formUnion(params)
        }
        if let items = c.queryItems {
            let kept = items.filter { item in
                let n = item.name
                let lower = n.lowercased()
                let drop = globalParams.contains(lower) || globalParams.contains(n) || globalPrefixes.contains { lower.hasPrefix($0) }
                    || extra.contains(n) || extra.contains(lower)
                if drop { removed.append(n) }
                return !drop
            }
            c.queryItems = kept.isEmpty ? nil : kept
        }
        // Amazon: /dp/ASIN/ref=… path tracking.
        if host.contains("amazon."), let r = c.path.range(of: "/ref=") { removed.append("ref path"); c.path = String(c.path[..<r.lowerBound]) }
        // Fragments used only for tracking.
        if let f = c.fragment, f.hasPrefix("utm_") || f.hasPrefix(":~:text=") == false && f.contains("utm_") { c.fragment = nil; removed.append("#tracking") }
        let cleaned = c.string ?? current
        return Result(original: original, cleaned: cleaned, removed: removed)
    }

    /// "youtube.com" matches youtube.com and m.youtube.com; "amazon." matches amazon.de and www.amazon.co.uk.
    static func hostMatches(_ host: String, _ site: String) -> Bool {
        if site.hasSuffix(".") { return host.hasPrefix(site) || host.contains("." + site) }
        return host == site || host.hasSuffix("." + site)
    }

    /// google.com/url?q=, l.facebook.com/l.php?u=, out.reddit.com, l.instagram.com, safelinks …
    static func unwrap(_ s: String) -> String? {
        guard let c = URLComponents(string: s), let host = c.host?.lowercased() else { return nil }
        let params: [String: [String]] = [
            "google.": ["q", "url"], "facebook.com": ["u"], "instagram.com": ["u"], "reddit.com": ["url"],
            "safelinks.protection.outlook.com": ["url"], "youtube.com": ["q"], "linkedin.com": ["url"], "slack-redir.net": ["url"],
            "t.umblr.com": ["z"], "steamcommunity.com": ["url"], "vk.com": ["to"], "deviantart.com": ["outgoing"],
        ]
        let isRedirectPath = ["/url", "/l.php", "/redirect", "/link", "/away.php", "/linkfilter/", "/r/", "/out", "/redir"].contains { c.path.hasPrefix($0) }
            || host.hasPrefix("out.") || host.hasPrefix("l.") || host.hasPrefix("lm.") || host.contains("safelinks") || host == "slack-redir.net"
        guard isRedirectPath else { return nil }
        for (h, names) in params where host.contains(h) {
            for n in names {
                if let v = c.queryItems?.first(where: { $0.name == n })?.value, v.lowercased().hasPrefix("http") { return v }
            }
        }
        return nil
    }

    static func unAMP(_ s: String) -> String? {
        guard var c = URLComponents(string: s), let host = c.host?.lowercased() else { return nil }
        // https://www.google.com/amp/s/example.com/page
        if host.contains("google."), c.path.hasPrefix("/amp/") {
            var rest = String(c.path.dropFirst(5))
            let secure = rest.hasPrefix("s/")
            if secure { rest = String(rest.dropFirst(2)) }
            return (secure ? "https://" : "http://") + rest
        }
        // example-com.cdn.ampproject.org/c/s/example.com/page
        if host.hasSuffix("cdn.ampproject.org") {
            let parts = c.path.split(separator: "/", maxSplits: 3).map(String.init)
            if parts.count >= 3, parts[0] == "c" || parts[0] == "v" {
                let secure = parts[1] == "s"
                let rest = secure ? parts.dropFirst(2).joined(separator: "/") : parts.dropFirst(1).joined(separator: "/")
                return (secure ? "https://" : "http://") + rest
            }
        }
        var changed = false
        if c.path.hasSuffix("/amp") || c.path.hasSuffix("/amp/") {
            c.path = c.path.replacingOccurrences(of: "/amp/?$", with: "", options: .regularExpression); changed = true
        }
        if c.path.contains("/amp/") && host.hasPrefix("amp.") == false && c.path.hasPrefix("/amp/") {
            c.path = String(c.path.dropFirst(4)); changed = true
        }
        if let items = c.queryItems, items.contains(where: { $0.name == "amp" || $0.name == "outputType" && $0.value == "amp" }) {
            let kept = items.filter { $0.name != "amp" && !($0.name == "outputType" && $0.value == "amp") }
            c.queryItems = kept.isEmpty ? nil : kept
            changed = true
        }
        if host.hasPrefix("amp.") { c.host = String(host.dropFirst(4)); changed = true }
        return changed ? c.string : nil
    }

    /// Finds every link in `text`, cleans it and puts it back.
    public static func cleanAll(in text: String) -> (String, [Result]) {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return (text, []) }
        let ns = NSMutableString(string: text)
        var results: [Result] = []
        let matches = detector.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        for m in matches.reversed() {
            let s = (text as NSString).substring(with: m.range)
            guard s.lowercased().hasPrefix("http") || s.contains(".") else { continue }
            let r = clean(s)
            results.insert(r, at: 0)
            if r.changed { ns.replaceCharacters(in: m.range, with: r.cleaned) }
        }
        return (ns as String, results)
    }

    /// Follows redirects (HEAD, then GET when a server refuses HEAD) and returns the final URL. Network.
    public static func expand(_ s: String) async throws -> String {
        guard let url = URL(string: s) else { throw CodecError("This isn't a link.") }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "HEAD"
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        do {
            let (_, response) = try await session.data(for: req)
            if let final = response.url?.absoluteString, (response as? HTTPURLResponse)?.statusCode ?? 0 < 400 { return final }
        } catch {}
        req.httpMethod = "GET"
        let (_, response) = try await session.data(for: req)
        return response.url?.absoluteString ?? s
    }
}
