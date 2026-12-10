import SwiftUI
import LocalAuthentication
import NexCore
import NexUI

/// Device › Face ID Test. A hardware check only: NexUtility locks nothing.
public enum FaceIDTestTool {
    public static let id = "device.face-id"
    public static let info = ToolInfo(
        id: id, title: "Face ID Test",
        subtitle: "Checks that Face ID or Touch ID is set up and recognizes you, with the exact failure reason",
        symbol: "faceid", category: .device,
        keywords: ["face id", "touch id", "biometrics", "truedepth", "face recognition", "fingerprint", "sensor"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { FaceIDTestView() } }
}

public enum BiometricOutcome: Equatable, Sendable {
    case success
    case failed(String)
    case unavailable(String)

    /// Plain-words explanation of an LAError code.
    public static func explain(_ code: Int) -> BiometricOutcome {
        switch LAError.Code(rawValue: code) {
        case .authenticationFailed: .failed("Face not recognized. Try again in good light, or check for a dirty or cracked front camera area.")
        case .userCancel: .failed("Cancelled.")
        case .userFallback: .failed("You chose the passcode instead.")
        case .systemCancel: .failed("iOS cancelled the check (another app or a call came in).")
        case .biometryNotAvailable: .unavailable("Biometrics aren't available. On a device with Face ID this can point to a TrueDepth hardware fault.")
        case .biometryNotEnrolled: .unavailable("No face or fingerprint is set up. Add one in Settings › Face ID & Passcode.")
        case .biometryLockout: .unavailable("Locked after too many tries. Unlock the device with your passcode, then test again.")
        case .passcodeNotSet: .unavailable("No device passcode is set, so biometrics are off.")
        case .notInteractive: .failed("The check couldn't show its prompt.")
        default: .failed("Failed with code \(code).")
        }
    }
}

struct FaceIDTestView: View {
    @State private var kind: LABiometryType = .none
    @State private var availability: String?
    @State private var outcome: BiometricOutcome?
    @State private var attempts = 0
    @State private var successes = 0

    private var name: String {
        switch kind {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        default: "Biometrics"
        }
    }

    var body: some View {
        DevicePage {
            VStack(spacing: 12) {
                Image(systemName: kind == .touchID ? "touchid" : "faceid")
                    .font(.system(size: 72, weight: .light))
                    .foregroundStyle(color)
                    .symbolEffect(.bounce, value: attempts)
                Text(name).font(.title2.weight(.bold))
                if let availability { Text(availability).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)

            Button { Task { await test() } } label: {
                Label("Test \(name)", systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(availability != nil && kind == .none)

            if let outcome {
                switch outcome {
                case .success:
                    Label("\(name) works", systemImage: "checkmark.seal.fill").foregroundStyle(.green).font(.headline)
                case .failed(let why):
                    Label(why, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                case .unavailable(let why):
                    UnavailableNote(title: "\(name) not available", reason: why, symbol: "faceid")
                }
            }
            if attempts > 0 {
                DeviceCard("This session", symbol: "number") {
                    InfoLine("Attempts", "\(attempts)")
                    InfoLine("Recognized", "\(successes)")
                }
            }
            Text("This only tests the sensor. NexUtility doesn't lock anything and never sees your face data.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .verdictBar(FaceIDTestTool.id, note: attempts > 0 ? "\(successes) of \(attempts) recognized" : "")
        .onAppear(perform: check)
    }

    private var color: Color {
        switch outcome {
        case .success: .green
        case .failed: .red
        default: ToolCategory.device.tint
        }
    }

    private func check() {
        let ctx = LAContext()
        var err: NSError?
        let ok = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
        kind = ctx.biometryType
        if !ok, let err {
            if case .unavailable(let why) = BiometricOutcome.explain(err.code) { availability = why }
            else { availability = err.localizedDescription }
        } else {
            availability = nil
        }
    }

    private func test() async {
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""
        attempts += 1
        do {
            let ok = try await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Test that biometrics recognize you")
            outcome = ok ? .success : .failed("Not recognized.")
            if ok { successes += 1; Haptics.success() }
        } catch let e as LAError {
            outcome = BiometricOutcome.explain(e.errorCode)
            Haptics.error()
        } catch {
            outcome = .failed(error.localizedDescription)
        }
        check()
    }
}
