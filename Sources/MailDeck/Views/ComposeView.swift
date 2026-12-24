import SwiftUI

struct ComposeView: View {
    @ObservedObject var vm: MailViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("写邮件")
                    .font(.headline)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    Task {
                        if await vm.sendCompose() {
                            dismiss()
                        }
                    }
                } label: {
                    if vm.isSending {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.horizontal, 8)
                    } else {
                        Label("发送", systemImage: "paperplane.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(vm.isSending || vm.composeDraft.to.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            Form {
                Picker("发件人", selection: Binding(
                    get: { vm.composeDraft.fromAccountID ?? vm.accounts.first?.id },
                    set: { vm.composeDraft.fromAccountID = $0 }
                )) {
                    ForEach(vm.accounts) { account in
                        Text("\(account.effectiveDisplayName) <\(account.email)>")
                            .tag(Optional(account.id))
                    }
                }
                TextField("收件人", text: $vm.composeDraft.to, prompt: Text("多个邮箱用逗号分隔"))
                TextField("抄送", text: $vm.composeDraft.cc, prompt: Text("可选"))
                TextField("主题", text: $vm.composeDraft.subject, prompt: Text("邮件主题"))
            }
            .formStyle(.grouped)
            .frame(maxHeight: 195)

            Divider()

            TextEditor(text: $vm.composeDraft.body)
                .font(.system(size: 14))
                .padding(8)
                .frame(minHeight: 220)

            if let err = vm.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.08))
            }
        }
        .frame(width: 640, height: 540)
    }
}
