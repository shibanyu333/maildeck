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
    private static let trackingParamExact: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "msclkid", "yclid", "twclid",
        "mc_cid", "mc_eid", "mkt_tok", "igshid", "spm", "ref_src", "ref_url",
        "oly_enc_id", "oly_anon_id", "_hsenc", "_hsmi", "hsctatracking",
        "vero_id", "vero_conv", "s_kwcid", "pk_campaign", "pk_kwd",
        "ck_subscriber_id", "email_id", "eid", "mid", "trk", "trkinfo"
    ]

    private static let trackerURLHints: [String] = [
        "/open", "/track", "/pixel", "/beacon", "/tr/", "/wf/open",
        "mailtrack", "list-manage.com/track", "sendgrid.net/wf/open",
        "mandrillapp.com/track", "t.co/", "click.", "open.", "trk.",
        "analytics", "collect?", "transparent.gif", "spacer.gif", "1x1"
    ]

    static func sanitize(html: String, blockRemoteImages: Bool) -> PrivacySanitizeResult {
        var result = html
        var strippedCount = 0
        var blockedImages = 0
        var suspectedPixels = 0

        // 1. Strip dangerous / active tags completely
        let dangerousBlockPatterns = [
            #"(?is)<script\b[^>]*>.*?</script>"#,
            #"(?is)<iframe\b[^>]*>.*?</iframe>"#,
            #"(?is)<object\b[^>]*>.*?</object>"#,
            #"(?is)<embed\b[^>]*>.*?</embed>"#,
            #"(?is)<embed\b[^>]*/?>"#,
            #"(?is)<applet\b[^>]*>.*?</applet>"#,
            #"(?is)<audio\b[^>]*>.*?</audio>"#,
            #"(?is)<video\b[^>]*>.*?</video>"#,
            #"(?is)<form\b[^>]*>.*?</form>"#,
            #"(?is)<svg\b[^>]*>.*?</svg>"# // avoid SVG remote refs / scripts
        ]
        for pattern in dangerousBlockPatterns {
            let count = removeMatches(pattern, in: &result)
            strippedCount += count
        }

        // 2. Strip external stylesheets, refresh redirects, ping/preload links
        let dangerousSelfClosing = [
            #"(?i)<link\b[^>]*>"#,
            #"(?i)<meta\b[^>]*http-equiv\s*=\s*["']?refresh["']?[^>]*>"#,
            #"(?i)<base\b[^>]*>"#,
            #"(?i)<source\b[^>]*>"#
        ]
        for pattern in dangerousSelfClosing {
            let count = removeMatches(pattern, in: &result)
            strippedCount += count
        }

        // 3. Strip inline event handlers (onclick=, onload=, onerror=, etc.) and ping=
        result = replaceMatches(#"(?i)\s+on[a-z]+\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#, in: result, with: "")
        result = replaceMatches(#"(?i)\s+ping\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#, in: result, with: "")

        // 4. Block remote CSS url(...) references (e.g. background-image tracking pixels)
        if blockRemoteImages {
            let cssURLPattern = #"(?i)url\(\s*["']?(?:https?:|//)[^)"']*["']?\s*\)"#
            let cssCount = countMatches(cssURLPattern, in: result)
            if cssCount > 0 {
                blockedImages += cssCount
                result = replaceMatches(cssURLPattern, in: result, with: "none")
            }

            // Strip legacy HTML background="http..." attributes
            let bgAttrPattern = #"(?i)\s+background\s*=\s*(?:"(?:https?:|//)[^"]*"|'(?:https?:|//)[^']*'|(?:https?:|//)[^\s>]+)"#
            let bgCount = countMatches(bgAttrPattern, in: result)
            if bgCount > 0 {
                blockedImages += bgCount
                result = replaceMatches(bgAttrPattern, in: result, with: "")
            }

            // Strip srcset pointing to remote hosts
            result = replaceMatches(#"(?i)\s+srcset\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#, in: result, with: "")

            // Inspect and neutralize <img> tags with remote sources
            let imgPattern = #"(?is)<img\b[^>]*>"#
            if let regex = try? NSRegularExpression(pattern: imgPattern) {
                let ns = result as NSString
                let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
                let mutable = NSMutableString(string: result)
                for match in matches.reversed() {
                    let tag = ns.substring(with: match.range)
                    guard isRemoteImageTag(tag) else { continue }
                    blockedImages += 1
                    if isSuspectedTrackingPixel(tag) {
                        suspectedPixels += 1
                        mutable.replaceCharacters(in: match.range, with: "")
                    } else {
                        let placeholder = "<span style=\"display:inline-block;padding:2px 6px;margin:2px;font-size:11px;color:#64748b;border:1px dashed #cbd5e1;border-radius:4px;background:rgba(148,163,184,0.08);\">已拦截远程图片</span>"
                        mutable.replaceCharacters(in: match.range, with: placeholder)
                    }
                }
                result = mutable as String
            }
        }

        return PrivacySanitizeResult(
            sanitizedHTML: result,
            blockedRemoteImageCount: blockedImages,
            suspectedPixelCount: suspectedPixels,
            strippedDangerousTagCount: strippedCount
        )
    }

    static func cleanTrackingURL(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems, !items.isEmpty else {
            return url
        }
        let filtered = items.filter { item in
            let lower = item.name.lowercased()
            if lower.hasPrefix("utm_") || lower.hasPrefix("ga_") || lower.hasPrefix("mtm_") {
                return false
            }
            return !trackingParamExact.contains(lower)
        }
        if filtered.count == items.count {
            return url
        }
        components.queryItems = filtered.isEmpty ? nil : filtered
        return components.url ?? url
    }

    private static func isRemoteImageTag(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        if let src = extractAttr("src", from: lower) {
            let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") || trimmed.hasPrefix("//")
        }
        return false
    }

    private static func isSuspectedTrackingPixel(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        // Check explicit tiny width / height attributes
        if let w = extractNumericAttr("width", from: lower), w <= 3 { return true }
        if let h = extractNumericAttr("height", from: lower), h <= 3 { return true }
        // Check hidden CSS styling
        if lower.contains("display:none") || lower.contains("display: none")
            || lower.contains("visibility:hidden") || lower.contains("visibility: hidden")
            || lower.contains("opacity:0") || lower.contains("opacity: 0") {
            return true
        }
        if lower.contains("width:1px") || lower.contains("width: 1px")
            || lower.contains("height:1px") || lower.contains("height: 1px")
            || lower.contains("width:0") || lower.contains("height:0") {
            return true
        }
        // Check known tracker URL patterns
        if let src = extractAttr("src", from: lower) {
            for hint in trackerURLHints where src.contains(hint) {
                return true
            }
        }
        return false
    }

    private static func extractAttr(_ name: String, from tag: String) -> String? {
        let pattern = "\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = tag as NSString
        guard let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)) else { return nil }
        for group in 1...3 {
            let r = match.range(at: group)
            if r.location != NSNotFound { return ns.substring(with: r) }
        }
        return nil
    }

    private static func extractNumericAttr(_ name: String, from tag: String) -> Int? {
        guard let raw = extractAttr(name, from: tag) else { return nil }
        let digits = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "px", with: "")
        return Int(digits)
    }

    private static func countMatches(_ pattern: String, in text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func removeMatches(_ pattern: String, in text: inout String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return 0 }
        let range = NSRange(location: 0, length: (text as NSString).length)
        let count = regex.numberOfMatches(in: text, range: range)
        if count > 0 {
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        return count
    }

    private static func replaceMatches(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
