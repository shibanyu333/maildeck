import SwiftUI

struct ComposeView: View {
    @ObservedObject var vm: MailViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var fromID: String = ""
    @State private var to: String
    @State private var cc: String = ""
    @State private var subject: String
    @State private var bodyText: String
    @State private var errorText: String?

    init(vm: MailViewModel, prefillTo: String = "", prefillSubject: String = "", prefillBody: String = "") {
        self.vm = vm
        _to = State(initialValue: prefillTo)
        _subject = State(initialValue: prefillSubject)
        _bodyText = State(initialValue: prefillBody)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("发件人", selection: $fromID) {
                    ForEach(vm.accounts) { acc in
                        Text(acc.email).tag(acc.id)
                    }
                }
                TextField("收件人（多个用逗号分隔）", text: $to)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("抄送（可选）", text: $cc)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("主题", text: $subject)
                TextEditor(text: $bodyText)
                    .frame(minHeight: 220)
                if let errorText {
                    Text(errorText).font(.caption).foregroundStyle(.red)
                }
            }
            .navigationTitle("写邮件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await sendMail() }
                    } label: {
                        if vm.isSending { ProgressView() } else { Text("发送").bold() }
                    }
                    .disabled(vm.isSending || to.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                fromID = vm.selectedAccountID ?? vm.accounts.first?.id ?? ""
            }
        }
    }

    private func sendMail() async {
        errorText = nil
        do {
            try await vm.send(from: fromID, to: to, cc: cc, subject: subject, body: bodyText)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
