import SwiftUI
import UIKit
import Charts
import CoreMotion
import NexCore
import NexUI

/// Device › Motion Sensors.
public enum SensorsTool {
    public static let id = "device.sensors"
    public static let info = ToolInfo(
        id: id, title: "Motion Sensors",
        subtitle: "Live accelerometer, gyroscope, magnetometer, barometer, altimeter, pedometer and proximity",
        symbol: "gyroscope", category: .device,
        keywords: ["accelerometer", "gyroscope", "gyro", "magnetometer", "magnetic field", "barometer", "pressure",
                   "altimeter", "altitude", "pedometer", "steps", "floors", "proximity", "sensor", "attitude", "tilt",
                   "motion", "activity", "g-force"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { SensorsView() } }
}

struct Vector3: Equatable {
    var x = 0.0, y = 0.0, z = 0.0
    var magnitude: Double { (x * x + y * y + z * z).squareRoot() }
}

/// Three ring buffers for x, y, z.
struct AxisSeries: Equatable {
    var x = RingSeries(capacity: 120), y = RingSeries(capacity: 120), z = RingSeries(capacity: 120)
    mutating func append(_ v: Vector3) { x.append(v.x); y.append(v.y); z.append(v.z) }
}

@MainActor
@Observable
final class SensorHub {
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private let altimeter = CMAltimeter()
    @ObservationIgnored private let pedometer = CMPedometer()
    @ObservationIgnored private let activity = CMMotionActivityManager()
    @ObservationIgnored private var proximityObserver: NSObjectProtocol?

    var accel = Vector3()
    var gyro = Vector3()
    var magnet = Vector3()
    var attitude = Vector3()
    var accelSeries = AxisSeries()
    var gyroSeries = AxisSeries()
    var magnetSeries = AxisSeries()
    var peakG = 0.0
    var pressureKPa: Double?
    var relativeAltitude: Double?
    var absoluteAltitude: Double?
    var absoluteAccuracy: Double?
    var steps: Int?
    var distance: Double?
    var floorsUp: Int?
    var floorsDown: Int?
    var activityText = ""
    var motionDenied = false
    var proximityAvailable = false
    var proximityNear = false
    var proximityCount = 0
    var magnetCalibration = ""

    var hasAccelerometer: Bool { motion.isAccelerometerAvailable }
    var hasGyro: Bool { motion.isGyroAvailable }
    var hasMagnetometer: Bool { motion.isMagnetometerAvailable }
    var hasDeviceMotion: Bool { motion.isDeviceMotionAvailable }
    var hasBarometer: Bool { CMAltimeter.isRelativeAltitudeAvailable() }
    var hasAbsoluteAltitude: Bool { CMAltimeter.isAbsoluteAltitudeAvailable() }
    var hasPedometer: Bool { CMPedometer.isStepCountingAvailable() }
    var hasActivity: Bool { CMMotionActivityManager.isActivityAvailable() }

    func start() {
        let rate = 1.0 / 20
        if motion.isDeviceMotionAvailable {
            motion.deviceMotionUpdateInterval = rate
            let frame: CMAttitudeReferenceFrame = CMMotionManager.availableAttitudeReferenceFrames().contains(.xMagneticNorthZVertical)
                ? .xMagneticNorthZVertical : .xArbitraryZVertical
            motion.startDeviceMotionUpdates(using: frame, to: .main) { [weak self] m, _ in
                guard let self, let m else { return }
                let a = Vector3(x: m.userAcceleration.x + m.gravity.x, y: m.userAcceleration.y + m.gravity.y, z: m.userAcceleration.z + m.gravity.z)
                self.accel = a
                self.accelSeries.append(a)
                self.peakG = max(self.peakG, a.magnitude)
                let g = Vector3(x: m.rotationRate.x, y: m.rotationRate.y, z: m.rotationRate.z)
                self.gyro = g
                self.gyroSeries.append(g)
                self.attitude = Vector3(x: m.attitude.roll, y: m.attitude.pitch, z: m.attitude.yaw)
                let f = m.magneticField
                if f.accuracy != .uncalibrated {
                    let v = Vector3(x: f.field.x, y: f.field.y, z: f.field.z)
                    self.magnet = v
                    self.magnetSeries.append(v)
                }
                self.magnetCalibration = switch f.accuracy {
                case .uncalibrated: "Uncalibrated: move the device in a figure 8"
                case .low: "Low accuracy"
                case .medium: "Medium accuracy"
                case .high: "High accuracy"
                @unknown default: ""
                }
            }
        } else {
            if motion.isAccelerometerAvailable {
                motion.accelerometerUpdateInterval = rate
                motion.startAccelerometerUpdates(to: .main) { [weak self] d, _ in
                    guard let self, let d else { return }
                    let v = Vector3(x: d.acceleration.x, y: d.acceleration.y, z: d.acceleration.z)
                    self.accel = v; self.accelSeries.append(v); self.peakG = max(self.peakG, v.magnitude)
                }
            }
            if motion.isGyroAvailable {
                motion.gyroUpdateInterval = rate
                motion.startGyroUpdates(to: .main) { [weak self] d, _ in
                    guard let self, let d else { return }
                    let v = Vector3(x: d.rotationRate.x, y: d.rotationRate.y, z: d.rotationRate.z)
                    self.gyro = v; self.gyroSeries.append(v)
                }
            }
        }
        // Raw magnetometer when device motion can't give a calibrated field.
        if !motion.isDeviceMotionAvailable, motion.isMagnetometerAvailable {
            motion.magnetometerUpdateInterval = rate
            motion.startMagnetometerUpdates(to: .main) { [weak self] d, _ in
                guard let self, let d else { return }
                let v = Vector3(x: d.magneticField.x, y: d.magneticField.y, z: d.magneticField.z)
                self.magnet = v; self.magnetSeries.append(v)
            }
        }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] d, error in
                guard let self else { return }
                if let error = error as NSError?, error.code == Int(CMErrorMotionActivityNotAuthorized.rawValue) { self.motionDenied = true }
                guard let d else { return }
                self.pressureKPa = d.pressure.doubleValue
                self.relativeAltitude = d.relativeAltitude.doubleValue
            }
        }
        if CMAltimeter.isAbsoluteAltitudeAvailable() {
            altimeter.startAbsoluteAltitudeUpdates(to: .main) { [weak self] d, _ in
                guard let self, let d else { return }
                self.absoluteAltitude = d.altitude
                self.absoluteAccuracy = d.accuracy
            }
        }
        if CMPedometer.isStepCountingAvailable() {
            let start = Calendar.current.startOfDay(for: Date())
            pedometer.startUpdates(from: start) { [weak self] d, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let error = error as NSError?, error.code == Int(CMErrorMotionActivityNotAuthorized.rawValue) { self.motionDenied = true }
                    guard let d else { return }
                    self.steps = d.numberOfSteps.intValue
                    self.distance = d.distance?.doubleValue
                    self.floorsUp = d.floorsAscended?.intValue
                    self.floorsDown = d.floorsDescended?.intValue
                }
            }
        }
        if CMMotionActivityManager.isActivityAvailable() {
            activity.startActivityUpdates(to: .main) { [weak self] a in
                guard let self, let a else { return }
                var kinds: [String] = []
                if a.stationary { kinds.append("Still") }
                if a.walking { kinds.append("Walking") }
                if a.running { kinds.append("Running") }
                if a.cycling { kinds.append("Cycling") }
                if a.automotive { kinds.append("In a vehicle") }
                let confidence = ["low", "medium", "high"][min(a.confidence.rawValue, 2)]
                self.activityText = kinds.isEmpty ? "Unknown" : "\(kinds.joined(separator: ", ")) (\(confidence) confidence)"
            }
        }
        // Proximity: enabling only sticks on devices that have the sensor (iPhone).
        UIDevice.current.isProximityMonitoringEnabled = true
        proximityAvailable = UIDevice.current.isProximityMonitoringEnabled
        if proximityAvailable {
            proximityObserver = NotificationCenter.default.addObserver(forName: UIDevice.proximityStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.proximityNear = UIDevice.current.proximityState
                    if self.proximityNear { self.proximityCount += 1 }
                }
            }
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        motion.stopAccelerometerUpdates()
        motion.stopGyroUpdates()
        motion.stopMagnetometerUpdates()
        altimeter.stopRelativeAltitudeUpdates()
        altimeter.stopAbsoluteAltitudeUpdates()
        pedometer.stopUpdates()
        activity.stopActivityUpdates()
        UIDevice.current.isProximityMonitoringEnabled = false
        if let proximityObserver { NotificationCenter.default.removeObserver(proximityObserver) }
        proximityObserver = nil
    }
}

struct SensorsView: View {
    @State private var hub = SensorHub()

    var body: some View {
        DevicePage {
            if hub.motionDenied {
                UnavailableNote(title: "Motion & Fitness access is off",
                                reason: "Turn it on in Settings › Privacy & Security › Motion & Fitness › NexUtility to see the barometer and pedometer.",
                                symbol: "hand.raised")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)], spacing: 16) {
                if hub.hasAccelerometer {
                    axisCard("Accelerometer", "move.3d", unit: "g", hub.accel, hub.accelSeries,
                             extra: String(format: "Total %.2f g · peak %.2f g", hub.accel.magnitude, hub.peakG))
                } else {
                    UnavailableNote(title: "Accelerometer", reason: "Not available on this device.")
                }
                if hub.hasGyro {
                    axisCard("Gyroscope", "gyroscope", unit: "rad/s", hub.gyro, hub.gyroSeries, extra: "Rotation speed around each axis")
                } else {
                    UnavailableNote(title: "Gyroscope", reason: "Not available on this device.")
                }
                if hub.hasMagnetometer {
                    axisCard("Magnetometer", "location.north.line", unit: "µT", hub.magnet, hub.magnetSeries,
                             extra: [String(format: "Field %.0f µT (Earth is 25 to 65 µT)", hub.magnet.magnitude), hub.magnetCalibration].filter { !$0.isEmpty }.joined(separator: " · "))
                } else {
                    UnavailableNote(title: "Magnetometer", reason: "Not available on this device.")
                }
                if hub.hasDeviceMotion {
                    DeviceCard("Attitude", symbol: "level") {
                        InfoLine("Roll", degrees(hub.attitude.x))
                        InfoLine("Pitch", degrees(hub.attitude.y))
                        InfoLine("Yaw", degrees(hub.attitude.z))
                    }
                }
                barometerCard
                pedometerCard
                proximityCard
            }
        }
        .verdictBar(SensorsTool.id)
        .onAppear { hub.start() }
        .onDisappear { hub.stop() }
    }

    private func degrees(_ r: Double) -> String { String(format: "%.1f°", r * 180 / .pi) }

    private func axisCard(_ title: String, _ symbol: String, unit: String, _ v: Vector3, _ s: AxisSeries, extra: String) -> some View {
        DeviceCard(title, symbol: symbol) {
            HStack {
                axisValue("X", v.x, .red); axisValue("Y", v.y, .green); axisValue("Z", v.z, .blue)
            }
            Chart {
                ForEach(Array(s.x.values.enumerated()), id: \.offset) { LineMark(x: .value("t", $0.offset), y: .value(unit, $0.element), series: .value("a", "X")).foregroundStyle(.red) }
                ForEach(Array(s.y.values.enumerated()), id: \.offset) { LineMark(x: .value("t", $0.offset), y: .value(unit, $0.element), series: .value("a", "Y")).foregroundStyle(.green) }
                ForEach(Array(s.z.values.enumerated()), id: \.offset) { LineMark(x: .value("t", $0.offset), y: .value(unit, $0.element), series: .value("a", "Z")).foregroundStyle(.blue) }
            }
            .chartXAxis(.hidden)
            .chartXScale(domain: 0...120)
            .frame(height: 110)
            Text(extra).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func axisValue(_ name: String, _ value: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption.weight(.bold)).foregroundStyle(color)
            Text(String(format: "%+.2f", value)).font(.callout.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var barometerCard: some View {
        if hub.hasBarometer {
            DeviceCard("Barometer and altimeter", symbol: "barometer") {
                InfoLine("Air pressure", hub.pressureKPa.map { String(format: "%.2f hPa", $0 * 10) } ?? "Waiting…")
                InfoLine("Height change", hub.relativeAltitude.map { String(format: "%+.2f m", $0) } ?? "Waiting…")
                if hub.hasAbsoluteAltitude {
                    InfoLine("Altitude", hub.absoluteAltitude.map { String(format: "%.0f m ± %.0f m", $0, hub.absoluteAccuracy ?? 0) } ?? "Waiting for GPS…")
                }
                Text("Raise the device about a meter: height change should follow.").font(.caption).foregroundStyle(.secondary)
            }
        } else {
            UnavailableNote(title: "Barometer", reason: "This device has no barometer, or it's running in the Simulator.")
        }
    }

    @ViewBuilder private var pedometerCard: some View {
        if hub.hasPedometer {
            DeviceCard("Pedometer (today)", symbol: "figure.walk") {
                InfoLine("Steps", hub.steps.map { "\($0)" } ?? "Waiting…")
                if let d = hub.distance { InfoLine("Distance", Measurement(value: d, unit: UnitLength.meters).formatted(.measurement(width: .abbreviated, usage: .road))) }
                if let up = hub.floorsUp { InfoLine("Floors up / down", "\(up) / \(hub.floorsDown ?? 0)") }
                if hub.hasActivity { InfoLine("Activity", hub.activityText.isEmpty ? "Waiting…" : hub.activityText) }
            }
        } else {
            UnavailableNote(title: "Pedometer", reason: "Step counting isn't available on this device.")
        }
    }

    @ViewBuilder private var proximityCard: some View {
        if hub.proximityAvailable {
            DeviceCard("Proximity sensor", symbol: "sensor") {
                HStack {
                    Image(systemName: hub.proximityNear ? "hand.raised.fill" : "hand.raised")
                        .font(.largeTitle).foregroundStyle(hub.proximityNear ? .green : .secondary)
                    VStack(alignment: .leading) {
                        Text(hub.proximityNear ? "Something is near" : "Nothing near").font(.headline)
                        Text("Cover the top of the screen with your hand. The screen turns off while covered; that's normal. Triggered \(hub.proximityCount)×.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            UnavailableNote(title: "Proximity sensor", reason: "Only iPhone has a proximity sensor apps can read.")
        }
    }
}
