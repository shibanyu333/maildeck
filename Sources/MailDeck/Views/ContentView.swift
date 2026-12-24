import SwiftUI

struct ContentView: View {
    @ObservedObject var vm: MailViewModel
    @State private var showPlainText: Bool = true
    @State private var allowedRemoteImageIDs: Set<String> = []

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 205, ideal: 230, max: 280)
        } content: {
            messageList
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 460)
        } detail: {
            messageDetail
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    vm.editingAccount = nil
                    vm.showAccountEditor = true
                } label: {
                    Label("添加账号", systemImage: "person.crop.circle.badge.plus")
                }
                .help("添加邮箱账号")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await vm.refreshCurrentFolder() }
                } label: {
                    if vm.isLoadingList {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(vm.isLoadingList || vm.selectedAccount == nil)
                .help("同步当前文件夹 (⌘R)")

                Button {
                    vm.showSettingsSheet = true
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
                .help("偏好设置（默认阅读模式、拉取数量）")

                Button {
                    vm.openNewCompose()
                } label: {
                    Label("写邮件", systemImage: "square.and.pencil")
                }
                .disabled(vm.accounts.isEmpty)
                .help("写新邮件 (⌘N)")
            }
        }
        .sheet(isPresented: $vm.showComposeSheet) {
            ComposeView(vm: vm)
        }
        .sheet(isPresented: $vm.showAccountEditor) {
            AccountEditorView(vm: vm, existingAccount: vm.editingAccount)
        }
        .sheet(isPresented: $vm.showSettingsSheet) {
            SettingsView(vm: vm)
        }
        .onAppear {
            showPlainText = vm.defaultPlainText
        }
        .onChange(of: vm.defaultPlainText) { _, newVal in
            showPlainText = newVal
        }
        .safeAreaInset(edge: .bottom) {
            statusBar
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List {
            Section("邮箱账号") {
                if !vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 8) {
                    if !vm.activeServerQuery.isEmpty {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.blue)
                        Text("服务器搜索「\(vm.activeServerQuery)」· \(vm.serverMatchCount) 封匹配")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("当前已筛选 \(vm.filteredMessages.count) 封")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(vm.isSearchingServer ? "搜索中..." : "搜索全部邮件") {
                        Task { await vm.performServerSearch() }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .disabled(vm.isSearchingServer || vm.selectedAccount == nil)

                    Button("清除") {
                        vm.clearSearch()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.blue.opacity(0.06))
                Divider()
            }

            if vm.accounts.isEmpty {
                    Text("尚未添加邮箱")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(vm.accounts) { account in
                    HStack(spacing: 8) {
                        Image(systemName: "envelope.circle.fill")
                            .foregroundStyle(vm.selectedAccountID == account.id ? .blue : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(account.effectiveDisplayName)
                                .font(.callout.weight(vm.selectedAccountID == account.id ? .semibold : .regular))
                                .lineLimit(1)
                            Text(account.provider.displayName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            vm.editingAccount = account
                            vm.showAccountEditor = true
                        } label: {
                            Image(systemName: "gearshape")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("编辑账号设置")
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        vm.selectAccount(account)
                    }
                    .listRowBackground(
                        vm.selectedAccountID == account.id
                        ? RoundedRectangle(cornerRadius: 6).fill(Color.blue.opacity(0.12))
                        : nil
                    )
                }
            }

            if vm.selectedAccount != nil {
                Section("文件夹") {
                    ForEach(vm.currentFolders) { folder in
                        HStack {
                            Label(folder.displayName, systemImage: folder.systemImage)
                                .foregroundStyle(vm.selectedFolderName == folder.name ? .blue : .primary)
                            Spacer()
                            if folder.name.uppercased() == "INBOX" && vm.unreadCount > 0 {
                                Text("\(vm.unreadCount)")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.blue.opacity(0.16))
                                    .foregroundStyle(.blue)
                                    .clipShape(Capsule())
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            vm.selectFolder(folder.name)
                        }
                        .listRowBackground(
                            vm.selectedFolderName == folder.name
                            ? RoundedRectangle(cornerRadius: 6).fill(Color.blue.opacity(0.12))
                            : nil
                        )
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    // MARK: - Message List

    private var messageList: some View {
        VStack(spacing: 0) {
            if let err = vm.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        vm.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.08))
                Divider()
            }

            if !vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 8) {
                    if !vm.activeServerQuery.isEmpty {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.blue)
                        Text("服务器搜索「\(vm.activeServerQuery)」· \(vm.serverMatchCount) 封匹配")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("当前已筛选 \(vm.filteredMessages.count) 封")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(vm.isSearchingServer ? "搜索中..." : "搜索全部邮件") {
                        Task { await vm.performServerSearch() }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .disabled(vm.isSearchingServer || vm.selectedAccount == nil)

                    Button("清除") {
                        vm.clearSearch()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.blue.opacity(0.06))
                Divider()
            }

            if vm.accounts.isEmpty {
                ContentUnavailableView {
                    Label("还没有接入邮箱", systemImage: "tray")
                } description: {
                    Text("点击左上角「添加账号」，支持 QQ、163、Gmail、Outlook、iCloud、飞书及自定义 SMTP/IMAP。")
                } actions: {
                    Button("添加邮箱账号") {
                        vm.editingAccount = nil
                        vm.showAccountEditor = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                }
            } else if vm.filteredMessages.isEmpty && !vm.isLoadingList {
                ContentUnavailableView {
                    Label("暂无邮件", systemImage: "envelope.open")
                } description: {
                    Text(vm.searchText.isEmpty ? "当前文件夹没有读取到邮件，点击右上角刷新试试。" : "没有匹配「\(vm.searchText)」的邮件。")
                }
            } else {
                List(vm.filteredMessages, selection: $vm.selectedMessageID) { message in
                    MessageRowView(message: message)
                        .tag(message.id)
                }
                .listStyle(.inset)
                .onChange(of: vm.selectedMessageID) { _, newID in
                    showPlainText = vm.defaultPlainText
                    guard let newID, let msg = vm.messages.first(where: { $0.id == newID }) else { return }
                    Task {
                        await vm.loadBodyIfNeeded(for: msg)
                        await vm.markAsRead(msg)
                    }
                }
            }
        }
        .searchable(text: $vm.searchText, prompt: "搜索主题、发件人或正文（回车搜全部）")
        .onSubmit(of: .search) {
            Task { await vm.performServerSearch() }
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var messageDetail: some View {
        if let msg = vm.selectedMessage {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top) {
                        Text(msg.subject)
                            .font(.title3.weight(.semibold))
                            .textSelection(.enabled)
                        Spacer()
                        HStack(spacing: 8) {
                            if msg.htmlBody != nil {
                                Button(showPlainText ? "切换到 HTML" : "纯文本阅读") {
                                    showPlainText.toggle()
                                }
                                .controlSize(.small)
                                .buttonStyle(.bordered)
                            }
                            Button {
                                vm.openReply(to: msg)
                            } label: {
                                Label("回复", systemImage: "arrowshape.turn.up.left")
                            }
                            .controlSize(.small)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("发件人：")
                                .foregroundStyle(.secondary)
                            Text(msg.from.isEmpty ? "未知" : msg.from)
                                .textSelection(.enabled)
                            Spacer()
                            Text(msg.formattedDate)
                                .foregroundStyle(.secondary)
                        }
                        if !msg.to.isEmpty {
                            HStack(spacing: 6) {
                                Text("收件人：")
                                    .foregroundStyle(.secondary)
                                Text(msg.to)
                                    .textSelection(.enabled)
                                    .lineLimit(2)
                            }
                        }
                        if !msg.cc.isEmpty {
                            HStack(spacing: 6) {
                                Text("抄送：")
                                    .foregroundStyle(.secondary)
                                Text(msg.cc)
                                    .textSelection(.enabled)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .font(.caption)
                }
                .padding(16)

                Divider()

                if vm.isLoadingBody && !msg.isBodyLoaded {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载邮件正文...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let html = msg.htmlBody, !showPlainText {
                    let isAllowed = allowedRemoteImageIDs.contains(msg.id)
                    let report = PrivacySanitizer.sanitize(html: html, blockRemoteImages: !isAllowed)
                    if report.hasBlockedTracking || isAllowed {
                        privacyBanner(messageID: msg.id, report: report, isAllowed: isAllowed)
                        Divider()
                    }
                    HTMLBodyView(html: html, blockRemoteImages: !isAllowed)
                } else {
                    ScrollView {
                        Text(msg.plainBody.isEmpty ? "(邮件无文本内容)" : msg.plainBody)
                            .font(.system(size: 14))
                            .lineSpacing(5)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                }
            }
        } else {
            ContentUnavailableView {
                Label("选择一封邮件查看", systemImage: "envelope")
            } description: {
                Text("在左侧列表中点击任意邮件以阅读详情。")
            }
        }
    }

    // MARK: - Privacy Banner

    private func privacyBanner(messageID: String, report: PrivacySanitizeResult, isAllowed: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isAllowed ? "eye.trianglebadge.exclamationmark" : "shield.lefthalf.filled")
                .foregroundStyle(isAllowed ? .orange : .blue)
            Text(privacySummaryText(report: report, isAllowed: isAllowed))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(isAllowed ? "重新拦截图片" : "仅此封显示远程图片") {
                if isAllowed {
                    allowedRemoteImageIDs.remove(messageID)
                } else {
                    allowedRemoteImageIDs.insert(messageID)
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background((isAllowed ? Color.orange : Color.blue).opacity(0.08))
    }

    private func privacySummaryText(report: PrivacySanitizeResult, isAllowed: Bool) -> String {
        if isAllowed {
            return "已为当前邮件临时允许加载远程图片（已禁用脚本、Referer 与链接追踪参数）"
        }
        var parts: [String] = []
        if report.blockedRemoteImageCount > 0 {
            if report.suspectedPixelCount > 0 {
                parts.append("拦截 \(report.blockedRemoteImageCount) 项远程图片（含 \(report.suspectedPixelCount) 个疑似追踪像素）")
            } else {
                parts.append("拦截 \(report.blockedRemoteImageCount) 项远程图片")
            }
        }
        if report.strippedDangerousTagCount > 0 {
            parts.append("移除 \(report.strippedDangerousTagCount) 个高风险标签")
        }
        return "隐私保护：" + parts.joined(separator: "，")
    }

    // MARK: - Status Bar

    private var statusBar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(vm.errorMessage == nil ? Color.blue : Color.red)
                .frame(width: 7, height: 7)
            Text(vm.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if let acc = vm.selectedAccount {
                Text("\(acc.smtpHost):\(acc.smtpPort) · \(acc.imapHost):\(acc.imapPort)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(Divider(), alignment: .top)
    }
}

private struct MessageRowView: View {
    let message: MailMessage

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(message.isRead ? Color.clear : Color.blue)
                .frame(width: 7, height: 7)
                .padding(.top, 6)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(message.senderName)
                        .font(.callout.weight(message.isRead ? .regular : .semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(message.formattedDate)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(message.subject)
                    .font(.subheadline.weight(message.isRead ? .regular : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !message.snippet.isEmpty {
                    Text(message.snippet)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
