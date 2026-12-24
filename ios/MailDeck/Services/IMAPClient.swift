import Foundation

actor IMAPClient {
    private var conn: TLSLineConnection?
    private var tagCounter = 0

    private func nextTag() -> String {
        tagCounter += 1
        return String(format: "A%04d", tagCounter)
    }

    private func quote(_ v: String) -> String {
        "\"\(v.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
    }

    func connectAndLogin(account: MailAccount, password: String) async throws {
        guard account.imapSecurity == .ssl else {
            throw MailClientError.unsupportedSecurity("IMAP 当前仅支持 SSL/TLS（端口 993）。")
        }
        let c = try TLSLineConnection(host: account.imapHost, port: account.imapPort, useTLS: true)
        self.conn = c
        try await c.connect()
        let greeting = try await c.readLine()
        guard greeting.uppercased().contains("OK") || greeting.hasPrefix("*") else {
            throw MailClientError.protocolError("IMAP 握手异常：\(greeting)")
        }
        let tag = nextTag()
        try await c.send("\(tag) LOGIN \(quote(account.effectiveUsername)) \(quote(password))\r\n")
        let resp = try await readTagged(tag: tag)
        guard resp.statusLine.uppercased().hasPrefix("\(tag) OK") else {
            throw MailClientError.authenticationFailed(resp.statusLine)
        }
    }

    func logout() async {
        if let conn {
            try? await conn.send("\(nextTag()) LOGOUT\r\n")
            conn.close()
        }
        conn = nil
    }

    private struct TaggedResp {
        var lines: [String]
        var literals: [Data]
        var statusLine: String
    }

    private func readTagged(tag: String) async throws -> TaggedResp {
        guard let conn else { throw MailClientError.connectionFailed("未连接") }
        var lines: [String] = []
        var literals: [Data] = []
        while true {
            let line = try await conn.readLine()
            lines.append(line)
            if let brace = line.lastIndex(of: "{"), line.hasSuffix("}"),
               let size = Int(line[line.index(after: brace)..<line.index(before: line.endIndex)]),
               size >= 0 && size < 25_000_000 {
                literals.append(try await conn.readBytes(count: size))
            }
            if line.hasPrefix("\(tag) ") {
                return TaggedResp(lines: lines, literals: literals, statusLine: line)
            }
        }
    }

    func listFolders() async throws -> [MailFolder] {
        guard let conn else { throw MailClientError.connectionFailed("未连接") }
        let tag = nextTag()
        try await conn.send("\(tag) LIST \"\" \"*\"\r\n")
        let resp = try await readTagged(tag: tag)
        var folders: [MailFolder] = []
        var seen = Set<String>()
        for line in resp.lines where line.hasPrefix("* LIST ") && !line.lowercased().contains("\\noselect") {
            guard let name = parseFolderName(line), !name.isEmpty, !seen.contains(name) else { continue }
            seen.insert(name)
            folders.append(MailFolder(name: name, displayName: displayName(name), systemImage: iconName(name)))
        }
        if folders.isEmpty { return MailFolder.defaultFolders() }
        folders.sort { a, b in
            if a.name.uppercased() == "INBOX" { return true }
            if b.name.uppercased() == "INBOX" { return false }
            return a.displayName < b.displayName
        }
        return folders
    }

    private func parseFolderName(_ line: String) -> String? {
        if line.hasSuffix("\""), let last = line.lastIndex(of: "\"") {
            let prefix = line[..<last]
            if let prev = prefix.lastIndex(of: "\"") {
                return String(prefix[prefix.index(after: prev)..<last])
            }
        }
        return line.split(separator: " ").last.map(String.init)
    }

    private func displayName(_ name: String) -> String {
        let l = name.lowercased()
        if l == "inbox" { return "收件箱" }
        if l.contains("sent") { return "已发送" }
        if l.contains("draft") { return "草稿箱" }
        if l.contains("deleted") || l.contains("trash") || l.contains("bin") { return "已删除" }
        if l.contains("junk") || l.contains("spam") { return "垃圾邮件" }
        if l.contains("archive") { return "归档" }
        return decodeUTF7(name)
    }

    private func iconName(_ name: String) -> String {
        let l = name.lowercased()
        if l == "inbox" { return "tray" }
        if l.contains("sent") { return "paperplane" }
        if l.contains("draft") { return "doc.text" }
        if l.contains("deleted") || l.contains("trash") || l.contains("bin") { return "trash" }
        if l.contains("junk") || l.contains("spam") { return "exclamationmark.octagon" }
        if l.contains("archive") { return "archivebox" }
        return "folder"
    }

    private func decodeUTF7(_ input: String) -> String {
        var result = ""
        var i = input.startIndex
        while i < input.endIndex {
            if input[i] == "&" {
                let next = input.index(after: i)
                if next < input.endIndex && input[next] == "-" { result.append("&"); i = input.index(after: next); continue }
                if let dash = input[next...].firstIndex(of: "-") {
                    let b64 = String(input[next..<dash]).replacingOccurrences(of: ",", with: "/")
                    let padded = b64 + String(repeating: "=", count: (4 - (b64.count % 4)) % 4)
                    if let d = Data(base64Encoded: padded), let s = String(data: d, encoding: .utf16BigEndian) {
                        result.append(s); i = input.index(after: dash); continue
                    }
                }
            }
            result.append(input[i]); i = input.index(after: i)
        }
        return result
    }

    private func selectFolder(_ folder: String) async throws -> Int {
        guard let conn else { throw MailClientError.connectionFailed("未连接") }
        let tag = nextTag()
        try await conn.send("\(tag) SELECT \(quote(folder))\r\n")
        let resp = try await readTagged(tag: tag)
        guard resp.statusLine.uppercased().hasPrefix("\(tag) OK") else {
            throw MailClientError.protocolError("无法打开文件夹 \(folder)：\(resp.statusLine)")
        }
        for line in resp.lines where line.uppercased().hasSuffix(" EXISTS") {
            let parts = line.split(separator: " ")
            if parts.count >= 2, let n = Int(parts[1]) { return n }
        }
        return 0
    }

    func fetchRecent(account: MailAccount, folder: String, limit: Int) async throws -> ([MailMessage], Int) {
        let exists = try await selectFolder(folder)
        guard exists > 0 else { return ([], 0) }
        let start = max(1, exists - limit + 1)
        let msgs = try await fetchHeaders(account: account, folder: folder, seqs: Array(start...exists))
        return (msgs, exists)
    }

    func search(account: MailAccount, folder: String, query: String, limit: Int) async throws -> ([MailMessage], Int) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return try await fetchRecent(account: account, folder: folder, limit: limit) }
        _ = try await selectFolder(folder)

        var matches: [Int] = []
        if q.allSatisfy({ $0.isASCII }) {
            guard let conn else { throw MailClientError.connectionFailed("未连接") }
            let tag = nextTag()
            let qq = quote(q)
            try await conn.send("\(tag) SEARCH OR (OR SUBJECT \(qq) FROM \(qq)) TEXT \(qq)\r\n")
            let resp = try await readTagged(tag: tag)
            guard resp.statusLine.uppercased().hasPrefix("\(tag) OK") else {
                throw MailClientError.protocolError("搜索失败：\(resp.statusLine)")
            }
            matches = parseSearchNums(resp.lines)
        } else {
            matches += try await searchUTF8(field: "SUBJECT", query: q)
            matches += (try? await searchUTF8(field: "FROM", query: q)) ?? []
        }

        let sorted = Array(Set(matches)).sorted()
        guard !sorted.isEmpty else { return ([], 0) }
        let msgs = try await fetchHeaders(account: account, folder: folder, seqs: Array(sorted.suffix(limit)))
        return (msgs, sorted.count)
    }

    private func searchUTF8(field: String, query: String) async throws -> [Int] {
        guard let conn else { throw MailClientError.connectionFailed("未连接") }
        let bytes = Data(query.utf8)
        let tag = nextTag()
        try await conn.send("\(tag) SEARCH CHARSET UTF-8 \(field) {\(bytes.count)}\r\n")
        let cont = try await conn.readLine()
        if cont.hasPrefix("+") {
            try await conn.send(bytes)
            try await conn.send("\r\n")
            let resp = try await readTagged(tag: tag)
            guard resp.statusLine.uppercased().hasPrefix("\(tag) OK") else {
                throw MailClientError.protocolError("搜索失败：\(resp.statusLine)")
            }
            return parseSearchNums(resp.lines)
        }
        return []
    }

    private func parseSearchNums(_ lines: [String]) -> [Int] {
        var out: [Int] = []
        for line in lines where line.uppercased().hasPrefix("* SEARCH") {
            for p in line.split(separator: " ").dropFirst(2) {
                if let n = Int(p) { out.append(n) }
            }
        }
        return out
    }

    private func fetchHeaders(account: MailAccount, folder: String, seqs: [Int]) async throws -> [MailMessage] {
        guard let conn else { throw MailClientError.connectionFailed("未连接") }
        guard !seqs.isEmpty else { return [] }
        let seqSet = (seqs.last! - seqs.first! + 1 == seqs.count)
            ? "\(seqs.first!):\(seqs.last!)"
            : seqs.map(String.init).joined(separator: ",")
        let tag = nextTag()
        try await conn.send("\(tag) FETCH \(seqSet) (UID FLAGS BODY.PEEK[HEADER.FIELDS (SUBJECT FROM TO CC DATE)])\r\n")
        let resp = try await readTagged(tag: tag)

        var msgs: [MailMessage] = []
        var litIdx = 0
        for line in resp.lines where line.hasPrefix("* ") && line.uppercased().contains(" FETCH ") {
            let seq = Int(line.split(separator: " ")[1]) ?? 0
            let uid = extract(#"UID\s+(\d+)"#, in: line) ?? String(seq)
            let flags = extract(#"FLAGS\s*\(([^)]*)\)"#, in: line) ?? ""
            let isRead = flags.lowercased().contains("\\seen")
            var hdrRaw = ""
            if line.hasSuffix("}"), litIdx < resp.literals.count {
                let d = resp.literals[litIdx]; litIdx += 1
                hdrRaw = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? ""
            }
            let h = MIMEDecoder.parseHeaders(hdrRaw)
            let subj = MIMEDecoder.decodeHeader(h["subject"] ?? "")
            let dateStr = h["date"] ?? ""
            msgs.append(MailMessage(
                accountID: account.id,
                folder: folder,
                uid: uid,
                sequenceNumber: seq,
                subject: subj.isEmpty ? "(无主题)" : subj,
                from: MIMEDecoder.decodeHeader(h["from"] ?? ""),
                to: MIMEDecoder.decodeHeader(h["to"] ?? ""),
                cc: MIMEDecoder.decodeHeader(h["cc"] ?? ""),
                dateString: dateStr,
                date: MIMEDecoder.parseDate(dateStr),
                plainBody: "",
                htmlBody: nil,
                isRead: isRead
            ))
        }
        msgs.sort { a, b in
            if let da = a.date, let db = b.date { return da > db }
            return (Int(a.uid) ?? a.sequenceNumber) > (Int(b.uid) ?? b.sequenceNumber)
        }
        return msgs
    }

    func fetchBody(folder: String, uid: String) async throws -> (plain: String, html: String?) {
        _ = try await selectFolder(folder)
        guard let conn else { throw MailClientError.connectionFailed("未连接") }
        let tag = nextTag()
        try await conn.send("\(tag) UID FETCH \(uid) (BODY.PEEK[])\r\n")
        let resp = try await readTagged(tag: tag)
        guard let data = resp.literals.first else { throw MailClientError.protocolError("未读取到邮件正文。") }
        let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return MIMEDecoder.extractBody(from: raw)
    }

    func markRead(folder: String, uid: String) async throws {
        _ = try await selectFolder(folder)
        guard let conn else { throw MailClientError.connectionFailed("未连接") }
        let tag = nextTag()
        try await conn.send("\(tag) UID STORE \(uid) +FLAGS (\\Seen)\r\n")
        _ = try await readTagged(tag: tag)
    }

    private func extract(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
}
