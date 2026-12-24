import Foundation

actor SMTPClient {
    func testLogin(account: MailAccount, password: String) async throws {
        guard account.smtpSecurity == .ssl else {
            throw MailClientError.unsupportedSecurity("iOS 版当前优先支持 SMTP SSL/TLS（端口 465）。")
        }
        let conn = try TLSLineConnection(host: account.smtpHost, port: account.smtpPort, useTLS: true)
        defer { conn.close() }
        try await conn.connect()
        let greet = try await readResp(conn)
        guard greet.code == 220 else { throw MailClientError.protocolError("SMTP 握手失败：\(greet.text)") }
        try await conn.send("EHLO maildeck.ios\r\n")
        _ = try await readResp(conn)
        try await auth(conn, user: account.effectiveUsername, pass: password)
        try? await conn.send("QUIT\r\n")
    }

    func sendMail(account: MailAccount, password: String, to: [String], cc: [String], subject: String, body: String) async throws {
        guard account.smtpSecurity == .ssl else {
            throw MailClientError.unsupportedSecurity("iOS 版当前优先支持 SMTP SSL/TLS（端口 465）。")
        }
        let cleanTo = to.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let cleanCc = cc.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let all = cleanTo + cleanCc
        guard !all.isEmpty else { throw MailClientError.protocolError("请至少填写一个收件人邮箱。") }

        let conn = try TLSLineConnection(host: account.smtpHost, port: account.smtpPort, useTLS: true)
        defer { conn.close() }
        try await conn.connect()
        let greet = try await readResp(conn)
        guard greet.code == 220 else { throw MailClientError.protocolError("SMTP 握手失败：\(greet.text)") }
        try await conn.send("EHLO maildeck.ios\r\n")
        guard (try await readResp(conn)).code == 250 else { throw MailClientError.protocolError("EHLO 失败") }
        try await auth(conn, user: account.effectiveUsername, pass: password)
        try await conn.send("MAIL FROM:<\(account.email)>\r\n")
        guard (try await readResp(conn)).code == 250 else { throw MailClientError.protocolError("发件人被拒绝") }
        for r in all {
            try await conn.send("RCPT TO:<\(r)>\r\n")
            let resp = try await readResp(conn)
            guard resp.code == 250 || resp.code == 251 else { throw MailClientError.protocolError("收件人 \(r) 被拒绝：\(resp.text)") }
        }
        try await conn.send("DATA\r\n")
        guard (try await readResp(conn)).code == 354 else { throw MailClientError.protocolError("DATA 阶段失败") }
        let msg = buildMessage(account: account, to: cleanTo, cc: cleanCc, subject: subject, body: body)
        let stuffed = msg.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.hasPrefix(".") ? "." + $0 : $0 }
            .joined(separator: "\r\n")
        try await conn.send(stuffed + "\r\n.\r\n")
        guard (try await readResp(conn)).code == 250 else { throw MailClientError.protocolError("发送失败") }
        try? await conn.send("QUIT\r\n")
    }

    private func auth(_ conn: TLSLineConnection, user: String, pass: String) async throws {
        try await conn.send("AUTH LOGIN\r\n")
        guard (try await readResp(conn)).code == 334 else { throw MailClientError.authenticationFailed("服务器拒绝 AUTH LOGIN") }
        try await conn.send(Data(user.utf8).base64EncodedString() + "\r\n")
        guard (try await readResp(conn)).code == 334 else { throw MailClientError.authenticationFailed("用户名被拒绝") }
        try await conn.send(Data(pass.utf8).base64EncodedString() + "\r\n")
        let pResp = try await readResp(conn)
        guard pResp.code == 235 else { throw MailClientError.authenticationFailed(pResp.text) }
    }

    private func readResp(_ conn: TLSLineConnection) async throws -> (code: Int, text: String) {
        var lines: [String] = []
        var code = 0
        while true {
            let line = try await conn.readLine()
            lines.append(line)
            if line.count >= 3, let c = Int(line.prefix(3)) { code = c }
            if line.count >= 4 {
                if line[line.index(line.startIndex, offsetBy: 3)] == " " { break }
            } else { break }
        }
        return (code, lines.joined(separator: "\n"))
    }

    private func buildMessage(account: MailAccount, to: [String], cc: [String], subject: String, body: String) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        var h = [
            "From: \(MIMEDecoder.encodeRFC2047(account.effectiveDisplayName)) <\(account.email)>",
            "To: \(to.joined(separator: ", "))"
        ]
        if !cc.isEmpty { h.append("Cc: \(cc.joined(separator: ", "))") }
        h += [
            "Subject: \(MIMEDecoder.encodeRFC2047(subject))",
            "Date: \(df.string(from: Date()))",
            "Message-ID: <\(UUID().uuidString)@maildeck.ios>",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64"
        ]
        let b64 = Data(body.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn])
        return h.joined(separator: "\r\n") + "\r\n\r\n" + b64
    }
}
