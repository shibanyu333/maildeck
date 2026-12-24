import SwiftUI

@main
struct MailDeckApp: App {
    @StateObject private var vm = MailViewModel()

    var body: some Scene {
        WindowGroup {
            TabView {
                InboxView(vm: vm)
                    .tabItem {
                        Label("邮件", systemImage: "tray")
                    }
                AccountsView(vm: vm)
                    .tabItem {
                        Label("账号", systemImage: "person.crop.circle")
                    }
                SettingsView(vm: vm)
                    .tabItem {
                        Label("设置", systemImage: "gearshape")
                    }
            }
            .tint(.blue)
        }
    }
}
