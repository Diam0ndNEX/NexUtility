import Foundation

/// Integrated loudness (LUFS) as defined by ITU-R BS.1770-4 / EBU R128: K-weighting, 400 ms blocks with 75 %
/// overlap, absolute gate at -70 LUFS and relative gate 10 LU below. Feed interleaved float samples.
public struct LoudnessMeter {
    private struct Biquad {
        var b0, b1, b2, a1, a2: Double
        var z1 = 0.0, z2 = 0.0
        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    public let sampleRate: Double
    public let channels: Int
    private var shelf: [Biquad]
    private var highpass: [Biquad]
    private let subBlockFrames: Int
    private var subBlockSum = 0.0
    private var subBlockCount = 0
    private var recentSubBlocks: [Double] = []
    private var blockEnergies: [Double] = []

    public init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = max(1, channels)
        // Pre-filter (high shelf) and RLB high-pass, coefficients for any sample rate (as in libebur128).
        var f0 = 1681.974450955533, g = 3.999843853973347, q = 0.7071752369554196
        var k = tan(Double.pi * f0 / sampleRate)
        let vh = pow(10, g / 20), vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        let s = Biquad(b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
                       a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        f0 = 38.13547087602444; q = 0.5003270373238773; g = 0
        k = tan(Double.pi * f0 / sampleRate)
        a0 = 1 + k / q + k * k
        let h = Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        shelf = Array(repeating: s, count: self.channels)
        highpass = Array(repeating: h, count: self.channels)
        subBlockFrames = max(1, Int(sampleRate * 0.1))
    }

    /// Feeds `frames` interleaved frames.
    public mutating func process(_ samples: UnsafeBufferPointer<Float>, frames: Int) {
        let ch = channels
        // Channel weights: 1.0 for the first three (L, R, C), 1.41 for surrounds; LFE isn't separated here.
        for f in 0..<frames {
            var sum = 0.0
            for c in 0..<ch {
                let x = Double(samples[f * ch + c])
                let y = highpass[c].process(shelf[c].process(x))
                sum += (c >= 3 ? 1.41 : 1.0) * y * y
            }
            subBlockSum += sum
            subBlockCount += 1
            if subBlockCount == subBlockFrames { closeSubBlock() }
        }
    }

    public mutating func process(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { process($0, frames: samples.count / channels) }
    }

    private mutating func closeSubBlock() {
        recentSubBlocks.append(subBlockSum / Double(subBlockCount))
        subBlockSum = 0; subBlockCount = 0
        if recentSubBlocks.count > 4 { recentSubBlocks.removeFirst() }
        if recentSubBlocks.count == 4 { blockEnergies.append(recentSubBlocks.reduce(0, +) / 4) }
    }

    static func lufs(_ energy: Double) -> Double { -0.691 + 10 * log10(max(energy, 1e-20)) }

    /// Integrated loudness in LUFS (-70 or lower = silence).
    public var integrated: Double {
        let abs = blockEnergies.filter { Self.lufs($0) > -70 }
        guard !abs.isEmpty else { return -.infinity }
        let relGate = Self.lufs(abs.reduce(0, +) / Double(abs.count)) - 10
        let gated = abs.filter { Self.lufs($0) > relGate }
        guard !gated.isEmpty else { return -.infinity }
        return Self.lufs(gated.reduce(0, +) / Double(gated.count))
    }
}

/// Finds quiet stretches. Works on 10 ms windows of interleaved float samples.
public struct SilenceDetector {
    public let sampleRate: Double
    public let channels: Int
    public let thresholdDB: Double
    private let windowFrames: Int
    private var windowSum = 0.0
    private var windowCount = 0
    private var framesSeen = 0
    /// Loud/quiet flag per 10 ms window.
    private(set) var loud: [Bool] = []
    public private(set) var peak: Float = 0

    public init(sampleRate: Double, channels: Int, thresholdDB: Double = -50) {
        self.sampleRate = sampleRate
        self.channels = max(1, channels)
        self.thresholdDB = thresholdDB
        windowFrames = max(1, Int(sampleRate / 100))
    }

    public mutating func process(_ samples: UnsafeBufferPointer<Float>, frames: Int) {
        let ch = channels
        for f in 0..<frames {
            var m: Float = 0
            for c in 0..<ch {
                let v = samples[f * ch + c]
                let a = abs(v)
                if a > peak { peak = a }
                m += v * v
            }
            windowSum += Double(m) / Double(ch)
            windowCount += 1
            framesSeen += 1
            if windowCount == windowFrames { closeWindow() }
        }
    }

    public mutating func process(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { process($0, frames: samples.count / channels) }
    }

    public mutating func finish() { if windowCount > 0 { closeWindow() } }

    private mutating func closeWindow() {
        let rms = (windowSum / Double(windowCount)).squareRoot()
        loud.append(20 * log10(max(rms, 1e-12)) > thresholdDB)
        windowSum = 0; windowCount = 0
    }

    private var window: Double { Double(windowFrames) / sampleRate }

    /// First and last moment with sound (seconds). nil = all silent.
    public var soundRange: ClipRange? {
        guard let first = loud.firstIndex(of: true), let last = loud.lastIndex(of: true) else { return nil }
        return ClipRange(start: Double(first) * window, end: min(Double(last + 1) * window, Double(framesSeen) / sampleRate))
    }

    /// Quiet stretches at least `minimum` seconds long (seconds).
    public func silences(minimum: Double) -> [ClipRange] {
        var out: [ClipRange] = []
        var start: Int?
        for (i, isLoud) in (loud + [true]).enumerated() {
            if !isLoud { if start == nil { start = i } } else if let s = start {
                let r = ClipRange(start: Double(s) * window, end: Double(i) * window)
                if r.duration >= minimum { out.append(r) }
                start = nil
            }
        }
        return out
    }

    /// Pieces of sound between silences: split points are the middle of each long silence. Silence at the very
    /// start and end is dropped.
    public func pieces(minimumSilence: Double, total: Double) -> [ClipRange] {
        guard let sound = soundRange else { return [] }
        let cuts = silences(minimum: minimumSilence).filter { $0.start > sound.start && $0.end < sound.end }
        var out: [ClipRange] = []
        var cursor = sound.start
        for c in cuts {
            out.append(ClipRange(start: cursor, end: c.start + min(0.25, c.duration / 2)))
            cursor = max(c.start, c.end - min(0.25, c.duration / 2))
        }
        out.append(ClipRange(start: cursor, end: min(sound.end, total)))
        return out.filter { $0.duration > 0.05 }
    }
}

/// Gain and fades applied while writing.
public struct GainEnvelope: Sendable, Equatable {
    public var gain: Float = 1
    public var fadeIn: Double = 0
    public var fadeOut: Double = 0
    public var duration: Double = 0
    public init(gain: Float = 1, fadeIn: Double = 0, fadeOut: Double = 0, duration: Double = 0) {
        self.gain = gain; self.fadeIn = fadeIn; self.fadeOut = fadeOut; self.duration = duration
    }

    /// Gain at time t (seconds from the start of the output).
    public func value(at t: Double) -> Float {
        var g = gain
        if fadeIn > 0, t < fadeIn { g *= Float(max(0, t / fadeIn)) }
        if fadeOut > 0, t > duration - fadeOut { g *= Float(max(0, (duration - t) / fadeOut)) }
        return g
    }

    public var isUnity: Bool { gain == 1 && fadeIn == 0 && fadeOut == 0 }
}

public enum Loudness {
    /// Gain (linear) that brings `measured` LUFS to `target`, limited so the peak stays under `ceilingDB` dBFS.
    public static func gain(measured: Double, target: Double, peak: Float, ceilingDB: Double = -1) -> (gain: Float, limited: Bool) {
        guard measured.isFinite, measured > -70 else { return (1, false) }
        let wanted = pow(10, (target - measured) / 20)
        guard peak > 0 else { return (Float(wanted), false) }
        let maxGain = pow(10, ceilingDB / 20) / Double(peak)
        return wanted > maxGain ? (Float(maxGain), true) : (Float(wanted), false)
    }
}
