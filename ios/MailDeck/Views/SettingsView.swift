import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var vm: MailViewModel
    @State private var includePasswords = true
    @State private var showImporter = false
    @State private var note: (ok: Bool, text: String)?
    @State private var exportURL: URL?

    private let limits = [20, 35, 50, 100, 200]

    var body: some View {
        NavigationStack {
            Form {
                Section("阅读与隐私") {
                    Toggle("默认使用纯文本阅读邮件", isOn: $vm.defaultPlainText)
                    Text("默认拦截远程图片、1x1 追踪像素、脚本与来源 Referer，并自动清洗链接追踪参数。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("同步数量") {
                    Picker("默认获取最近邮件数量", selection: $vm.fetchLimit) {
                        ForEach(limits, id: \.self) { n in
                            Text("最近 \(n) 封").tag(n)
                        }
                    }
                }

                Section("换机备份与批量导入多邮箱") {
                    Toggle("导出时包含授权码 / 密码", isOn: $includePasswords)
                    Button("生成并导出配置文件 (.json)") {
                        prepareExport()
                    }
                    .disabled(vm.accounts.isEmpty)

                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("分享 / 存储配置文件", systemImage: "square.and.arrow.up")
                        }
                    }

                    Button {
                        showImporter = true
                    } label: {
                        Label("导入 / 批量导入多邮箱", systemImage: "square.and.arrow.down")
                    }

                    Text("与桌面版 MailDeck 配置完全兼容，支持 JSON、账号数组 JSON 及「邮箱,授权码」「邮箱:授权码」「邮箱----授权码」CSV/TXT。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let note {
                        Text(note.text)
                            .font(.caption)
                            .foregroundStyle(note.ok ? .blue : .red)
                    }
                }

                Section("凭据存储") {
                    Text("授权码与密码仅保存在当前 iPhone 的系统钥匙串（Keychain）中，不会上传到任何第三方服务器。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json, .commaSeparatedText, .plainText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        let summary = try vm.importData(data)
                        note = (true, summary.message)
                    } catch {
                        note = (false, "导入失败：\(error.localizedDescription)")
                    }
                case .failure(let err):
                    note = (false, "选择文件失败：\(err.localizedDescription)")
                }
            }
        }
    }

    private func prepareExport() {
        do {
            let data = try vm.exportData(includePasswords: includePasswords)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("MailDeck-config.json")
            try data.write(to: url, options: [.atomic])
            exportURL = url
            note = (true, "已生成 \(vm.accounts.count) 个账号的配置文件，请点击上方「分享 / 存储」。")
        } catch {
            note = (false, "导出失败：\(error.localizedDescription)")
        }
    }
}
