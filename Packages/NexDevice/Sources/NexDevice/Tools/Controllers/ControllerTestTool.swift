import SwiftUI
import GameController
import NexCore
import NexUI

/// Device › Controller and Keyboard Test.
public enum ControllerTestTool {
    public static let id = "device.controllers"
    public static let info = ToolInfo(
        id: id, title: "Controller and Keyboard Test",
        subtitle: "Every button, stick and trigger of a game controller, and every key of a hardware keyboard",
        symbol: "gamecontroller", category: .device,
        keywords: ["gamepad", "controller", "xbox", "playstation", "dualsense", "dualshock", "joystick", "stick drift",
                   "trigger", "keyboard", "key test", "magic keyboard", "keycode", "mouse"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ControllerTestView() } }
}

struct ControllerSnapshot: Identifiable, Equatable {
    struct Stick: Equatable { var name: String; var x: Float; var y: Float }
    struct Button: Equatable { var name: String; var value: Float; var pressed: Bool }
    var id: String
    var name: String
    var battery: String?
    var buttons: [Button]
    var sticks: [Stick]
}

/// Stick drift check: a resting stick should read near zero. Pure for tests.
public enum StickDrift {
    public static func isDrifting(x: Float, y: Float, deadzone: Float = 0.08) -> Bool {
        (x * x + y * y).squareRoot() > deadzone
    }
}

@MainActor
@Observable
final class ControllerWatcher {
    var controllers: [ControllerSnapshot] = []
    var keyboardConnected = false
    var keysDown: [String] = []
    var keysSeen: [String] = []
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var poll: Task<Void, Never>?
    /// Buttons ever pressed, per controller, to show what's been tested.
    var pressedEver: [String: Set<String>] = [:]

    func start() {
        GCController.startWirelessControllerDiscovery {}
        let nc = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect, .GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            tokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.attachKeyboard() }
            })
        }
        attachKeyboard()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                self?.read()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    func stop() {
        GCController.stopWirelessControllerDiscovery()
        poll?.cancel()
        for t in tokens { NotificationCenter.default.removeObserver(t) }
        tokens.removeAll()
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = nil
    }

    private func attachKeyboard() {
        keyboardConnected = GCKeyboard.coalesced != nil
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = { [weak self] _, _, keyCode, pressed in
            let name = Self.keyName(keyCode)
            Task { @MainActor in
                guard let self else { return }
                if pressed {
                    if !self.keysDown.contains(name) { self.keysDown.append(name) }
                    if !self.keysSeen.contains(name) { self.keysSeen.append(name) }
                } else {
                    self.keysDown.removeAll { $0 == name }
                }
            }
        }
    }

    nonisolated static func keyName(_ code: GCKeyCode) -> String {
        let raw = code.rawValue
        // HID usage page 7: a-z = 4...29, 1-9,0 = 30...39
        if (4...29).contains(raw) { return String(Character(UnicodeScalar(UInt8(raw - 4) + 65))) }
        if (30...38).contains(raw) { return "\(raw - 29)" }
        let names: [Int: String] = [39: "0", 40: "Return", 41: "Esc", 42: "Delete", 43: "Tab", 44: "Space", 45: "-", 46: "=",
                                    47: "[", 48: "]", 49: "\\", 51: ";", 52: "'", 53: "`", 54: ",", 55: ".", 56: "/",
                                    57: "Caps Lock", 79: "→", 80: "←", 81: "↓", 82: "↑", 224: "Left Control", 225: "Left Shift",
                                    226: "Left Option", 227: "Left Command", 228: "Right Control", 229: "Right Shift",
                                    230: "Right Option", 231: "Right Command", 76: "Forward Delete", 74: "Home", 77: "End",
                                    75: "Page Up", 78: "Page Down"]
        if let n = names[raw] { return n }
        if (58...69).contains(raw) { return "F\(raw - 57)" }
        return "Key \(raw)"
    }

    private func read() {
        controllers = GCController.controllers().map { c in
            let profile = c.physicalInputProfile
            let id = "\(ObjectIdentifier(c).hashValue)"
            var buttons: [ControllerSnapshot.Button] = []
            for (name, b) in profile.buttons.sorted(by: { $0.key < $1.key }) {
                buttons.append(.init(name: b.localizedName ?? name, value: b.value, pressed: b.isPressed))
                if b.isPressed { pressedEver[id, default: []].insert(name) }
            }
            var sticks: [ControllerSnapshot.Stick] = []
            for (name, d) in profile.dpads.sorted(by: { $0.key < $1.key }) {
                sticks.append(.init(name: d.localizedName ?? name, x: d.xAxis.value, y: d.yAxis.value))
            }
            var battery: String?
            if let b = c.battery {
                battery = "\(Int(b.batteryLevel * 100)) %" + (b.batteryState == .charging ? ", charging" : "")
            }
            return ControllerSnapshot(id: id, name: c.vendorName ?? c.productCategory, battery: battery, buttons: buttons, sticks: sticks)
        }
    }
}

struct ControllerTestView: View {
    @State private var watcher = ControllerWatcher()

    var body: some View {
        DevicePage {
            if watcher.controllers.isEmpty {
                UnavailableNote(title: "No controller connected",
                                reason: "Pair an Xbox, PlayStation, Switch Pro or MFi controller in Settings › Bluetooth, or plug one in. It appears here right away.",
                                symbol: "gamecontroller")
            }
            ForEach(watcher.controllers) { c in
                DeviceCard(c.name, symbol: "gamecontroller.fill", trailing: c.battery) {
                    let tested = watcher.pressedEver[c.id]?.count ?? 0
                    Text("\(tested) of \(c.buttons.count) buttons pressed so far").font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(c.sticks, id: \.name) { stickView($0) }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                        ForEach(c.buttons, id: \.name) { b in
                            VStack(spacing: 4) {
                                Text(b.name).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                                ProgressView(value: Double(b.value))
                                    .tint(b.pressed ? .green : .accentColor)
                            }
                            .padding(8)
                            .background((b.pressed ? Color.green.opacity(0.25) : Color.secondary.opacity(0.1)), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
            }
            DeviceCard("Keyboard", symbol: "keyboard", trailing: watcher.keyboardConnected ? "Connected" : "Not connected") {
                if watcher.keyboardConnected {
                    Text(watcher.keysDown.isEmpty ? "Press any key" : watcher.keysDown.joined(separator: " + "))
                        .font(.title2.weight(.semibold).monospaced())
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    if !watcher.keysSeen.isEmpty {
                        Text("Keys that worked (\(watcher.keysSeen.count)): " + watcher.keysSeen.joined(separator: " "))
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Text("Some keys (Globe, brightness, media) are taken by iOS and never reach apps.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Connect a Magic Keyboard, Smart Keyboard or Bluetooth keyboard to test every key.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .verdictBar(ControllerTestTool.id)
        .onAppear { watcher.start() }
        .onDisappear { watcher.stop() }
    }

    private func stickView(_ s: ControllerSnapshot.Stick) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.4), lineWidth: 2)
                Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 1).scaleEffect(0.08 * 2)
                Circle().fill(StickDrift.isDrifting(x: s.x, y: s.y) ? Color.orange : Color.accentColor)
                    .frame(width: 14, height: 14)
                    .offset(x: CGFloat(s.x) * 50, y: CGFloat(-s.y) * 50)
            }
            .frame(width: 114, height: 114)
            Text(s.name).font(.caption.weight(.semibold))
            Text(String(format: "x %+.2f  y %+.2f", s.x, s.y)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}
