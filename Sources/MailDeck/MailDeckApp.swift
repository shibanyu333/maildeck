import SwiftUI
import AppKit

@main
struct MailDeckEntry {
    static func main() {
        if MailDeckCLI.shouldRunCLI(args: CommandLine.arguments) {
            MailDeckCLI.runAndExit(args: CommandLine.arguments)
        }
        MailDeckApp.main()
    }
}

struct MailDeckApp: App {
    @StateObject private var vm = MailViewModel()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("MailDeck 邮箱") {
            ContentView(vm: vm)
                .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1180, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("写新邮件") {
                    vm.openNewCompose()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("添加邮箱账号...") {
                    vm.editingAccount = nil
                    vm.showAccountEditor = true
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])

                Button("偏好设置...") {
                    vm.showSettingsSheet = true
                }
                .keyboardShortcut(",", modifiers: .command)

                Divider()

                Button("刷新当前文件夹") {
                    Task { await vm.refreshCurrentFolder() }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}
