import SwiftUI

struct MessageDetailView: View {
    @ObservedObject var vm: MailViewModel
    let initialMessage: MailMessage

    @State private var message: MailMessage
    @State private var showPlainText: Bool
    @State private var allowRemoteImages = false
    @State private var showReply = false

    init(vm: MailViewModel, initialMessage: MailMessage) {
        self.vm = vm
        self.initialMessage = initialMessage
        _message = State(initialValue: initialMessage)
        _showPlainText = State(initialValue: vm.defaultPlainText)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(message.subject)
                    .font(.headline)
                    .textSelection(.enabled)
                Text("发件人：\(message.from)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if !message.to.isEmpty {
                    Text("收件人：\(message.to)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(message.dateString.isEmpty ? message.formattedDate : message.dateString)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()

            Divider()

            if !message.isBodyLoaded {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在安全读取邮件...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let html = message.htmlBody, !showPlainText {
                let report = PrivacySanitizer.sanitize(html: html, blockRemoteImages: !allowRemoteImages)
                if report.hasBlockedTracking || allowRemoteImages {
                    HStack(spacing: 8) {
                        Image(systemName: allowRemoteImages ? "eye.trianglebadge.exclamationmark" : "shield.lefthalf.filled")
                            .foregroundStyle(allowRemoteImages ? .orange : .blue)
                        Text(bannerText(report))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(allowRemoteImages ? "重新拦截" : "显示图片") {
                            allowRemoteImages.toggle()
                        }
                        .font(.caption2)
                        .buttonStyle(.bordered)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background((allowRemoteImages ? Color.orange : Color.blue).opacity(0.08))
                    Divider()
                }
                HTMLBodyView(html: html, blockRemoteImages: !allowRemoteImages)
            } else {
                ScrollView {
                    Text(message.plainBody.isEmpty ? "(邮件无文本内容)" : message.plainBody)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    if message.htmlBody != nil {
                        Button(showPlainText ? "HTML" : "纯文本") {
                            showPlainText.toggle()
                        }
                        .font(.subheadline)
                    }
                    Button {
                        showReply = true
                    } label: {
                        Image(systemName: "arrowshape.turn.up.left")
                    }
                }
            }
        }
        .sheet(isPresented: $showReply) {
            ComposeView(
                vm: vm,
                prefillTo: message.senderEmail,
                prefillSubject: message.subject.lowercased().hasPrefix("re:") ? message.subject : "Re: \(message.subject)",
                prefillBody: "\n\n---- 原始邮件 ----\n\(message.from)\n\n" + String(message.plainBody.prefix(600))
            )
        }
        .task {
            message = await vm.loadBody(for: message)
        }
    }

    private func bannerText(_ r: PrivacySanitizeResult) -> String {
        if allowRemoteImages { return "已临时允许当前邮件远程图片（脚本已禁用）" }
        var parts: [String] = []
        if r.blockedRemoteImageCount > 0 {
            parts.append("拦截 \(r.blockedRemoteImageCount) 张远程图" + (r.suspectedPixelCount > 0 ? "（含 \(r.suspectedPixelCount) 个追踪像素）" : ""))
        }
        if r.strippedDangerousTagCount > 0 {
            parts.append("移除 \(r.strippedDangerousTagCount) 个高风险标签")
        }
        return "隐私保护：" + parts.joined(separator: "，")
    }
}
