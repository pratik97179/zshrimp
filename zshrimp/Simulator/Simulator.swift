import AppKit

/// Boots iOS simulators and brings up Simulator.app, through `xcrun simctl`.
nonisolated enum Simulator {
    struct Device: Decodable, Sendable {
        let udid: String
        let name: String
        let state: String
        var isBooted: Bool { state == "Booted" }
    }

    struct Runtime: Sendable {
        /// "iOS 27.0"
        let name: String
        let devices: [Device]
    }

    /// Available iOS runtimes with at least one device, newest first.
    static func runtimes() async -> [Runtime] {
        struct List: Decodable { let devices: [String: [Device]] }
        guard let data = try? await run(["simctl", "list", "devices", "available", "-j"]),
              let list = try? JSONDecoder().decode(List.self, from: data)
        else { return [] }
        let prefix = "com.apple.CoreSimulator.SimRuntime.iOS-"
        return list.devices
            .compactMap { id, devices -> (version: [Int], runtime: Runtime)? in
                guard id.hasPrefix(prefix), !devices.isEmpty else { return nil }
                let parts = id.dropFirst(prefix.count).split(separator: "-")
                return (parts.compactMap { Int($0) }, Runtime(name: "iOS " + parts.joined(separator: "."), devices: devices))
            }
            .sorted { $0.version.lexicographicallyPrecedes($1.version) == false }
            .map(\.runtime)
    }

    static func open(_ device: Device) async {
        if !device.isBooted {
            _ = try? await run(["simctl", "boot", device.udid])
        }
        // Older Xcodes ship Simulator.app; newer ones show simulators in DeviceHub.
        let configuration = NSWorkspace.OpenConfiguration()
        let app: URL
        if let simulator = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iphonesimulator") {
            app = simulator
            configuration.arguments = ["-CurrentDeviceUDID", device.udid]
        } else if let deviceHub = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Devices") {
            app = deviceHub
        } else {
            return
        }
        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }

    private static func run(_ arguments: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/xcrun")
            process.arguments = arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { _ in
                continuation.resume(returning: output.fileHandleForReading.readDataToEndOfFile())
            }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }
}

extension AppDelegate {
    /// Lists simulators under the rail button; picking one boots it and opens Simulator.app.
    @objc func showSimulators(_ sender: Any?) {
        guard let anchor = sender as? NSView else { return }
        Task {
            let runtimes = await Simulator.runtimes()
            let menu = NSMenu()
            if runtimes.isEmpty {
                menu.addItem(withTitle: "No iOS simulators", action: nil, keyEquivalent: "")
            }
            for runtime in runtimes {
                if menu.numberOfItems > 0 { menu.addItem(.separator()) }
                menu.addItem(.sectionHeader(title: runtime.name))
                for device in runtime.devices {
                    let item = NSMenuItem(title: device.name, action: #selector(openSimulator(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = device
                    item.state = device.isBooted ? .on : .off
                    menu.addItem(item)
                }
            }
            menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.maxX + 4, y: anchor.bounds.minY), in: anchor)
        }
    }

    @objc private func openSimulator(_ item: NSMenuItem) {
        guard let device = item.representedObject as? Simulator.Device else { return }
        Task { await Simulator.open(device) }
    }
}
