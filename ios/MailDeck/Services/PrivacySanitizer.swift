import Foundation

struct PrivacySanitizeResult {
    var sanitizedHTML: String
    var blockedRemoteImageCount: Int
    var suspectedPixelCount: Int
    var strippedDangerousTagCount: Int

    var hasBlockedTracking: Bool {
        blockedRemoteImageCount > 0 || strippedDangerousTagCount > 0
    }
}

enum PrivacySanitizer {
    private static let trackingParams: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "msclkid", "yclid", "twclid",
        "mc_cid", "mc_eid", "mkt_tok", "igshid", "spm", "ref_src", "ref_url",
        "oly_enc_id", "oly_anon_id", "_hsenc", "_hsmi", "hsctatracking",
        "vero_id", "vero_conv", "s_kwcid", "pk_campaign", "pk_kwd",
        "ck_subscriber_id", "email_id", "eid", "mid", "trk", "trkinfo"
    ]

    private static let trackerHints: [String] = [
        "/open", "/track", "/pixel", "/beacon", "/tr/", "/wf/open",
        "mailtrack", "list-manage.com/track", "sendgrid.net/wf/open",
        "mandrillapp.com/track", "t.co/", "click.", "open.", "trk.",
        "analytics", "collect?", "transparent.gif", "spacer.gif", "1x1"
    ]

    static func sanitize(html: String, blockRemoteImages: Bool) -> PrivacySanitizeResult {
        var result = html
        var stripped = 0
        var blocked = 0
        var pixels = 0

        let blockPatterns = [
            #"(?is)<script\b[^>]*>.*?</script>"#,
            #"(?is)<iframe\b[^>]*>.*?</iframe>"#,
            #"(?is)<object\b[^>]*>.*?</object>"#,
            #"(?is)<embed\b[^>]*>.*?</embed>"#,
            #"(?is)<embed\b[^>]*/?>"#,
            #"(?is)<audio\b[^>]*>.*?</audio>"#,
            #"(?is)<video\b[^>]*>.*?</video>"#,
            #"(?is)<form\b[^>]*>.*?</form>"#,
            #"(?is)<svg\b[^>]*>.*?</svg>"#
        ]
        for p in blockPatterns { stripped += removeMatches(p, in: &result) }

        let selfPatterns = [
            #"(?i)<link\b[^>]*>"#,
            #"(?i)<meta\b[^>]*http-equiv\s*=\s*["']?refresh["']?[^>]*>"#,
            #"(?i)<base\b[^>]*>"#,
            #"(?i)<source\b[^>]*>"#
        ]
        for p in selfPatterns { stripped += removeMatches(p, in: &result) }

        result = replaceMatches(#"(?i)\s+on[a-z]+\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#, in: result, with: "")
        result = replaceMatches(#"(?i)\s+ping\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#, in: result, with: "")

        if blockRemoteImages {
            let cssURL = #"(?i)url\(\s*["']?(?:https?:|//)[^)"']*["']?\s*\)"#
            let cssCount = countMatches(cssURL, in: result)
            if cssCount > 0 { blocked += cssCount; result = replaceMatches(cssURL, in: result, with: "none") }

            let bgAttr = #"(?i)\s+background\s*=\s*(?:"(?:https?:|//)[^"]*"|'(?:https?:|//)[^']*'|(?:https?:|//)[^\s>]+)"#
            let bgCount = countMatches(bgAttr, in: result)
            if bgCount > 0 { blocked += bgCount; result = replaceMatches(bgAttr, in: result, with: "") }

            result = replaceMatches(#"(?i)\s+srcset\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#, in: result, with: "")

            if let regex = try? NSRegularExpression(pattern: #"(?is)<img\b[^>]*>"#) {
                let ns = result as NSString
                let mutable = NSMutableString(string: result)
                for m in regex.matches(in: result, range: NSRange(location: 0, length: ns.length)).reversed() {
                    let tag = ns.substring(with: m.range)
                    guard isRemoteImg(tag) else { continue }
                    blocked += 1
                    if isSuspectedPixel(tag) {
                        pixels += 1
                        mutable.replaceCharacters(in: m.range, with: "")
                    } else {
                        mutable.replaceCharacters(in: m.range, with: "<span style=\"display:inline-block;padding:2px 6px;margin:2px;font-size:11px;color:#64748b;border:1px dashed #cbd5e1;border-radius:4px;\">已拦截远程图片</span>")
                    }
                }
                result = mutable as String
            }
        }

        return PrivacySanitizeResult(
            sanitizedHTML: result,
            blockedRemoteImageCount: blocked,
            suspectedPixelCount: pixels,
            strippedDangerousTagCount: stripped
        )
    }

    static func cleanTrackingURL(_ url: URL) -> URL {
        guard var comp = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comp.queryItems, !items.isEmpty else { return url }
        let filtered = items.filter {
            let l = $0.name.lowercased()
            return !l.hasPrefix("utm_") && !l.hasPrefix("ga_") && !l.hasPrefix("mtm_") && !trackingParams.contains(l)
        }
        guard filtered.count != items.count else { return url }
        comp.queryItems = filtered.isEmpty ? nil : filtered
        return comp.url ?? url
    }

    private static func isRemoteImg(_ tag: String) -> Bool {
        guard let src = extractAttr("src", from: tag.lowercased()) else { return false }
        let t = src.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("http://") || t.hasPrefix("https://") || t.hasPrefix("//")
    }

    private static func isSuspectedPixel(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        if let w = extractNum("width", from: lower), w <= 3 { return true }
        if let h = extractNum("height", from: lower), h <= 3 { return true }
        for s in ["display:none", "display: none", "visibility:hidden", "opacity:0", "width:1px", "height:1px", "width:0", "height:0"] where lower.contains(s) { return true }
        if let src = extractAttr("src", from: lower) {
            for hint in trackerHints where src.contains(hint) { return true }
        }
        return false
    }

    private static func extractAttr(_ name: String, from tag: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", options: .caseInsensitive) else { return nil }
        let ns = tag as NSString
        guard let m = regex.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)) else { return nil }
        for g in 1...3 where m.range(at: g).location != NSNotFound { return ns.substring(with: m.range(at: g)) }
        return nil
    }

    private static func extractNum(_ name: String, from tag: String) -> Int? {
        guard let raw = extractAttr(name, from: tag) else { return nil }
        return Int(raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "px", with: ""))
    }

    private static func countMatches(_ p: String, in text: String) -> Int {
        (try? NSRegularExpression(pattern: p))?.numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) ?? 0
    }

    private static func removeMatches(_ p: String, in text: inout String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: p) else { return 0 }
        let r = NSRange(location: 0, length: (text as NSString).length)
        let n = regex.numberOfMatches(in: text, range: r)
        if n > 0 { text = regex.stringByReplacingMatches(in: text, range: r, withTemplate: "") }
        return n
    }

    private static func replaceMatches(_ p: String, in text: String, with t: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: p) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: t)
    }
}
