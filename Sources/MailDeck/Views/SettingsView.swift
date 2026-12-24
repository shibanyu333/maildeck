import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var vm: MailViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var includePasswordsOnExport: Bool = true
    @State private var includeSettingsOnExport: Bool = true
    @State private var transferMessage: (ok: Bool, text: String)?

    private let limitOptions = [20, 35, 50, 100, 200, 300]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("偏好设置")
                    .font(.headline)
                Spacer()
                Button("完成") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            Form {
                Section("阅读与隐私") {
                    Toggle("默认使用纯文本阅读邮件", isOn: $vm.defaultPlainText)
                    Text("开启后，所有邮件默认以纯文本打开，从根源避免 HTML 渲染与远程图片加载；阅读单封邮件时仍可手动切换为 HTML。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("同步数量") {
                    Picker("默认获取最近邮件数量", selection: $vm.fetchLimit) {
                        ForEach(limitOptions, id: \.self) { count in
                            Text("最近 \(count) 封").tag(count)
                        }
                    }
                    .onChange(of: vm.fetchLimit) { _, _ in
                        Task {
                            if vm.activeServerQuery.isEmpty {
                                await vm.refreshCurrentFolder()
                            }
                        }
                    }
                    Text("修改后将自动按新数量刷新当前文件夹；数量越大，同步耗时略长。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("配置导入 / 导出（换机迁移与批量导入）") {
                    Toggle("导出时包含邮箱授权码/密码", isOn: $includePasswordsOnExport)
                    Toggle("导出时包含偏好设置", isOn: $includeSettingsOnExport)

                    HStack(spacing: 10) {
                        Button {
                            exportConfig()
                        } label: {
                            Label("导出配置文件...", systemImage: "square.and.arrow.up")
                        }
                        .disabled(vm.accounts.isEmpty)

                        Button {
                            importConfig()
                        } label: {
                            Label("导入 / 批量导入邮箱...", systemImage: "square.and.arrow.down")
                        }
                    }

                    Text("支持 MailDeck 导出的 JSON、账号数组 JSON，以及每行一个的「邮箱,授权码」/「邮箱:授权码」/「邮箱----授权码」CSV 或 TXT 文件。同邮箱会自动合并更新。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if includePasswordsOnExport {
                        Text("注意：含授权码的导出文件为明文凭据，权限设为仅当前用户可读写（600）；换机导入后建议删除。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if let msg = transferMessage {
                        HStack(spacing: 6) {
                            Image(systemName: msg.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(msg.ok ? .blue : .red)
                            Text(msg.text)
                                .font(.caption)
                                .foregroundStyle(msg.ok ? .blue : .red)
                                .textSelection(.enabled)
                        }
                    }
                }

                Section("搜索说明") {
                    Text("在列表搜索框输入关键词会先即时筛选当前已拉取的邮件；按回车或点击「搜索全部邮件」会通过 IMAP 在服务器当前文件夹的全部邮件中检索。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 520, height: 560)
    }

    private func exportConfig() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "MailDeck-config-\(df.string(from: Date())).json"
        panel.title = "导出 MailDeck 配置文件"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try vm.exportConfigData(
                includePasswords: includePasswordsOnExport,
                includeSettings: includeSettingsOnExport
            )
            try ConfigTransferService.writeSecureFile(data, to: url)
            transferMessage = (true, "已导出 \(vm.accounts.count) 个邮箱账号到 \(url.lastPathComponent)")
        } catch {
            transferMessage = (false, "导出失败：\(error.localizedDescription)")
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .commaSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "导入配置文件或批量导入多个邮箱"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let summary = try vm.importConfig(from: url)
            transferMessage = (true, summary.description)
        } catch {
            transferMessage = (false, "导入失败：\(error.localizedDescription)")
        }
    }
}
