import Foundation
import CoreFoundation

enum MIMEDecoder {
    /// Decodes RFC 2047 encoded words like `=?UTF-8?B?...?=` and `=?GB18030?Q?...?=`.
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
        guard !matches.isEmpty else {
            return unfolded.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var result = ""
        var lastEnd = 0
        for (idx, match) in matches.enumerated() {
            let betweenRange = NSRange(location: lastEnd, length: match.range.location - lastEnd)
            let between = ns.substring(with: betweenRange)
            if idx == 0 || !between.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result += between
            }

            let charset = ns.substring(with: match.range(at: 1))
            let encoding = ns.substring(with: match.range(at: 2)).uppercased()
            let encodedText = ns.substring(with: match.range(at: 3))

            let rawData: Data?
            if encoding == "B" {
                let padded = encodedText.replacingOccurrences(of: " ", with: "")
                rawData = Data(base64Encoded: padded, options: .ignoreUnknownCharacters)
            } else {
                rawData = decodeQuotedPrintable(encodedText.replacingOccurrences(of: "_", with: " "), isHeader: true)
            }

            if let data = rawData, let decoded = decodeString(data: data, charset: charset) {
                result += decoded
            } else {
                result += ns.substring(with: match.range)
            }
            lastEnd = match.range.location + match.range.length
        }

        if lastEnd < ns.length {
            result += ns.substring(from: lastEnd)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeString(data: Data, charset: String) -> String? {
        let lower = charset.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        if lower == "utf-8" || lower == "utf8" || lower.isEmpty {
            return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        }
        if lower == "us-ascii" || lower == "ascii" {
            return String(data: data, encoding: .ascii) ?? String(data: data, encoding: .utf8)
        }
        if lower == "iso-8859-1" || lower == "latin1" {
            return String(data: data, encoding: .isoLatin1)
        }
        if lower == "gb18030" || lower == "gbk" || lower == "gb2312" {
            let cfEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            return String(data: data, encoding: String.Encoding(rawValue: cfEnc))
                ?? String(data: data, encoding: .utf8)
        }
        if lower == "big5" {
            let cfEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
            return String(data: data, encoding: String.Encoding(rawValue: cfEnc))
                ?? String(data: data, encoding: .utf8)
        }
        let cfEnc = CFStringConvertIANACharSetNameToEncoding(lower as CFString)
        if cfEnc != kCFStringEncodingInvalidId {
            let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
            if let s = String(data: data, encoding: String.Encoding(rawValue: nsEnc)) {
                return s
            }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    static func decodeQuotedPrintable(_ input: String, isHeader: Bool = false) -> Data {
        var bytes: [UInt8] = []
        let utf8 = Array(input.utf8)
        var i = 0
        while i < utf8.count {
            let b = utf8[i]
            if b == 61 { // '='
                if i + 2 < utf8.count {
                    let b1 = utf8[i + 1]
                    let b2 = utf8[i + 2]
                    if !isHeader && b1 == 13 && b2 == 10 { // soft break CRLF
                        i += 3
                        continue
                    }
                    if let hi = hexValue(b1), let lo = hexValue(b2) {
                        bytes.append(hi << 4 | lo)
                        i += 3
                        continue
                    }
                }
                if !isHeader && i + 1 < utf8.count && utf8[i + 1] == 10 { // soft break LF
                    i += 2
                    continue
                }
            }
            bytes.append(b)
            i += 1
        }
        return Data(bytes)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48
        case 65...70: return byte - 55
        case 97...102: return byte - 87
        default: return nil
        }
    }

    static func parseHeaders(_ rawHeaders: String) -> [String: String] {
        var dict: [String: String] = [:]
        var currentKey: String?
        let normalized = rawHeaders.replacingOccurrences(of: "\r\n", with: "\n")
        for line in normalized.components(separatedBy: "\n") {
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), let key = currentKey {
                dict[key, default: ""] += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if let existing = dict[key], !existing.isEmpty {
                    dict[key] = existing + ", " + value
                } else {
                    dict[key] = value
                }
                currentKey = key
            }
        }
        return dict
    }

    static func extractBody(from rawMessage: String) -> (plain: String, html: String?) {
        let normalized = rawMessage.replacingOccurrences(of: "\r\n", with: "\n")
        let parts = splitHeaderAndBody(normalized)
        let headers = parseHeaders(parts.headers)
        var plainParts: [String] = []
        var htmlParts: [String] = []
        collectParts(headers: headers, body: parts.body, plainParts: &plainParts, htmlParts: &htmlParts)
        let html = htmlParts.isEmpty ? nil : htmlParts.joined(separator: "\n")
        let plain: String
        if !plainParts.isEmpty {
            plain = plainParts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let html = html {
            plain = stripHTML(html)
        } else {
            plain = parts.body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (plain, html)
    }

    private static func splitHeaderAndBody(_ text: String) -> (headers: String, body: String) {
        if let range = text.range(of: "\n\n") {
            return (String(text[..<range.lowerBound]), String(text[range.upperBound...]))
        }
        return (text, "")
    }

    private static func collectParts(
        headers: [String: String],
        body: String,
        plainParts: inout [String],
        htmlParts: inout [String]
    ) {
        let contentType = headers["content-type"] ?? "text/plain; charset=utf-8"
        let lowerCT = contentType.lowercased()
        let transferEncoding = (headers["content-transfer-encoding"] ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        let disposition = (headers["content-disposition"] ?? "").lowercased()

        if disposition.hasPrefix("attachment") {
            return
        }

        if lowerCT.contains("multipart/"), let boundary = extractParameter("boundary", from: contentType) {
            let delimiter = "--" + boundary
            let chunks = body.components(separatedBy: delimiter)
            for chunk in chunks.dropFirst() {
                let trimmed = chunk.trimmingCharacters(in: .newlines)
                if trimmed == "--" || trimmed.hasPrefix("--") || trimmed.isEmpty { continue }
                let sub = splitHeaderAndBody(trimmed)
                let subHeaders = parseHeaders(sub.headers)
                collectParts(headers: subHeaders, body: sub.body, plainParts: &plainParts, htmlParts: &htmlParts)
            }
            return
        }

        let charset = extractParameter("charset", from: contentType) ?? "utf-8"
        let decodedData: Data
        switch transferEncoding {
        case "base64":
            let cleaned = body.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: " ", with: "")
            decodedData = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) ?? Data(body.utf8)
        case "quoted-printable":
            decodedData = decodeQuotedPrintable(body, isHeader: false)
        default:
            decodedData = Data(body.utf8)
        }

        guard let text = decodeString(data: decodedData, charset: charset) else { return }
        if lowerCT.contains("text/html") {
            htmlParts.append(text)
        } else if lowerCT.contains("text/plain") || !lowerCT.contains("/") || lowerCT.trimmingCharacters(in: .whitespaces).isEmpty {
            plainParts.append(text)
        }
    }

    private static func extractParameter(_ name: String, from headerValue: String) -> String? {
        let pattern = "\(name)\\s*=\\s*(?:\"([^\"]+)\"|([^;\\s]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = headerValue as NSString
        guard let match = regex.firstMatch(in: headerValue, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let r1 = match.range(at: 1)
        if r1.location != NSNotFound { return ns.substring(with: r1) }
        let r2 = match.range(at: 2)
        if r2.location != NSNotFound { return ns.substring(with: r2) }
        return nil
    }

    static func stripHTML(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: #"(?is)<(script|style).*?>.*?</\1>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)</(p|div|tr|li|h[1-6])>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let entities: [String: String] = [
            "&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&amp;": "&", "&quot;": "\"", "&#39;": "'"
        ]
        for (k, v) in entities {
            text = text.replacingOccurrences(of: k, with: v)
        }
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseRFC2822Date(_ string: String) -> Date? {
        var cleaned = string.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip trailing parenthetical timezone like "(CST)" or "(UTC)"
        cleaned = cleaned.replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "dd MMM yyyy HH:mm:ss Z",
            "d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for f in formats {
            formatter.dateFormat = f
            if let d = formatter.date(from: cleaned) { return d }
        }
        return nil
    }

    static func encodeRFC2047(_ text: String) -> String {
        if text.allSatisfy({ $0.isASCII && $0.asciiValue.map({ $0 >= 32 && $0 <= 126 }) == true }) {
            return text
        }
        let b64 = Data(text.utf8).base64EncodedString()
        return "=?UTF-8?B?\(b64)?="
    }
}
