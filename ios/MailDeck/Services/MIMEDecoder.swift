import Foundation
import CoreFoundation

enum MIMEDecoder {
    static func decodeHeader(_ input: String) -> String {
        let unfolded = input
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        let pattern = #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return unfolded.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let ns = unfolded as NSString
        let matches = regex.matches(in: unfolded, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return unfolded.trimmingCharacters(in: .whitespacesAndNewlines) }

        var result = ""
        var lastEnd = 0
        for (idx, match) in matches.enumerated() {
            let between = ns.substring(with: NSRange(location: lastEnd, length: match.range.location - lastEnd))
            if idx == 0 || !between.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result += between
            }
            let charset = ns.substring(with: match.range(at: 1))
            let enc = ns.substring(with: match.range(at: 2)).uppercased()
            let text = ns.substring(with: match.range(at: 3))
            let rawData: Data? = (enc == "B")
                ? Data(base64Encoded: text.replacingOccurrences(of: " ", with: ""), options: .ignoreUnknownCharacters)
                : decodeQP(text.replacingOccurrences(of: "_", with: " "), isHeader: true)
            if let data = rawData, let decoded = decodeString(data: data, charset: charset) {
                result += decoded
            } else {
                result += ns.substring(with: match.range)
            }
            lastEnd = match.range.location + match.range.length
        }
        if lastEnd < ns.length { result += ns.substring(from: lastEnd) }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeString(data: Data, charset: String) -> String? {
        let lower = charset.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        if lower.isEmpty || lower == "utf-8" || lower == "utf8" {
            return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        }
        if lower == "gb18030" || lower == "gbk" || lower == "gb2312" {
            let cfEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            return String(data: data, encoding: String.Encoding(rawValue: cfEnc)) ?? String(data: data, encoding: .utf8)
        }
        if lower == "big5" {
            let cfEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
            return String(data: data, encoding: String.Encoding(rawValue: cfEnc)) ?? String(data: data, encoding: .utf8)
        }
        let cfEnc = CFStringConvertIANACharSetNameToEncoding(lower as CFString)
        if cfEnc != kCFStringEncodingInvalidId {
            let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
            if let s = String(data: data, encoding: String.Encoding(rawValue: nsEnc)) { return s }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private static func decodeQP(_ input: String, isHeader: Bool) -> Data {
        var bytes: [UInt8] = []
        let utf8 = Array(input.utf8)
        var i = 0
        while i < utf8.count {
            let b = utf8[i]
            if b == 61 {
                if i + 2 < utf8.count {
                    let b1 = utf8[i + 1], b2 = utf8[i + 2]
                    if !isHeader && b1 == 13 && b2 == 10 { i += 3; continue }
                    if let hi = hexVal(b1), let lo = hexVal(b2) {
                        bytes.append(hi << 4 | lo); i += 3; continue
                    }
                }
                if !isHeader && i + 1 < utf8.count && utf8[i + 1] == 10 { i += 2; continue }
            }
            bytes.append(b); i += 1
        }
        return Data(bytes)
    }

    private static func hexVal(_ b: UInt8) -> UInt8? {
        switch b {
        case 48...57: return b - 48
        case 65...70: return b - 55
        case 97...102: return b - 87
        default: return nil
        }
    }

    static func parseHeaders(_ raw: String) -> [String: String] {
        var dict: [String: String] = [:]
        var cur: String?
        for line in raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), let k = cur {
                dict[k, default: ""] += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                dict[k] = dict[k].map { $0 + ", " + v } ?? v
                cur = k
            }
        }
        return dict
    }

    static func extractBody(from raw: String) -> (plain: String, html: String?) {
        let norm = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let (h, b) = splitHeaderBody(norm)
        var plains: [String] = [], htmls: [String] = []
        collectParts(headers: parseHeaders(h), body: b, plains: &plains, htmls: &htmls)
        let html = htmls.isEmpty ? nil : htmls.joined(separator: "\n")
        let plain = !plains.isEmpty
            ? plains.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            : (html.map(stripHTML) ?? b.trimmingCharacters(in: .whitespacesAndNewlines))
        return (plain, html)
    }

    private static func splitHeaderBody(_ s: String) -> (String, String) {
        if let r = s.range(of: "\n\n") {
            return (String(s[..<r.lowerBound]), String(s[r.upperBound...]))
        }
        return (s, "")
    }

    private static func collectParts(headers: [String: String], body: String, plains: inout [String], htmls: inout [String]) {
        let ct = headers["content-type"] ?? "text/plain; charset=utf-8"
        let lowerCT = ct.lowercased()
        let cte = (headers["content-transfer-encoding"] ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        if (headers["content-disposition"] ?? "").lowercased().hasPrefix("attachment") { return }

        if lowerCT.contains("multipart/"), let boundary = extractParam("boundary", from: ct) {
            for chunk in body.components(separatedBy: "--" + boundary).dropFirst() {
                let t = chunk.trimmingCharacters(in: .newlines)
                if t.isEmpty || t == "--" || t.hasPrefix("--") { continue }
                let (sh, sb) = splitHeaderBody(t)
                collectParts(headers: parseHeaders(sh), body: sb, plains: &plains, htmls: &htmls)
            }
            return
        }

        let charset = extractParam("charset", from: ct) ?? "utf-8"
        let data: Data
        switch cte {
        case "base64":
            let cleaned = body.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: " ", with: "")
            data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) ?? Data(body.utf8)
        case "quoted-printable":
            data = decodeQP(body, isHeader: false)
        default:
            data = Data(body.utf8)
        }
        guard let text = decodeString(data: data, charset: charset) else { return }
        if lowerCT.contains("text/html") {
            htmls.append(text)
        } else if lowerCT.contains("text/plain") || !lowerCT.contains("/") {
            plains.append(text)
        }
    }

    private static func extractParam(_ name: String, from value: String) -> String? {
        let pattern = "\(name)\\s*=\\s*(?:\"([^\"]+)\"|([^;\\s]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = value as NSString
        guard let m = regex.firstMatch(in: value, range: NSRange(location: 0, length: ns.length)) else { return nil }
        if m.range(at: 1).location != NSNotFound { return ns.substring(with: m.range(at: 1)) }
        if m.range(at: 2).location != NSNotFound { return ns.substring(with: m.range(at: 2)) }
        return nil
    }

    static func stripHTML(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: #"(?is)<(script|style).*?>.*?</\1>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)</(p|div|tr|li|h[1-6])>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        for (k, v) in ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&amp;": "&", "&quot;": "\"", "&#39;": "'"] {
            text = text.replacingOccurrences(of: k, with: v)
        }
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseDate(_ raw: String) -> Date? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
        let fmts = ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss Z", "dd MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z"]
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        for f in fmts { df.dateFormat = f; if let d = df.date(from: cleaned) { return d } }
        return nil
    }

    static func encodeRFC2047(_ text: String) -> String {
        if text.allSatisfy({ $0.isASCII && $0.asciiValue.map({ $0 >= 32 && $0 <= 126 }) == true }) { return text }
        return "=?UTF-8?B?\(Data(text.utf8).base64EncodedString())?="
    }
}
