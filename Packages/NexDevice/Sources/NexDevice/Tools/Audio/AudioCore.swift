import Foundation
import AVFoundation
import NexCore

public enum Waveform: String, CaseIterable, Identifiable, Codable, Sendable {
    case sine, square, triangle, sawtooth, whiteNoise, pinkNoise
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .sine: "Sine"
        case .square: "Square"
        case .triangle: "Triangle"
        case .sawtooth: "Sawtooth"
        case .whiteNoise: "White noise"
        case .pinkNoise: "Pink noise"
        }
    }
    public var isNoise: Bool { self == .whiteNoise || self == .pinkNoise }
}

/// Sample-by-sample oscillator. Pure value type so tests can check frequency and level.
public struct ToneSynth: Sendable {
    public var waveform: Waveform = .sine
    public var frequency: Double = 440
    public var sampleRate: Double
    private var phase: Double = 0
    private var rng: UInt64 = 0x9E37_79B9_7F4A_7C15
    // Paul Kellet's pink noise filter state
    private var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0

    public init(sampleRate: Double) { self.sampleRate = sampleRate }

    private mutating func white() -> Double {
        rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
        return Double(rng % 2_000_001) / 1_000_000 - 1
    }

    /// Next sample in -1...1.
    public mutating func next() -> Float {
        let v: Double
        switch waveform {
        case .sine: v = sin(2 * .pi * phase)
        case .square: v = phase < 0.5 ? 1 : -1
        case .triangle: v = phase < 0.5 ? 4 * phase - 1 : 3 - 4 * phase
        case .sawtooth: v = 2 * phase - 1
        case .whiteNoise: v = white()
        case .pinkNoise:
            let w = white()
            b0 = 0.99886 * b0 + w * 0.0555179; b1 = 0.99332 * b1 + w * 0.0750759
            b2 = 0.96900 * b2 + w * 0.1538520; b3 = 0.86650 * b3 + w * 0.3104856
            b4 = 0.55000 * b4 + w * 0.5329522; b5 = -0.7616 * b5 - w * 0.0168980
            v = (b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362) * 0.11
            b6 = w * 0.115926
        }
        phase += frequency / sampleRate
        if phase >= 1 { phase -= floor(phase) }
        return Float(max(min(v, 1), -1))
    }
}

/// Frequency of a logarithmic sweep at time t (seconds) from f1 to f2 over `duration`.
public func sweepFrequency(at t: Double, from f1: Double, to f2: Double, duration: Double) -> Double {
    guard duration > 0, f1 > 0, f2 > 0 else { return f1 }
    let x = min(max(t / duration, 0), 1)
    return f1 * pow(f2 / f1, x)
}

public enum Channel: String, CaseIterable, Identifiable, Sendable {
    case left, both, right
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    var pan: (Float, Float) {
        switch self {
        case .left: (1, 0)
        case .both: (1, 1)
        case .right: (0, 1)
        }
    }
}

/// Shared parameters read by the realtime render block. Plain stores; small races are inaudible.
final class ToneParameters: @unchecked Sendable {
    var waveform: Waveform = .sine
    var frequency: Double = 440
    var amplitude: Float = 0.3
    var channel: Channel = .both
    var sweep: (from: Double, to: Double, duration: Double)?
    var sweepStart: Double = 0
    var time: Double = 0
    var synth = ToneSynth(sampleRate: 48_000)
}

/// Plays generated tones through AVAudioEngine.
@MainActor
final class TonePlayer {
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    let params = ToneParameters()
    private(set) var isPlaying = false

    func play() throws {
        guard !isPlaying else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [])
        try session.setActive(true)
        let output = engine.outputNode.inputFormat(forBus: 0)
        let rate = output.sampleRate > 0 ? output.sampleRate : 48_000
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
        let p = params
        p.time = 0
        p.synth = ToneSynth(sampleRate: rate)
        let node = Self.makeNode(format: format, rate: rate, params: p)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        source = node
        isPlaying = true
    }


    /// Built outside the main actor: the render block runs on the realtime audio thread.
    nonisolated private static func makeNode(format: AVAudioFormat, rate: Double, params p: ToneParameters) -> AVAudioSourceNode {
        return AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            p.synth.waveform = p.waveform
            let (gl, gr) = p.channel.pan
            for frame in 0..<Int(frameCount) {
                if let s = p.sweep {
                    p.synth.frequency = sweepFrequency(at: p.time - p.sweepStart, from: s.from, to: s.to, duration: s.duration)
                } else {
                    p.synth.frequency = p.frequency
                }
                let v = p.synth.next() * p.amplitude
                p.time += 1 / rate
                for (i, buffer) in buffers.enumerated() {
                    guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    data[frame] = v * (i == 0 ? gl : gr)
                }
            }
            return noErr
        }
    }

    func stop() {
        guard isPlaying else { return }
        engine.stop()
        if let source { engine.detach(source) }
        source = nil
        isPlaying = false
    }

    func startSweep(from: Double, to: Double, duration: Double) {
        params.sweepStart = params.time
        params.sweep = (from, to, duration)
    }

    func stopSweep() { params.sweep = nil }
}

/// Level math for the sound meter.
public enum LevelMath {
    /// RMS of samples.
    public static func rms(_ samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// dB full scale; -160 for silence.
    public static func dbfs(_ rms: Float) -> Double {
        rms > 0 ? max(20 * log10(Double(rms)), -160) : -160
    }

    /// Energy average of dB values (Leq).
    public static func leq(_ dbs: [Double]) -> Double {
        guard !dbs.isEmpty else { return 0 }
        let mean = dbs.reduce(0) { $0 + pow(10, $1 / 10) } / Double(dbs.count)
        return 10 * log10(mean)
    }
}
