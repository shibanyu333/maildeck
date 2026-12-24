import SwiftUI

struct InboxView: View {
    @ObservedObject var vm: MailViewModel
    @State private var showCompose = false
    @State private var showFolders = false

    var body: some View {
        NavigationStack {
            Group {
                if vm.accounts.isEmpty {
                    ContentUnavailableView {
                        Label("还没有接入邮箱", systemImage: "tray")
                    } description: {
                        Text("请在「账号」页添加邮箱，或在「设置」页导入桌面版导出的配置文件。")
                    }
                } else if vm.filteredMessages.isEmpty && !vm.isLoadingList {
                    ContentUnavailableView {
                        Label("暂无邮件", systemImage: "envelope.open")
                    } description: {
                        Text(vm.errorMessage ?? "下拉刷新同步邮件，或尝试服务器搜索。")
                    } actions: {
                        Button("刷新") { Task { await vm.refresh() } }
                            .buttonStyle(.borderedProminent)
                            .tint(.blue)
                    }
                } else {
                    List {
                        if let err = vm.errorMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                                Text(err).font(.caption).foregroundStyle(.red)
                            }
                        }
                        if !vm.activeServerQuery.isEmpty {
                            HStack {
                                Text("搜索「\(vm.activeServerQuery)」· \(vm.serverMatchCount) 封")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("清除") {
                                    vm.searchText = ""
                                    Task { await vm.refresh() }
                                }
                                .font(.caption)
                            }
                        }
                        ForEach(vm.filteredMessages) { msg in
                            NavigationLink {
                                MessageDetailView(vm: vm, initialMessage: msg)
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Circle()
                                        .fill(msg.isRead ? Color.clear : Color.blue)
                                        .frame(width: 8, height: 8)
                                        .padding(.top, 6)
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(msg.senderName)
                                                .font(.subheadline.weight(msg.isRead ? .regular : .semibold))
                                                .lineLimit(1)
                                            Spacer()
                                            Text(msg.formattedDate)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(msg.subject)
                                            .font(.footnote.weight(msg.isRead ? .regular : .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .refreshable {
                        await vm.refresh()
                    }
                }
            }
            .navigationTitle(currentTitle)
            .searchable(text: $vm.searchText, prompt: "搜索主题或发件人（回车搜全部）")
            .onSubmit(of: .search) {
                Task { await vm.searchServer() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !vm.accounts.isEmpty {
                        Menu {
                            ForEach(vm.accounts) { acc in
                                Button {
                                    vm.selectAccount(acc)
                                } label: {
                                    Label(acc.email, systemImage: acc.id == vm.selectedAccountID ? "checkmark" : "envelope")
                                }
                            }
                            Divider()
                            Button {
                                showFolders = true
                            } label: {
                                Label("切换文件夹", systemImage: "folder")
                            }
                        } label: {
                            Image(systemName: "line.3.horizontal.circle")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            Task { await vm.refresh() }
                        } label: {
                            if vm.isLoadingList {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(vm.accounts.isEmpty || vm.isLoadingList)

                        Button {
                            showCompose = true
                        } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .disabled(vm.accounts.isEmpty)
                    }
                }
            }
            .sheet(isPresented: $showCompose) {
                ComposeView(vm: vm)
            }
            .sheet(isPresented: $showFolders) {
                NavigationStack {
                    List(vm.currentFolders) { f in
                        Button {
                            vm.selectFolder(f.name)
                            showFolders = false
                        } label: {
                            HStack {
                                Label(f.displayName, systemImage: f.systemImage)
                                Spacer()
                                if f.name == vm.selectedFolderName {
                                    Image(systemName: "checkmark").foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                    .navigationTitle("文件夹")
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showFolders = false }
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .task {
                if vm.messages.isEmpty && !vm.accounts.isEmpty {
                    await vm.refresh()
                }
            }
        }
    }

    private var currentTitle: String {
        if let f = vm.currentFolders.first(where: { $0.name == vm.selectedFolderName }) {
            return f.displayName
        }
        return "收件箱"
    }
}
