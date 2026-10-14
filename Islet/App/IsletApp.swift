import SwiftUI

@main
struct IsletApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var settings: AppSettings

    init() {
        LegacyMigration.run()
        _settings = State(initialValue: AppSettings.shared)
    }

    var body: some Scene {
        MenuBarExtra("Islet", systemImage: "capsule.fill", isInserted: $settings.showMenuBarIcon) {
            Button("Open Island") { AppModel.shared.state.expand() }
            Button("Settings…") { SettingsWindowController.show() }
                .keyboardShortcut(",")
            Divider()
            Button("Quit Islet") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var islandWindow: IslandWindowController?
    private var servicesProvider: ShelfServicesProvider?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let model = AppModel.shared
        islandWindow = IslandWindowController(model: model)
        model.start()

        let provider = ShelfServicesProvider(model: model)
        servicesProvider = provider
        NSApp.servicesProvider = provider
        NSUpdateDynamicServices()
        #if DEBUG
        DebugHooks.install(model: model)
        #endif

        if !UserDefaults.standard.bool(forKey: "didShowOnboarding") {
            UserDefaults.standard.set(true, forKey: "didShowOnboarding")
            SettingsWindowController.show(tab: .permissions)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowController.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.stop()
    }
}

/// One-time carry-over from the app's previous names (Orol, DynamicIsland): settings, clipboard
/// history and shelf files. Onboarding is shown again because the new bundle ID needs fresh grants.
private enum LegacyMigration {
    private static let legacyNames = ["Orol", "DynamicIsland"]

    static func run() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "migratedLegacyNames") else { return }
        defaults.set(true, forKey: "migratedLegacyNames")

        for name in legacyNames {
            guard let legacy = defaults.persistentDomain(forName: "uz.xazratbek.\(name)") else { continue }
            for (key, value) in legacy where key != "didShowOnboarding" && !key.hasPrefix("NS") && !key.hasPrefix("migrated") && defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }

        let fileManager = FileManager.default
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent("Islet", isDirectory: true)
        for name in legacyNames {
            let legacyFolder = support.appendingPathComponent(name, isDirectory: true)
            if fileManager.fileExists(atPath: legacyFolder.path), !fileManager.fileExists(atPath: folder.path) {
                try? fileManager.moveItem(at: legacyFolder, to: folder)
            }
        }
    }
}
