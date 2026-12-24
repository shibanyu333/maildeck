import SwiftUI

struct AccountEditorView: View {
    @ObservedObject var vm: MailViewModel
    @Environment(\.dismiss) private var dismiss

    let existingAccount: MailAccount?

    @State private var preset: MailProviderPreset = .qq
    @State private var email: String = ""
    @State private var displayName: String = ""
    @State private var password: String = ""
    @State private var showPassword: Bool = false
    @State private var imapHost: String = MailProviderPreset.qq.imapHost
    @State private var imapPort: String = String(MailProviderPreset.qq.imapPort)
    @State private var imapSecurity: SecurityMode = MailProviderPreset.qq.imapSecurity
    @State private var smtpHost: String = MailProviderPreset.qq.smtpHost
    @State private var smtpPort: String = String(MailProviderPreset.qq.smtpPort)
    @State private var smtpSecurity: SecurityMode = MailProviderPreset.qq.smtpSecurity

    @State private var isTesting: Bool = false
    @State private var testResult: (ok: Bool, message: String)?

    init(vm: MailViewModel, existingAccount: MailAccount?) {
        self.vm = vm
        self.existingAccount = existingAccount
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(existingAccount == nil ? "添加邮箱账号" : "编辑邮箱账号")
                    .font(.headline)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard let acc = buildAccount() else { return }
                    vm.saveAccount(acc, password: password)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("常见邮箱预设")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 8)], spacing: 8) {
                        ForEach(MailProviderPreset.allCases) { item in
                            Button {
                                applyPreset(item)
                            } label: {
                                Text(item.displayName)
                                    .font(.caption.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(preset == item ? Color.blue : Color.secondary.opacity(0.12))
                                    .foregroundStyle(preset == item ? Color.white : Color.primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    GroupBox("账号信息") {
                        VStack(spacing: 10) {
                            labeledRow("邮箱地址") {
                                TextField("example@qq.com", text: $email)
                                    .textFieldStyle(.roundedBorder)
                            }
                            labeledRow("发件人名称") {
                                TextField("可选", text: $displayName)
                                    .textFieldStyle(.roundedBorder)
                            }
                            labeledRow("授权码 / 密码") {
                                HStack {
                                    if showPassword {
                                        TextField("输入授权码或密码", text: $password)
                                            .textFieldStyle(.roundedBorder)
                                    } else {
                                        SecureField("输入授权码或密码", text: $password)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                    Button {
                                        showPassword.toggle()
                                    } label: {
                                        Image(systemName: showPassword ? "eye.slash" : "eye")
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                            Text(preset.authHint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(6)
                    }

                    GroupBox("IMAP（收信）") {
                        VStack(spacing: 10) {
                            labeledRow("服务器") {
                                TextField("imap.qq.com", text: $imapHost)
                                    .textFieldStyle(.roundedBorder)
                            }
                            labeledRow("端口 / 加密") {
                                HStack {
                                    TextField("993", text: $imapPort)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 90)
                                    Picker("", selection: $imapSecurity) {
                                        ForEach(SecurityMode.allCases) { m in
                                            Text(m.displayName).tag(m)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 130)
                                    Spacer()
                                }
                            }
                        }
                        .padding(6)
                    }

                    GroupBox("SMTP（发信）") {
                        VStack(spacing: 10) {
                            labeledRow("服务器") {
                                TextField("smtp.qq.com", text: $smtpHost)
                                    .textFieldStyle(.roundedBorder)
                            }
                            labeledRow("端口 / 加密") {
                                HStack {
                                    TextField("465", text: $smtpPort)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 90)
                                    Picker("", selection: $smtpSecurity) {
                                        ForEach(SecurityMode.allCases) { m in
                                            Text(m.displayName).tag(m)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 130)
                                    Spacer()
                                }
                            }
                        }
                        .padding(6)
                    }

                    if let res = testResult {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: res.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(res.ok ? .blue : .red)
                            Text(res.message)
                                .font(.caption)
                                .foregroundStyle(res.ok ? .blue : .red)
                                .textSelection(.enabled)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background((res.ok ? Color.blue : Color.red).opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    HStack {
                        Button {
                            Task { await testConnection() }
                        } label: {
                            if isTesting {
                                ProgressView()
                                    .controlSize(.small)
                                    .padding(.horizontal, 6)
                            } else {
                                Label("测试 IMAP / SMTP 连接", systemImage: "antenna.radiowaves.left.and.right")
                            }
                        }
                        .disabled(isTesting || email.trimmingCharacters(in: .whitespaces).isEmpty)

                        Spacer()

                        if let acc = existingAccount {
                            Button("删除账号", role: .destructive) {
                                vm.deleteAccount(acc)
                                dismiss()
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 560, height: 610)
        .onAppear {
            if let acc = existingAccount {
                preset = acc.provider
                email = acc.email
                displayName = acc.displayName
                password = vm.storedPassword(for: acc.id)
                imapHost = acc.imapHost
                imapPort = String(acc.imapPort)
                imapSecurity = acc.imapSecurity
                smtpHost = acc.smtpHost
                smtpPort = String(acc.smtpPort)
                smtpSecurity = acc.smtpSecurity
            }
        }
    }

    @ViewBuilder
    private func labeledRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 90, alignment: .trailing)
            content()
        }
    }

    private func applyPreset(_ p: MailProviderPreset) {
        preset = p
        if p != .custom {
            imapHost = p.imapHost
            imapPort = String(p.imapPort)
            imapSecurity = p.imapSecurity
            smtpHost = p.smtpHost
            smtpPort = String(p.smtpPort)
            smtpSecurity = p.smtpSecurity
        }
    }

    private func buildAccount() -> MailAccount? {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty else { return nil }
        return MailAccount(
            id: existingAccount?.id ?? UUID(),
            email: trimmedEmail,
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            provider: preset,
            imapHost: imapHost.trimmingCharacters(in: .whitespacesAndNewlines),
            imapPort: Int(imapPort) ?? 993,
            imapSecurity: imapSecurity,
            smtpHost: smtpHost.trimmingCharacters(in: .whitespacesAndNewlines),
            smtpPort: Int(smtpPort) ?? 465,
            smtpSecurity: smtpSecurity,
            username: nil
        )
    }

    private func testConnection() async {
        guard let acc = buildAccount() else { return }
        let pass = password.isEmpty ? vm.storedPassword(for: acc.id) : password
        guard !pass.isEmpty else {
            testResult = (false, "请先输入授权码或密码。")
            return
        }
        isTesting = true
        testResult = nil

        var imapOK = false
        var smtpOK = false
        var notes: [String] = []

        let imap = IMAPClient()
        do {
            try await imap.connectAndLogin(account: acc, password: pass)
            await imap.logout()
            imapOK = true
            notes.append("IMAP 登录成功")
        } catch {
            await imap.logout()
            notes.append("IMAP 失败：\(error.localizedDescription)")
        }

        let smtp = SMTPClient()
        do {
            try await smtp.testLogin(account: acc, password: pass)
            smtpOK = true
            notes.append("SMTP 认证成功")
        } catch {
            notes.append("SMTP 失败：\(error.localizedDescription)")
        }

        testResult = (imapOK && smtpOK, notes.joined(separator: "\n"))
        isTesting = false
    }
}
