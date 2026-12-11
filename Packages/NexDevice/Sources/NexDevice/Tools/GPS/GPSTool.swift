import SwiftUI
import CoreLocation
import NexCore
import NexUI

/// Device › GPS and Speedometer.
public enum GPSTool {
    public static let id = "device.gps"
    public static let info = ToolInfo(
        id: id, title: "GPS and Speedometer",
        subtitle: "Position fix, accuracy, altitude, heading, live speed with max and trip distance",
        symbol: "location.circle", category: .device,
        keywords: ["gps", "gnss", "location", "coordinates", "latitude", "longitude", "speed", "speedometer", "kmh", "mph",
                   "altitude", "accuracy", "course", "trip", "odometer"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { GPSView() } }
}

/// Trip math kept pure for tests: distance adds only good fixes, max speed ignores noisy ones.
public struct TripMeter: Equatable, Sendable {
    public private(set) var distance: Double = 0       // meters
    public private(set) var maxSpeed: Double = 0       // m/s
    public private(set) var movingTime: TimeInterval = 0
    private var last: (lat: Double, lon: Double, time: Date)?

    public init() {}

    /// Feeds one fix. Fixes worse than 30 m, or jumps faster than 100 m/s, are ignored.
    public mutating func add(lat: Double, lon: Double, accuracy: Double, speed: Double, time: Date) {
        guard accuracy >= 0, accuracy <= 30 else { return }
        if speed >= 0, speed < 100 { maxSpeed = max(maxSpeed, speed) }
        if let l = last {
            let d = Self.haversine(l.lat, l.lon, lat, lon)
            let dt = time.timeIntervalSince(l.time)
            if dt > 0, d / dt < 100, d > accuracy * 0.25 {
                distance += d
                if speed > 0.5 { movingTime += dt }
            }
        }
        last = (lat, lon, time)
    }

    public var averageMovingSpeed: Double { movingTime > 0 ? distance / movingTime : 0 }

    /// Great-circle distance in meters.
    public static func haversine(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = 6_371_000.0
        let p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
        let dp = (lat2 - lat1) * .pi / 180, dl = (lon2 - lon1) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * atan2(a.squareRoot(), (1 - a).squareRoot())
    }

    public static func ==(a: TripMeter, b: TripMeter) -> Bool {
        a.distance == b.distance && a.maxSpeed == b.maxSpeed && a.movingTime == b.movingTime
    }
}

@MainActor
@Observable
final class LocationModel: NSObject, CLLocationManagerDelegate {
    @ObservationIgnored private let manager = CLLocationManager()
    var location: CLLocation?
    var heading: CLHeading?
    var status: CLAuthorizationStatus = .notDetermined
    var trip = TripMeter()
    var fixes = 0
    var errorText: String?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .otherNavigation
        status = manager.authorizationStatus
    }

    func start() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    func resetTrip() { trip = TripMeter() }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let s = m.authorizationStatus
        Task { @MainActor in
            self.status = s
            if s == .authorizedWhenInUse || s == .authorizedAlways { self.manager.startUpdatingLocation() }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            for l in locations {
                self.fixes += 1
                self.trip.add(lat: l.coordinate.latitude, lon: l.coordinate.longitude, accuracy: l.horizontalAccuracy,
                              speed: l.speed, time: l.timestamp)
            }
            self.location = locations.last
            self.errorText = nil
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        Task { @MainActor in self.heading = newHeading }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        let text = (error as? CLError)?.code == .denied ? "Location access is off." : error.localizedDescription
        Task { @MainActor in self.errorText = text }
    }
}

struct GPSView: View {
    @State private var model = LocationModel()
    @AppStorage(SettingsKey.units) private var units = UnitSystem.metric.rawValue
    private var imperial: Bool { units == UnitSystem.imperial.rawValue }

    var body: some View {
        DevicePage {
            if model.status == .denied || model.status == .restricted {
                UnavailableNote(title: "Location access is off",
                                reason: "Allow it in Settings › Privacy & Security › Location Services › NexUtility (While Using). NexUtility never stores or sends your location.",
                                symbol: "location.slash")
            }
            speedHero
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16, alignment: .top)], spacing: 16) {
                DeviceCard("Position", symbol: "mappin.and.ellipse") {
                    if let l = model.location {
                        InfoLine("Latitude", String(format: "%.6f°", l.coordinate.latitude))
                        InfoLine("Longitude", String(format: "%.6f°", l.coordinate.longitude))
                        InfoLine("Accuracy", length(l.horizontalAccuracy, prefix: "± "))
                        InfoLine("Altitude", l.verticalAccuracy >= 0 ? "\(length(l.altitude)) (± \(length(l.verticalAccuracy)))" : "No vertical fix yet")
                        if let floor = l.floor { InfoLine("Floor", "\(floor.level)") }
                        InfoLine("Fix age", "\(Int(max(Date().timeIntervalSince(l.timestamp), 0))) s")
                        if let info = l.sourceInformation {
                            InfoLine("Source", info.isSimulatedBySoftware ? "Simulated" : (info.isProducedByAccessory ? "Accessory" : "Built-in GPS"))
                        }
                        CopyButton(String(format: "%.6f, %.6f", l.coordinate.latitude, l.coordinate.longitude), title: "Copy Coordinates")
                    } else {
                        ProgressView("Waiting for a fix…")
                    }
                }
                DeviceCard("Trip", symbol: "point.topleft.down.to.point.bottomright.curvepath") {
                    InfoLine("Distance", length(model.trip.distance, large: true))
                    InfoLine("Max speed", speed(model.trip.maxSpeed))
                    InfoLine("Average while moving", speed(model.trip.averageMovingSpeed))
                    InfoLine("Moving time", DurationText.clock(model.trip.movingTime))
                    Button("Reset Trip", systemImage: "arrow.counterclockwise") { model.resetTrip() }
                }
                DeviceCard("Heading", symbol: "safari") {
                    if let h = model.heading, h.headingAccuracy >= 0 {
                        InfoLine("Magnetic", String(format: "%.0f°", h.magneticHeading))
                        if h.trueHeading >= 0 { InfoLine("True", String(format: "%.0f°", h.trueHeading)) }
                        InfoLine("Accuracy", String(format: "± %.0f°", h.headingAccuracy))
                    } else {
                        Text("Heading needs the magnetometer and a location fix.").font(.caption).foregroundStyle(.secondary)
                    }
                    if let l = model.location, l.course >= 0 { InfoLine("Course (direction of travel)", String(format: "%.0f°", l.course)) }
                }
            }
            if let e = model.errorText { ErrorText(e) }
            Text("Apps can't read satellite counts or signal strength on iOS; accuracy in meters is the official quality measure.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .verdictBar(GPSTool.id)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private var speedHero: some View {
        let s = max(model.location?.speed ?? 0, 0)
        return VStack(spacing: 4) {
            Text(String(format: "%.0f", imperial ? s * 2.236_936 : s * 3.6))
                .font(.system(size: 88, weight: .bold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText())
            Text(imperial ? "mph" : "km/h").font(.title3).foregroundStyle(.secondary)
            if let acc = model.location?.speedAccuracy, acc >= 0 {
                Text("± " + speed(acc)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private func speed(_ ms: Double) -> String {
        imperial ? String(format: "%.1f mph", ms * 2.236_936) : String(format: "%.1f km/h", ms * 3.6)
    }

    private func length(_ m: Double, prefix: String = "", large: Bool = false) -> String {
        if imperial {
            return large && m > 160 ? prefix + String(format: "%.2f mi", m / 1609.344) : prefix + String(format: "%.0f ft", m * 3.28084)
        }
        return large && m > 1000 ? prefix + String(format: "%.2f km", m / 1000) : prefix + String(format: "%.0f m", m)
    }
}
