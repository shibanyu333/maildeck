import Foundation

actor SMTPClient {
    func testLogin(account: MailAccount, password: String) async throws {
        if account.smtpSecurity == .starttls {
            try await testLoginViaCurl(account: account, password: password)
            return
        }
        let conn = try TLSLineConnection(host: account.smtpHost, port: account.smtpPort, useTLS: true)
        defer { conn.close() }
        try await conn.connect(timeoutSeconds: 15)

        let greeting = try await readResponse(conn)
        guard greeting.code == 220 else {
            throw MailClientError.protocolError("SMTP 握手失败：\(greeting.text)")
        }
        try await conn.send("EHLO maildeck.local\r\n")
        _ = try await readResponse(conn)

        try await authenticate(conn, username: account.effectiveUsername, password: password)
        try? await conn.send("QUIT\r\n")
    }

    func sendMail(
        account: MailAccount,
        password: String,
        to: [String],
        cc: [String],
        subject: String,
        body: String
    ) async throws {
        let cleanTo = to.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let cleanCc = cc.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let allRecipients = cleanTo + cleanCc
        guard !allRecipients.isEmpty else {
            throw MailClientError.protocolError("请至少填写一个收件人邮箱。")
        }

        let rfc5322 = buildMessage(account: account, to: cleanTo, cc: cleanCc, subject: subject, body: body)

        if account.smtpSecurity == .starttls {
            try await sendViaCurl(account: account, password: password, recipients: allRecipients, rfc5322: rfc5322)
            return
        }

        let conn = try TLSLineConnection(host: account.smtpHost, port: account.smtpPort, useTLS: true)
        defer { conn.close() }
        try await conn.connect(timeoutSeconds: 15)

        let greeting = try await readResponse(conn)
        guard greeting.code == 220 else {
            throw MailClientError.protocolError("SMTP 握手失败：\(greeting.text)")
        }

        try await conn.send("EHLO maildeck.local\r\n")
        let ehlo = try await readResponse(conn)
        guard ehlo.code == 250 else {
            throw MailClientError.protocolError("EHLO 失败：\(ehlo.text)")
        }

        try await authenticate(conn, username: account.effectiveUsername, password: password)

        try await conn.send("MAIL FROM:<\(account.email)>\r\n")
        let mailFrom = try await readResponse(conn)
        guard mailFrom.code == 250 else {
            throw MailClientError.protocolError("发件人被拒绝：\(mailFrom.text)")
        }

        for rcpt in allRecipients {
            try await conn.send("RCPT TO:<\(rcpt)>\r\n")
            let rcptResp = try await readResponse(conn)
            guard rcptResp.code == 250 || rcptResp.code == 251 else {
                throw MailClientError.protocolError("收件人 \(rcpt) 被拒绝：\(rcptResp.text)")
            }
        }

        try await conn.send("DATA\r\n")
        let dataResp = try await readResponse(conn)
        guard dataResp.code == 354 else {
            throw MailClientError.protocolError("DATA 阶段失败：\(dataResp.text)")
        }

        let stuffed = dotStuff(rfc5322)
        try await conn.send(stuffed + "\r\n.\r\n")
        let endResp = try await readResponse(conn)
        guard endResp.code == 250 else {
            throw MailClientError.protocolError("发送失败：\(endResp.text)")
        }
        try? await conn.send("QUIT\r\n")
    }

    private func authenticate(_ conn: TLSLineConnection, username: String, password: String) async throws {
        try await conn.send("AUTH LOGIN\r\n")
        let start = try await readResponse(conn)
        guard start.code == 334 else {
            throw MailClientError.authenticationFailed(start.text)
        }
        try await conn.send(Data(username.utf8).base64EncodedString() + "\r\n")
        let userResp = try await readResponse(conn)
        guard userResp.code == 334 else {
            throw MailClientError.authenticationFailed(userResp.text)
        }
        try await conn.send(Data(password.utf8).base64EncodedString() + "\r\n")
        let passResp = try await readResponse(conn)
        guard passResp.code == 235 else {
            throw MailClientError.authenticationFailed(passResp.text)
        }
    }

    private func readResponse(_ conn: TLSLineConnection) async throws -> (code: Int, text: String) {
        var lines: [String] = []
        var code = 0
        while true {
            let line = try await conn.readLine(timeoutSeconds: 20)
            lines.append(line)
            if line.count >= 3, let c = Int(line.prefix(3)) {
                code = c
            }
            if line.count >= 4 {
                let sep = line[line.index(line.startIndex, offsetBy: 3)]
                if sep == " " { break }
            } else {
                break
            }
        }
        return (code, lines.joined(separator: "\n"))
    }

    private func buildMessage(account: MailAccount, to: [String], cc: [String], subject: String, body: String) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        let dateStr = df.string(from: Date())
        let msgID = "<\(UUID().uuidString)@maildeck.local>"
        let fromName = MIMEDecoder.encodeRFC2047(account.effectiveDisplayName)
        let encodedSubject = MIMEDecoder.encodeRFC2047(subject)
        let bodyBase64 = Data(body.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn])

        var headers: [String] = [
            "From: \(fromName) <\(account.email)>",
            "To: \(to.joined(separator: ", "))"
        ]
        if !cc.isEmpty {
            headers.append("Cc: \(cc.joined(separator: ", "))")
        }
        headers += [
            "Subject: \(encodedSubject)",
            "Date: \(dateStr)",
            "Message-ID: \(msgID)",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64"
        ]
        return headers.joined(separator: "\r\n") + "\r\n\r\n" + bodyBase64
    }

    private func dotStuff(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.hasPrefix(".") ? "." + $0 : $0 }
            .joined(separator: "\r\n")
    }

    // MARK: - STARTTLS fallback via system curl (for Outlook / iCloud port 587)

    private func sendViaCurl(account: MailAccount, password: String, recipients: [String], rfc5322: String) async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("maildeck-\(UUID().uuidString).eml")
        try rfc5322.data(using: .utf8)?.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        var args = [
            "--silent", "--show-error", "--ssl-reqd",
            "--url", "smtp://\(account.smtpHost):\(account.smtpPort)",
            "--mail-from", account.email,
            "--user", "\(account.effectiveUsername):\(password)",
            "--upload-file", tmp.path,
            "--max-time", "25"
        ]
        for rcpt in recipients {
            args += ["--mail-rcpt", rcpt]
        }
        try runCurl(args: args)
    }

    private func testLoginViaCurl(account: MailAccount, password: String) async throws {
        let args = [
            "--silent", "--show-error", "--ssl-reqd",
            "--url", "smtp://\(account.smtpHost):\(account.smtpPort)",
            "--user", "\(account.effectiveUsername):\(password)",
            "--request", "EHLO maildeck.local",
            "--max-time", "15"
        ]
        try runCurl(args: args)
    }

    private func runCurl(args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = args
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "未知错误"
            throw MailClientError.connectionFailed(errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
