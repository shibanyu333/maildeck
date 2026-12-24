import Foundation

actor IMAPClient {
    private var conn: TLSLineConnection?
    private var tagCounter = 0

    private func nextTag() -> String {
        tagCounter += 1
        return String(format: "A%04d", tagCounter)
    }

    private func imapQuote(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    func connectAndLogin(account: MailAccount, password: String) async throws {
        guard account.imapSecurity == .ssl else {
            throw MailClientError.unsupportedSecurity("IMAP 当前仅支持 SSL/TLS（端口 993）。")
        }
        let connection = try TLSLineConnection(host: account.imapHost, port: account.imapPort, useTLS: true)
        self.conn = connection
        try await connection.connect(timeoutSeconds: 15)

        // Read greeting line
        let greeting = try await connection.readLine(timeoutSeconds: 15)
        guard greeting.uppercased().contains("OK") || greeting.hasPrefix("*") else {
            throw MailClientError.protocolError("IMAP 握手异常：\(greeting)")
        }

        let tag = nextTag()
        try await connection.send("\(tag) LOGIN \(imapQuote(account.effectiveUsername)) \(imapQuote(password))\r\n")
        let response = try await readTaggedResponse(tag: tag)
        if !response.statusLine.uppercased().hasPrefix("\(tag) OK") {
            throw MailClientError.authenticationFailed(response.statusLine)
        }
    }

    func logout() async {
        if let conn = conn {
            let tag = nextTag()
            try? await conn.send("\(tag) LOGOUT\r\n")
            conn.close()
        }
        conn = nil
    }

    private struct TaggedResponse {
        var lines: [String]
        var literals: [Data]
        var statusLine: String
    }

    private func readTaggedResponse(tag: String) async throws -> TaggedResponse {
        guard let conn = conn else { throw MailClientError.connectionFailed("未连接") }
        var lines: [String] = []
        var literals: [Data] = []
        while true {
            let line = try await conn.readLine(timeoutSeconds: 25)
            lines.append(line)
            // Check trailing literal size `{1234}`
            if let braceStart = line.lastIndex(of: "{"), line.hasSuffix("}") {
                let numStr = String(line[line.index(after: braceStart)..<line.index(before: line.endIndex)])
                if let size = Int(numStr), size >= 0, size < 25_000_000 {
                    let literalData = try await conn.readBytes(count: size, timeoutSeconds: 30)
                    literals.append(literalData)
                }
            }
            if line.hasPrefix("\(tag) ") {
                return TaggedResponse(lines: lines, literals: literals, statusLine: line)
            }
        }
    }

    func listFolders() async throws -> [MailFolder] {
        guard let conn = conn else { throw MailClientError.connectionFailed("未连接") }
        let tag = nextTag()
        try await conn.send("\(tag) LIST \"\" \"*\"\r\n")
        let resp = try await readTaggedResponse(tag: tag)
        var folders: [MailFolder] = []
        var seen = Set<String>()

        for line in resp.lines where line.hasPrefix("* LIST ") {
            // Skip \Noselect folders
            if line.lowercased().contains("\\noselect") { continue }
            guard let name = parseListFolderName(line), !name.isEmpty, !seen.contains(name) else { continue }
            seen.insert(name)
            folders.append(MailFolder(name: name, displayName: displayName(for: name), systemImage: iconName(for: name)))
        }

        if folders.isEmpty {
            return MailFolder.defaultFolders()
        }
        // Sort so INBOX is always first
        folders.sort { a, b in
            if a.name.uppercased() == "INBOX" { return true }
            if b.name.uppercased() == "INBOX" { return false }
            return a.displayName < b.displayName
        }
        return folders
    }

    private func parseListFolderName(_ line: String) -> String? {
        // Format: * LIST (\Flags) "/" "FolderName"  or  * LIST (\Flags) "/" FolderName
        if line.hasSuffix("\"") {
            if let lastQuote = line.lastIndex(of: "\"") {
                let prefix = line[..<lastQuote]
                if let prevQuote = prefix.lastIndex(of: "\"") {
                    return String(prefix[prefix.index(after: prevQuote)..<lastQuote])
                }
            }
        }
        return line.split(separator: " ").last.map(String.init)
    }

    private func displayName(for name: String) -> String {
        let lower = name.lowercased()
        if lower == "inbox" { return "收件箱" }
        if lower.contains("sent") { return "已发送" }
        if lower.contains("draft") { return "草稿箱" }
        if lower.contains("deleted") || lower.contains("trash") || lower.contains("bin") { return "已删除" }
        if lower.contains("junk") || lower.contains("spam") { return "垃圾邮件" }
        if lower.contains("archive") { return "归档" }
        if lower.contains("starred") || lower.contains("flagged") { return "星标" }
        return decodeModifiedUTF7(name)
    }

    private func iconName(for name: String) -> String {
        let lower = name.lowercased()
        if lower == "inbox" { return "tray" }
        if lower.contains("sent") { return "paperplane" }
        if lower.contains("draft") { return "doc.text" }
        if lower.contains("deleted") || lower.contains("trash") || lower.contains("bin") { return "trash" }
        if lower.contains("junk") || lower.contains("spam") { return "exclamationmark.octagon" }
        if lower.contains("archive") { return "archivebox" }
        if lower.contains("starred") || lower.contains("flagged") { return "star" }
        return "folder"
    }

    /// Minimal IMAP modified UTF-7 decoder for Chinese folder names (e.g. `&g0l6P3ux-`).
    private func decodeModifiedUTF7(_ input: String) -> String {
        var result = ""
        var i = input.startIndex
        while i < input.endIndex {
            let ch = input[i]
            if ch == "&" {
                let next = input.index(after: i)
                if next < input.endIndex && input[next] == "-" {
                    result.append("&")
                    i = input.index(after: next)
                    continue
                }
                if let dash = input[next...].firstIndex(of: "-") {
                    let b64Part = String(input[next..<dash]).replacingOccurrences(of: ",", with: "/")
                    let padLen = (4 - (b64Part.count % 4)) % 4
                    let padded = b64Part + String(repeating: "=", count: padLen)
                    if let data = Data(base64Encoded: padded),
                       let decoded = String(data: data, encoding: .utf16BigEndian) {
                        result.append(decoded)
                        i = input.index(after: dash)
                        continue
                    }
                }
            }
            result.append(ch)
            i = input.index(after: i)
        }
        return result
    }

    func fetchRecentMessages(account: MailAccount, folder: String, limit: Int = 35) async throws -> (messages: [MailMessage], totalExists: Int) {
        guard let conn = conn else { throw MailClientError.connectionFailed("未连接") }
        let selectTag = nextTag()
        try await conn.send("\(selectTag) SELECT \(imapQuote(folder))\r\n")
        let selectResp = try await readTaggedResponse(tag: selectTag)
        if !selectResp.statusLine.uppercased().hasPrefix("\(selectTag) OK") {
            throw MailClientError.protocolError("无法打开文件夹 \(folder)：\(selectResp.statusLine)")
        }

        var exists = 0
        for line in selectResp.lines {
            if line.uppercased().hasSuffix(" EXISTS") {
                let parts = line.split(separator: " ")
                if parts.count >= 2, let n = Int(parts[1]) {
                    exists = n
                }
            }
        }
        guard exists > 0 else { return ([], 0) }

        let startSeq = max(1, exists - limit + 1)
        let seqs = Array(startSeq...exists)
        let messages = try await fetchMessageHeaders(account: account, folder: folder, sequenceNumbers: seqs)
        return (messages, exists)
    }

    func searchMessages(account: MailAccount, folder: String, query: String, limit: Int = 50) async throws -> (messages: [MailMessage], totalMatches: Int) {
        guard let conn = conn else { throw MailClientError.connectionFailed("未连接") }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let res = try await fetchRecentMessages(account: account, folder: folder, limit: limit)
            return (res.messages, res.totalExists)
        }

        let selectTag = nextTag()
        try await conn.send("\(selectTag) SELECT \(imapQuote(folder))\r\n")
        let selectResp = try await readTaggedResponse(tag: selectTag)
        if !selectResp.statusLine.uppercased().hasPrefix("\(selectTag) OK") {
            throw MailClientError.protocolError("无法打开文件夹 \(folder)：\(selectResp.statusLine)")
        }

        let isASCII = trimmed.allSatisfy { $0.isASCII }
        var allMatches: [Int] = []
        if isASCII {
            let searchTag = nextTag()
            let q = imapQuote(trimmed)
            try await conn.send("\(searchTag) SEARCH OR (OR SUBJECT \(q) FROM \(q)) TEXT \(q)\r\n")
            let searchResp = try await readTaggedResponse(tag: searchTag)
            guard searchResp.statusLine.uppercased().hasPrefix("\(searchTag) OK") else {
                throw MailClientError.protocolError("服务器搜索失败：\(searchResp.statusLine)")
            }
            allMatches = parseSearchMatchNumbers(from: searchResp.lines)
        } else {
            // Query SUBJECT and FROM separately with single UTF-8 literals so servers
            // like QQ Mail / Dovecot handle RFC 3501 continuation responses cleanly.
            let subjectMatches = try await searchUTF8Field(field: "SUBJECT", query: trimmed)
            allMatches.append(contentsOf: subjectMatches)
            let fromMatches = (try? await searchUTF8Field(field: "FROM", query: trimmed)) ?? []
            allMatches.append(contentsOf: fromMatches)
        }

        let sorted = Array(Set(allMatches)).sorted()
        guard !sorted.isEmpty else { return ([], 0) }
        let recentSlice = Array(sorted.suffix(limit))
        let messages = try await fetchMessageHeaders(account: account, folder: folder, sequenceNumbers: recentSlice)
        return (messages, sorted.count)
    }

    private func searchUTF8Field(field: String, query: String) async throws -> [Int] {
        guard let conn = conn else { throw MailClientError.connectionFailed("未连接") }
        let utf8Data = Data(query.utf8)
        let tag = nextTag()
        try await conn.send("\(tag) SEARCH CHARSET UTF-8 \(field) {\(utf8Data.count)}\r\n")
        let cont = try await conn.readLine(timeoutSeconds: 15)
        if cont.hasPrefix("+") {
            try await conn.send(utf8Data)
            try await conn.send("\r\n")
            let resp = try await readTaggedResponse(tag: tag)
            guard resp.statusLine.uppercased().hasPrefix("\(tag) OK") else {
                throw MailClientError.protocolError("服务器搜索失败：\(resp.statusLine)")
            }
            return parseSearchMatchNumbers(from: resp.lines)
        }
        if cont.hasPrefix("\(tag) ") {
            if cont.uppercased().hasPrefix("\(tag) OK") {
                return []
            }
            throw MailClientError.protocolError("服务器搜索失败：\(cont)")
        }
        // Unexpected untagged line before continuation
        var lines = [cont]
        let rest = try await readTaggedResponse(tag: tag)
        lines.append(contentsOf: rest.lines)
        guard rest.statusLine.uppercased().hasPrefix("\(tag) OK") else {
            throw MailClientError.protocolError("服务器搜索失败：\(rest.statusLine)")
        }
        return parseSearchMatchNumbers(from: lines)
    }

    private func parseSearchMatchNumbers(from lines: [String]) -> [Int] {
        var nums: [Int] = []
        for line in lines where line.uppercased().hasPrefix("* SEARCH") {
            for p in line.split(separator: " ").dropFirst(2) {
                if let n = Int(p) { nums.append(n) }
            }
        }
        return nums
    }

    private func fetchMessageHeaders(account: MailAccount, folder: String, sequenceNumbers: [Int]) async throws -> [MailMessage] {
        guard let conn = conn else { throw MailClientError.connectionFailed("未连接") }
        guard !sequenceNumbers.isEmpty else { return [] }

        let seqSet: String
        if let first = sequenceNumbers.first, let last = sequenceNumbers.last,
           last - first + 1 == sequenceNumbers.count {
            seqSet = "\(first):\(last)"
        } else {
            seqSet = sequenceNumbers.map(String.init).joined(separator: ",")
        }

        let fetchTag = nextTag()
        try await conn.send("\(fetchTag) FETCH \(seqSet) (UID FLAGS BODY.PEEK[HEADER.FIELDS (SUBJECT FROM TO CC DATE)])\r\n")
        let fetchResp = try await readTaggedResponse(tag: fetchTag)

        var messages: [MailMessage] = []
        var literalIndex = 0
        var i = 0
        while i < fetchResp.lines.count {
            let line = fetchResp.lines[i]
            if line.hasPrefix("* "), line.uppercased().contains(" FETCH ") {
                let seq = Int(line.split(separator: " ")[1]) ?? 0
                let uid = extractRegex(#"UID\s+(\d+)"#, in: line) ?? String(seq)
                let flagsStr = extractRegex(#"FLAGS\s*\(([^)]*)\)"#, in: line) ?? ""
                let isRead = flagsStr.lowercased().contains("\\seen")

                var headerRaw = ""
                if line.hasSuffix("}"), literalIndex < fetchResp.literals.count {
                    let data = fetchResp.literals[literalIndex]
                    literalIndex += 1
                    headerRaw = String(data: data, encoding: .utf8)
                        ?? String(data: data, encoding: .isoLatin1)
                        ?? ""
                }
                let headers = MIMEDecoder.parseHeaders(headerRaw)
                let subject = MIMEDecoder.decodeHeader(headers["subject"] ?? "").nilIfEmpty ?? "(无主题)"
                let from = MIMEDecoder.decodeHeader(headers["from"] ?? "")
                let to = MIMEDecoder.decodeHeader(headers["to"] ?? "")
                let cc = MIMEDecoder.decodeHeader(headers["cc"] ?? "")
                let dateStr = headers["date"] ?? ""
                let parsedDate = MIMEDecoder.parseRFC2822Date(dateStr)

                messages.append(
                    MailMessage(
                        accountID: account.id,
                        folder: folder,
                        uid: uid,
                        sequenceNumber: seq,
                        subject: subject,
                        from: from,
                        to: to,
                        cc: cc,
                        dateString: dateStr,
                        date: parsedDate,
                        snippet: "",
                        plainBody: "",
                        htmlBody: nil,
                        isRead: isRead,
                        isBodyLoaded: false
                    )
                )
            }
            i += 1
        }

        // Newest first
        messages.sort { a, b in
            if let da = a.date, let db = b.date { return da > db }
            return (Int(a.uid) ?? a.sequenceNumber) > (Int(b.uid) ?? b.sequenceNumber)
        }
        return messages
    }

    func fetchMessageBody(folder: String, uid: String) async throws -> (plain: String, html: String?) {
        guard let conn = conn else { throw MailClientError.connectionFailed("未连接") }
        let selectTag = nextTag()
        try await conn.send("\(selectTag) SELECT \(imapQuote(folder))\r\n")
        _ = try await readTaggedResponse(tag: selectTag)

        let fetchTag = nextTag()
        try await conn.send("\(fetchTag) UID FETCH \(uid) (BODY.PEEK[])\r\n")
        let resp = try await readTaggedResponse(tag: fetchTag)
        guard let rawData = resp.literals.first else {
            throw MailClientError.protocolError("未读取到邮件正文。")
        }
        let rawStr = String(data: rawData, encoding: .utf8)
            ?? String(data: rawData, encoding: .isoLatin1)
            ?? ""
        return MIMEDecoder.extractBody(from: rawStr)
    }

    func markRead(folder: String, uid: String) async throws {
        guard let conn = conn else { throw MailClientError.connectionFailed("未连接") }
        let tag = nextTag()
        try await conn.send("\(tag) UID STORE \(uid) +FLAGS (\\Seen)\r\n")
        _ = try await readTaggedResponse(tag: tag)
    }

    private func extractRegex(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        let r = match.range(at: 1)
        return r.location != NSNotFound ? ns.substring(with: r) : nil
    }
}

private extension String {
    var nilIfEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
