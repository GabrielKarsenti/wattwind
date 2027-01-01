import SwiftUI
import AppKit
import WattwindCore

@main
struct WattwindMain: App {
    @StateObject private var model = AppModel()
    @State private var showOnboarding: Bool = !DaemonInstaller.isInstalled

    init() {
        // Mevcut plist farklı bir binary'ye işaret ediyorsa (örn. /opt/homebrew/bin'den
        // /Applications/Wattwind.app içine geçiş) VEYA plist var ama daemon yüklü değilse
        // (bootout sonrası yeniden açılış), sessizce yeniden kur.
        let cli = embeddedCLIPath()
        guard FileManager.default.fileExists(atPath: cli) else { return }
        if !DaemonInstaller.isInstalled { return }
        let installedPath = DaemonInstaller.installedBinaryPath()
        let pathChanged = installedPath != nil && installedPath != cli
        let needsBootstrap = !DaemonInstaller.isRunning()
        if pathChanged || needsBootstrap {
            try? DaemonInstaller.install(binaryPath: cli)
        }
    }

    var body: some Scene {
        Window("Wattwind", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 600)
                .background(WindowVisibilityObserver(onChange: model.setAnalyticsVisible))
                .sheet(isPresented: $showOnboarding) {
                    OnboardingView(isPresented: $showOnboarding)
                }
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh") { model.refreshAll() }
                    .keyboardShortcut("r", modifiers: .command)
            }
            CommandGroup(replacing: .appInfo) {
                Button("About Wattwind") { AboutPanel.show() }
                Divider()
                BatteryDetailsWindowOpener()
                LanguageMenuItem()
            }
            CommandGroup(replacing: .help) {
                HelpMenuItem()
            }
        }

        MenuBarExtra {
            BatteryMenuView(fans: model.fans, charge: model.chargeLimit)
                .environmentObject(model)
        } label: {
            BatteryMenuLabel(model: model, fans: model.fans)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environmentObject(model)
        }

        Window("Wattwind Help", id: "help") {
            HelpView()
        }
        .windowResizability(.contentSize)

        Window("Display Brightness", id: "displayBrightness") {
            DisplayBrightnessCard(controller: model.displayBrightness, extra: model.extra, logo: model.logo)
                .padding(16)
                .frame(width: 420)
        }
        .windowResizability(.contentSize)

        Window("Battery Details", id: "batteryDetails") {
            BatteryDetailsView(compact: false)
                .environmentObject(model)
        }
        .windowResizability(.contentSize)
    }
}

/// CommandGroup içinden SwiftUI'nin openWindow Environment'ını kullanmak için ufak bir View.
struct HelpMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Wattwind Help") {
            openWindow(id: "help")
        }
        .keyboardShortcut("?", modifiers: .command)
    }
}
