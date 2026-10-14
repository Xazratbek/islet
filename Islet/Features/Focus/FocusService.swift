import SwiftUI
import Observation

/// Watches the Focus (Do Not Disturb) database for mode changes. Needs Full Disk Access.
@MainActor
@Observable
final class FocusService {
    private(set) var isActive = false
    private(set) var modeName = "Focus"
    private(set) var symbol = "moon.fill"
    private(set) var tint: Color = .indigo
    private(set) var isReadable = false

    @ObservationIgnored var onChange: ((FocusEvent) -> Void)?
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var didLoad = false

    private let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/DoNotDisturb/DB", isDirectory: true)

    func start() {
        read()
        watchDirectory()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
    }

    private func watchDirectory() {
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                self?.read()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    private func read() {
        let assertionsURL = directory.appendingPathComponent("Assertions.json")
        guard let data = try? Data(contentsOf: assertionsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let store = (json["data"] as? [[String: Any]])?.first else {
            isReadable = false
            return
        }
        isReadable = true

        let records = store["storeAssertionRecords"] as? [[String: Any]] ?? []
        let modeID = records.lazy
            .compactMap { ($0["assertionDetails"] as? [String: Any])?["assertionDetailsModeIdentifier"] as? String }
            .first
        let active = modeID != nil

        if let modeID { loadMode(modeID) }
        defer { didLoad = true }
        guard active != isActive else { return }
        isActive = active
        if didLoad {
            onChange?(FocusEvent(isOn: active, name: modeName, symbol: symbol, tint: tint))
        }
    }

    private func loadMode(_ identifier: String) {
        let url = directory.appendingPathComponent("ModeConfigurations.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let store = (json["data"] as? [[String: Any]])?.first,
              let configurations = store["modeConfigurations"] as? [String: Any],
              let mode = (configurations[identifier] as? [String: Any])?["mode"] as? [String: Any] else { return }
        modeName = mode["name"] as? String ?? "Focus"
        symbol = (mode["symbolImageName"] as? String).flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil ? $0 : nil } ?? "moon.fill"
        tint = Self.color(named: mode["tintColorName"] as? String)
    }

    private static func color(named name: String?) -> Color {
        switch name {
        case "systemPurpleColor": .purple
        case "systemOrangeColor": .orange
        case "systemBlueColor": .blue
        case "systemGreenColor": .green
        case "systemPinkColor": .pink
        case "systemRedColor": .red
        case "systemYellowColor": .yellow
        case "systemTealColor": .teal
        case "systemMintColor": .mint
        case "systemCyanColor": .cyan
        case "systemBrownColor": .brown
        case "systemGrayColor": .gray
        default: .indigo
        }
    }
}
