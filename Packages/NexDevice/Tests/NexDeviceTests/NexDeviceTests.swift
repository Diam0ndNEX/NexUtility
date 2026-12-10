import Testing
import Foundation
import NexCore
import NexUI
@testable import NexDevice

@MainActor
@Suite struct NexDeviceModuleTests {
    @Test func toolsAreWellFormed() {
        let registry = ToolRegistry()
        registry.register([NexDeviceModule.self])
        #expect(registry.problems.isEmpty, "\(registry.problems)")
        #expect(NexDeviceModule.tools.count >= 28)
        for tool in NexDeviceModule.tools {
            #expect(tool.info.category == .device)
            #expect(!tool.info.title.isEmpty && !tool.info.subtitle.isEmpty && !tool.info.symbol.isEmpty)
            #expect(!tool.info.keywords.isEmpty, "\(tool.id) has no search keywords")
        }
    }

    @Test func everyCheckupTestIsARegisteredTool() {
        let ids = Set(NexDeviceModule.tools.map(\.id))
        for t in HardwareTests.all { #expect(ids.contains(t.id), "\(t.id) missing") }
        #expect(!HardwareTests.tests(for: .quick, custom: []).isEmpty)
        #expect(HardwareTests.tests(for: .full, custom: []).count == HardwareTests.all.count)
        #expect(HardwareTests.tests(for: .custom, custom: ["device.gps"]).map(\.id) == ["device.gps"])
        #expect(HardwareTests.catalog.contains { $0.id == "device.nfc" })
        // The Simulator has no NFC reader, so the test and the tool are hidden there.
        #expect(HardwareTests.all.contains { $0.id == "device.nfc" } == HardwareTests.nfcSupported)
        #expect(ids.contains("device.nfc") == HardwareTests.nfcSupported)
    }
}

@Suite struct SystemStatsTests {
    @Test func cpuUsageHandlesWrap() {
        let a = CPUTicks(user: UInt32.max - 49, system: 0, idle: 0, nice: 0)
        let b = CPUTicks(user: 50, system: 0, idle: 100, nice: 0)   // user wrapped: +100 busy, +100 idle
        #expect(abs(CPUStats.usage(from: a, to: b) - 0.5) < 1e-9)
        #expect(CPUStats.usage(from: b, to: b) == 0)
        let total = CPUStats.usage(from: [a, a], to: [b, a])
        #expect(abs(total.total - 0.25) < 1e-9)
        #expect(total.cores.count == 2)
    }

    @Test func networkThroughputWrapsAndGroupsByKind() {
        let a = [InterfaceCounters(name: "en0", received: UInt32.max - 999, sent: 0),
                 InterfaceCounters(name: "pdp_ip0", received: 0, sent: 0),
                 InterfaceCounters(name: "lo0", received: 0, sent: 0)]
        let b = [InterfaceCounters(name: "en0", received: 1000, sent: 500),
                 InterfaceCounters(name: "pdp_ip0", received: 2000, sent: 0),
                 InterfaceCounters(name: "lo0", received: 999_999, sent: 0),
                 InterfaceCounters(name: "utun3", received: 5, sent: 5)]   // new interface: ignored this step
        let t = NetworkStats.throughput(from: a, to: b, seconds: 2)
        #expect(t[.wifi]?.receivedBytes == 2000)
        #expect(t[.wifi]?.receivedPerSecond == 1000)
        #expect(t[.wifi]?.sentPerSecond == 250)
        #expect(t[.cellular]?.receivedBytes == 2000)
        #expect(t[.vpn] == nil)
        #expect(NetworkStats.throughput(from: a, to: b, seconds: 0).isEmpty)
    }

    @Test func interfaceKinds() {
        #expect(InterfaceKind.of("en0") == .wifi)
        #expect(InterfaceKind.of("en2") == .wired)
        #expect(InterfaceKind.of("pdp_ip1") == .cellular)
        #expect(InterfaceKind.of("utun0") == .vpn)
        #expect(InterfaceKind.of("awdl0") == .awdl)
        #expect(InterfaceKind.of("lo0") == nil)
    }

    @Test func marketingSizes() {
        #expect(StorageSnapshot(total: 994_662_584_320, availableImportant: 0, availableNow: 0).marketingSize == "1 TB")
        #expect(StorageSnapshot(total: 494_384_795_648, availableImportant: 0, availableNow: 0).marketingSize == "512 GB")
        #expect(StorageSnapshot(total: 255_000_000_000, availableImportant: 0, availableNow: 0).marketingSize == "256 GB")
        #expect(MemoryStats.marketingGB(11_950_000_000) == 12)
        #expect(MemoryStats.marketingGB(8 * 1_073_741_824) == 8)
        let s = StorageSnapshot(total: 100, availableImportant: 25, availableNow: 20)
        #expect(s.used == 75 && s.usedFraction == 0.75)
    }

    @Test func memorySnapshotMath() {
        let m = MemorySnapshot(total: 1000, free: 100, active: 300, inactive: 200, wired: 200, compressed: 100, appFootprint: 10, appAvailable: 5)
        #expect(m.used == 600)
        #expect(abs(m.pressure - 0.7) < 1e-9)
        let live = MemoryStats.snapshot()
        #expect(live.total > 0)
        #expect(live.appFootprint > 0)
    }

    @Test func liveReadersWork() {
        #expect((CPUStats.perCoreTicks()?.count ?? 0) > 0)
        #expect(StorageStats.snapshot() != nil)
        #expect(Sysctl.uptime() > 0)
        #expect(!DeviceCatalog.identifier.isEmpty)
    }

    @Test func durations() {
        #expect(DurationText.long(59) == "59 s")
        #expect(DurationText.long(3_725) == "1 h 2 min")
        #expect(DurationText.long(90_061) == "1 d 1 h 1 min")
        #expect(DurationText.clock(65) == "01:05")
        #expect(DurationText.clock(3_661) == "1:01:01")
        #expect(ByteCount.bitRate(125_000) == "1.0 Mbit/s")
        #expect(ByteCount.bitRate(0) == "0 bit/s")
    }

    @Test func catalog() {
        #expect(DeviceCatalog.info(for: "iPhone18,2")?.name == "iPhone 17 Pro Max")
        #expect(DeviceCatalog.info(for: "iPhone18,2")?.ppi == 460)
        #expect(DeviceCatalog.info(for: "iPad17,3")?.chip == "M5")
        #expect(DeviceCatalog.displayName(for: "iPhone99,1") == "iPhone (iPhone99,1)")
    }
}

@Suite struct MonitorTests {
    @Test func csvHasHeaderAndOneLinePerSample() {
        let s = MonitorSample(date: Date(timeIntervalSince1970: 0), cpu: 0.5, cores: [0.5], appCPU: 0.1, memoryUsed: 1_048_576 * 100,
                              memoryFraction: 0.25, appMemory: 1_048_576, received: 125_000, sent: 0, wifi: .zero, cellular: .zero,
                              battery: 0.8, charging: true, thermal: 2)
        let csv = MonitorCSV.make([s, s])
        let lines = csv.split(separator: "\n")
        #expect(lines.count == 3)
        #expect(lines[0] == Substring(MonitorCSV.header))
        #expect(lines[1].contains("50.0,10.0,100,25.0,1,1000.0"))
        #expect(lines[1].hasSuffix("80,1,serious"))
        #expect(lines[1].split(separator: ",", omittingEmptySubsequences: false).count == MonitorCSV.header.split(separator: ",").count)
    }

    @Test func floatingLines() {
        let s = MonitorSample(date: Date(), cpu: 0.42, cores: [], appCPU: 0, memoryUsed: 0, memoryFraction: 0.5, appMemory: 0,
                              received: 1_250_000, sent: 125_000, wifi: .zero, cellular: .zero, battery: 0.5, charging: false, thermal: 0)
        #expect(FloatingContent.network.lines(s, now: Date()) == ["↓ 10.0 Mbit/s", "↑ 1.0 Mbit/s"])
        #expect(FloatingContent.cpu.lines(s, now: Date())[0].hasPrefix("CPU 42"))
        #expect(FloatingContent.battery.lines(s, now: Date()) == ["Battery 50 %", "Thermal Nominal"])
        #expect(FloatingContent.network.lines(nil, now: Date()) == ["Measuring…"])
        #expect(FloatingContent.clock.lines(nil, now: Date()).count == 1)
        #expect(FloatingContent.all.lines(s, now: Date()).count == 3)
    }

    @Test func infoTextRender() {
        let text = InfoText.render([InfoSection("A", [InfoRow("x", "1")]), InfoSection("B", [InfoRow("y", "2")])])
        #expect(text == "== A ==\nx: 1\n\n== B ==\ny: 2")
    }
}

@Suite struct HardwareTestLogicTests {
    @Test func touchGridCoverage() {
        var g = TouchGrid(size: CGSize(width: 440, height: 880), cell: 44)
        #expect(g.columns == 10 && g.rows == 20 && g.total == 200)
        #expect(g.index(at: CGPoint(x: 0, y: 0), in: CGSize(width: 440, height: 880)) == 0)
        #expect(g.index(at: CGPoint(x: 439, y: 879), in: CGSize(width: 440, height: 880)) == 199)
        #expect(g.index(at: CGPoint(x: 500, y: 10), in: CGSize(width: 440, height: 880)) == nil)
        let first = g.touch(CGPoint(x: 10, y: 10), in: CGSize(width: 440, height: 880))
        let again = g.touch(CGPoint(x: 12, y: 12), in: CGSize(width: 440, height: 880))
        #expect(first)
        #expect(!again)
        for i in 0..<200 {
            let r = g.rect(i, in: CGSize(width: 440, height: 880))
            g.touch(CGPoint(x: r.midX, y: r.midY), in: CGSize(width: 440, height: 880))
        }
        #expect(g.isComplete)
    }

    @Test func frameStats() {
        let stamps = (0...120).map { Double($0) / 120 }
        let r = FrameStats.measure(stamps)
        #expect(abs(r.fps - 120) < 0.01)
        #expect(abs(r.worstMs - 8.333) < 0.01)
        #expect(FrameStats.measure([1]).fps == 0)
    }

    @Test func tripMeter() {
        // 0.01° of latitude ≈ 1112 m.
        #expect(abs(TripMeter.haversine(48, 16, 48.01, 16) - 1112) < 2)
        var t = TripMeter()
        let start = Date()
        t.add(lat: 48, lon: 16, accuracy: 5, speed: 10, time: start)
        t.add(lat: 48.001, lon: 16, accuracy: 5, speed: 12, time: start.addingTimeInterval(10))
        t.add(lat: 49, lon: 16, accuracy: 5, speed: 12, time: start.addingTimeInterval(11))     // jump: ignored
        t.add(lat: 48.002, lon: 16, accuracy: 200, speed: 90, time: start.addingTimeInterval(20)) // bad fix: ignored
        #expect(abs(t.distance - 111.2) < 1)
        #expect(t.maxSpeed == 12)
        #expect(t.movingTime == 10)
    }

    @Test func biometricExplanations() {
        if case .unavailable = BiometricOutcome.explain(-7) {} else { Issue.record("not enrolled should be unavailable") }
        if case .failed = BiometricOutcome.explain(-1) {} else { Issue.record("auth failed should be failed") }
        if case .failed(let s) = BiometricOutcome.explain(-9999) { #expect(s.contains("-9999")) }
    }

    @Test func volumePresses() {
        var d = VolumePressDetector(initial: 0.5)
        let up = d.feed(0.5625)
        let down = d.feed(0.5)
        let same = d.feed(0.5)
        #expect(up == .up)
        #expect(down == .down)
        #expect(same == nil)
        #expect(d.ups == 1 && d.downs == 1)
        var fresh = VolumePressDetector()
        let firstFeed = fresh.feed(0.3)
        #expect(firstFeed == nil)
    }

    @Test func stickDrift() {
        #expect(!StickDrift.isDrifting(x: 0.02, y: -0.03))
        #expect(StickDrift.isDrifting(x: 0.1, y: 0.05))
    }

    @Test func depthStats() {
        let values: [Float32] = [1, 2, 3, .nan, 0, 4, 5, 6, 7]
        let s = values.withUnsafeBufferPointer { DepthStats.compute($0, width: 3, height: 3) }
        #expect(s.center == 0)          // middle pixel has no depth
        #expect(s.nearest == 1 && s.farthest == 7)
        #expect(abs(s.validFraction - 7.0 / 9) < 1e-9)
    }

    @Test func bleHelpers() {
        #expect(BLECompany.companyID(from: Data([0x4C, 0x00, 0x02])) == 0x004C)
        #expect(BLECompany.name(from: Data([0x4C, 0x00])) == "Apple")
        #expect(BLECompany.name(from: Data([0xFF, 0xFF])) == "Company 0xFFFF")
        #expect(BLECompany.name(from: Data([0x01])) == nil)
        #expect(abs((BLECompany.roughDistance(rssi: -59, txPower: nil) ?? 0) - 1) < 1e-9)
        #expect(BLECompany.roughDistance(rssi: 127, txPower: nil) == nil)
    }

    @Test func ndefDecoding() {
        #expect(NDEFDecode.uri(Data([0x04]) + Data("example.com".utf8)) == "https://example.com")
        #expect(NDEFDecode.uri(Data([0x00]) + Data("tel:123".utf8)) == "tel:123")
        let t = NDEFDecode.text(Data([0x02]) + Data("en".utf8) + Data("Hello".utf8))
        #expect(t?.language == "en" && t?.text == "Hello")
        #expect(NDEFDecode.text(Data([0x05, 0x65])) == nil)
    }

    @Test func hapticPatterns() {
        #expect(HapticPatterns.heartbeat().count == 6)
        let ramp = HapticPatterns.ramp(steps: 5, over: 1)
        #expect(ramp.map(\.intensity) == [0.2, 0.4, 0.6, 0.8, 1.0])
        #expect(ramp.last?.time == 0.8)
        #expect(HapticPatterns.morse("sos").count == 9)
    }
}

@Suite struct AudioTests {
    @Test func sineHasTheRightFrequency() {
        var s = ToneSynth(sampleRate: 48_000)
        s.frequency = 1_000
        var crossings = 0
        var prev = s.next()
        for _ in 0..<48_000 {
            let v = s.next()
            if prev < 0 && v >= 0 { crossings += 1 }
            prev = v
        }
        #expect(abs(crossings - 1_000) <= 1)
    }

    @Test func waveformsStayInRange() {
        for w in Waveform.allCases {
            var s = ToneSynth(sampleRate: 44_100)
            s.waveform = w
            s.frequency = 440
            for _ in 0..<10_000 {
                let v = s.next()
                #expect(v >= -1 && v <= 1)
            }
        }
    }

    @Test func sweepAndLogScale() {
        #expect(sweepFrequency(at: 0, from: 20, to: 20_000, duration: 10) == 20)
        #expect(abs(sweepFrequency(at: 10, from: 20, to: 20_000, duration: 10) - 20_000) < 1e-6)
        #expect(abs(sweepFrequency(at: 5, from: 20, to: 20_000, duration: 10) - 632.455) < 0.01)
        #expect(abs(LogFrequency.frequency(LogFrequency.position(440)) - 440) < 1e-6)
        #expect(LogFrequency.frequency(0) == 20 && abs(LogFrequency.frequency(1) - 20_000) < 1e-6)
    }

    @Test func levelMath() {
        let sine = (0..<4800).map { Float(sin(2 * Double.pi * Double($0) / 48)) }
        let rms = sine.withUnsafeBufferPointer { LevelMath.rms($0) }
        #expect(abs(LevelMath.dbfs(rms) + 3.01) < 0.05)
        #expect(LevelMath.dbfs(0) == -160)
        #expect(abs(LevelMath.leq([60, 60]) - 60) < 1e-9)
        #expect(abs(LevelMath.leq([60, 70]) - 67.4) < 0.05)
        var stats = SoundStats()
        stats.add(level: 40, peak: 50)
        stats.add(level: 60, peak: 70)
        #expect(stats.minimum == 40 && stats.maximum == 60 && stats.peak == 70)
        #expect(abs(stats.average - 57.04) < 0.05)
    }
}

@Suite struct PerformanceTests {
    @Test func storageSpeedRunsAndCleansUp() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ctx = JobContext(workspace: dir) { _ in }
        let r = try await StorageSpeedOperation(folder: dir).run(options: .init(sizeMiB: 8, randomSeconds: 0.2), context: ctx)
        #expect(r.sequentialWrite > 0 && r.sequentialRead > 0 && r.randomRead > 0 && r.randomWriteIOPS > 0)
        #expect(r.fileSize == 8 * 1_048_576)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(left.isEmpty, "temp file left behind: \(left)")
    }

    @Test func storageSpeedCancelsAndCleansUp() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let task = Task {
            try await StorageSpeedOperation(folder: dir).run(options: .init(sizeMiB: 512, randomSeconds: 5), context: JobContext(workspace: dir) { _ in })
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        _ = await task.result
        let left = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        #expect(left.isEmpty)
    }

    @Test func throttleMath() {
        let steady = Array(repeating: 100.0, count: 30)
        #expect(ThrottleMath.retained(steady) == 1)
        let throttled = Array(repeating: 100.0, count: 15) + Array(repeating: 60.0, count: 15)
        #expect(abs((ThrottleMath.retained(throttled) ?? 0) - 0.6) < 1e-9)
        #expect(ThrottleMath.retained([1, 2]) == nil)
    }
}

@MainActor
@Suite struct StoreTests {
    private func tempDir() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("nexdev-\(UUID().uuidString)") }

    @Test func clipboardDedupePinAndClear() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(folder: dir)
        store.add(text: "one")
        store.add(text: "https://example.com/a")
        store.add(text: "one")
        #expect(store.items.map(\.text) == ["one", "https://example.com/a"])
        #expect(store.items[1].kind == .link)
        #expect(store.add(text: "   ") == nil)
        store.togglePin(store.items[1])
        #expect(store.search("").first?.text == "https://example.com/a")
        #expect(store.search("ONE").map(\.text) == ["one"])
        store.clearUnpinned()
        #expect(store.items.map(\.text) == ["https://example.com/a"])
        // Persisted
        #expect(ClipboardStore(folder: dir).items.count == 1)
    }

    @Test func clipboardLimit() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(folder: dir)
        for i in 0..<(ClipboardStore.limit + 5) { store.add(text: "item \(i)") }
        #expect(store.items.count == ClipboardStore.limit)
        #expect(store.items.first?.text == "item \(ClipboardStore.limit + 4)")
    }

    @Test func checkupRunResumesFromDisk() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("c.json")
        let store = CheckupStore(url: url)
        store.start(mode: .quick, custom: [])
        #expect(store.isRunning && store.state.position == 0)
        store.set("device.display", .passed, note: "ok")
        store.advance()
        let reopened = CheckupStore(url: url)
        #expect(reopened.state.position == 1)
        #expect(reopened.record("device.display")?.verdict == .passed)
        for _ in 0..<20 { reopened.advance() }
        #expect(!reopened.isRunning)
    }

    @Test func checkupReport() {
        let results = ["device.display": TestRecord(verdict: .passed), "device.touch": TestRecord(verdict: .failed, note: "dead zone")]
        let lines = CheckupReport.lines(results: results)
        #expect(lines.count == HardwareTests.all.count)
        let summary = CheckupReport.summary(lines)
        #expect(summary.hasPrefix("1 passed, 1 failed"))
        let text = CheckupReport.text(device: "Test Phone", date: Date(), info: [InfoSection("Device", [InfoRow("Model", "X")])], lines: lines)
        #expect(text.contains("Touch and Pencil: Failed (dead zone)"))
        #expect(text.contains("== Device =="))
    }

    @Test func checkupPDF() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let rows = (0..<120).map { InfoRow("Row \($0)", "Value \($0)") }
        try CheckupReport.pdf(device: "Test", date: Date(), info: [InfoSection("Long", rows)], lines: CheckupReport.lines(results: [:]), to: url)
        let data = try Data(contentsOf: url)
        #expect(data.starts(with: Data("%PDF".utf8)))
    }

    @Test func batteryLogDedupe() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = BatteryLogger(url: dir.appendingPathComponent("b.json"))
        let t = Date()
        log.add(BatterySample(date: t, level: 0.5, charging: false))
        log.add(BatterySample(date: t.addingTimeInterval(10), level: 0.5, charging: false))
        log.add(BatterySample(date: t.addingTimeInterval(20), level: 0.49, charging: false))
        #expect(log.samples.count == 2)
        #expect(log.csv().split(separator: "\n").count == 3)
    }
}

@Suite struct AnalysisTests {
    @Test func batteryRates() {
        let t = Date()
        var s: [BatterySample] = []
        // Charging 1 % per minute for 10 minutes, then a 2 h gap, then draining 10 % over 1 hour.
        for i in 0...10 { s.append(BatterySample(date: t.addingTimeInterval(Double(i) * 60), level: 0.5 + Double(i) / 100, charging: true)) }
        let d0 = t.addingTimeInterval(3 * 3600)
        for i in 0...6 { s.append(BatterySample(date: d0.addingTimeInterval(Double(i) * 600), level: 0.9 - Double(i) / 60, charging: false)) }
        let r = BatteryAnalysis.rates(s)
        #expect(abs((r.chargePerMinute ?? 0) - 1) < 1e-6)
        #expect(abs((r.drainPerHour ?? 0) - 10) < 1e-6)
        #expect(abs((BatteryAnalysis.minutesToFull(level: 0.7, chargePerMinute: 1) ?? 0) - 50) < 0.001)
        #expect(BatteryAnalysis.hoursLeft(level: 0.5, drainPerHour: 10) == 5)
        #expect(BatteryAnalysis.rates([]).chargePerMinute == nil)
    }

    @Test func analyticsBatteryParsing() {
        let text = """
        {"bug_type":"211","timestamp":"2026-12-01 09:41:02.00 +0100","os_version":"iPhone OS 27.2"}
        {"message":{"last_value_CycleCount":120,"last_value_MaximumCapacityPercent":98,"last_value_NominalChargeCapacity":4790}}
        {"message":{"last_value_CycleCount":121, "last_value_AppleRawMaxCapacity" : 4801, "last_value_AverageTemperature": 27}}
        """
        let b = AnalyticsLogParser.battery(in: text)
        #expect(b.cycleCount == 121)
        #expect(b.maximumCapacityPercent == 98)
        #expect(b.rawMaxCapacity == 4801)
        #expect(b.averageTemperature == 27)
        #expect(b.estimatedHealth == 0.98)
        #expect(AnalyticsLogParser.battery(in: "nothing here").isEmpty)
        let est = BatteryHealthReport(nominalChargeCapacity: 4000, designCapacity: 5000)
        #expect(est.estimatedHealth == 0.8)
    }

    @Test func analyticsMergeKeepsNewest() {
        var old = BatteryHealthReport(); old.cycleCount = 10; old.sourceDate = Date(timeIntervalSince1970: 0); old.maximumCapacityPercent = 100
        var new = BatteryHealthReport(); new.cycleCount = 20; new.sourceDate = Date(timeIntervalSince1970: 100)
        let m = AnalyticsLogParser.merge([new, old])
        #expect(m.cycleCount == 20 && m.maximumCapacityPercent == 100)
    }

    @Test func crashHeader() {
        let ips = """
        {"app_name":"Safari","timestamp":"2026-12-01 09:41:02.00 +0100","bug_type":"309","os_version":"iPhone OS 27.2 (24C101)"}
        {"more":"body"}
        """
        let c = AnalyticsLogParser.crash(in: ips, fileName: "Safari-2026-12-01-094102.ips")
        #expect(c?.name == "Safari")
        #expect(c?.kind == "App crash")
        #expect(c?.date != nil)
        #expect(AnalyticsLogParser.crash(in: "not json", fileName: "x") == nil)
        #expect(AnalyticsLogParser.kind(bugType: "210") == "Kernel panic")
        #expect(AnalyticsLogParser.dateFromFileName("Analytics-2026-12-01-094102.ips.ca.synced") != nil)
        #expect(AnalyticsLogParser.dateFromFileName("random.txt") == nil)
    }

    @Test func localeReport() {
        let s = LocaleReport.sections(locale: Locale(identifier: "de_AT"), timeZone: TimeZone(identifier: "Europe/Vienna")!,
                                      now: Date(timeIntervalSince1970: 1_765_000_000))
        let rows = Dictionary(s.flatMap(\.rows).map { ($0.label, $0.value) }, uniquingKeysWith: { a, _ in a })
        #expect(rows["Region"] == "Austria")
        #expect(rows["Decimal separator"] == ",")
        #expect(rows["Measurement system"] == "Metric")
        #expect(rows["Clock"] == "24-hour")
        #expect(["Montag", "Monday"].contains(rows["First day of week"] ?? ""))
        #expect(rows["UTC offset"] == "UTC+01:00")
    }

    @Test func fingerprintID() {
        let a = ["userAgent": "UA", "canvas": "abc"]
        #expect(FingerprintScript.identifier(a) == FingerprintScript.identifier(a))
        #expect(FingerprintScript.identifier(a) != FingerprintScript.identifier(["userAgent": "UA", "canvas": "abd"]))
        #expect(FingerprintScript.identifier(a).count == 16)
        #expect(FingerprintScript.html.contains("messageHandlers.nex"))
    }
}
