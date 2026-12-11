import Foundation
import Metal
import os

/// Throttling math, pure for tests: compares the end of a run with its start.
public enum ThrottleMath {
    /// Average of the first `window` samples (after skipping `warmup`) as the baseline.
    public static func baseline(_ scores: [Double], warmup: Int = 2, window: Int = 10) -> Double {
        let s = Array(scores.dropFirst(warmup).prefix(window))
        return s.isEmpty ? (scores.first ?? 0) : s.reduce(0, +) / Double(s.count)
    }

    /// Last `window` samples' average divided by the baseline (1 = no throttling).
    public static func retained(_ scores: [Double], window: Int = 10) -> Double? {
        guard scores.count >= 6 else { return nil }
        let base = baseline(scores)
        guard base > 0 else { return nil }
        let tail = scores.suffix(window)
        return (tail.reduce(0, +) / Double(tail.count)) / base
    }
}

/// Burns CPU on every core and/or GPU with Metal compute, counting work units per second.
final class StressEngine: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: (cpu: 0.0, gpu: 0.0, stop: false))
    private var threads: [Thread] = []
    private var gpuThread: Thread?
    private(set) var gpuName: String?
    private(set) var gpuError: String?

    var isStopped: Bool { lock.withLock { $0.stop } }

    /// Work done since the last call (resets counters).
    func takeCounts() -> (cpu: Double, gpu: Double) {
        lock.withLock { s in
            let out = (s.cpu, s.gpu)
            s.cpu = 0; s.gpu = 0
            return out
        }
    }

    func start(cpu: Bool, gpu: Bool) {
        lock.withLock { $0 = (0, 0, false) }
        if cpu {
            for i in 0..<ProcessInfo.processInfo.activeProcessorCount {
                let t = Thread { [weak self] in self?.cpuLoop(seed: Double(i + 1)) }
                t.qualityOfService = .userInitiated
                t.name = "nex.stress.cpu.\(i)"
                t.start()
                threads.append(t)
            }
        }
        if gpu {
            let t = Thread { [weak self] in self?.gpuLoop() }
            t.qualityOfService = .userInitiated
            t.name = "nex.stress.gpu"
            t.start()
            gpuThread = t
        }
    }

    func stop() {
        lock.withLock { $0.stop = true }
        threads.removeAll()
        gpuThread = nil
    }

    private func cpuLoop(seed: Double) {
        var x = seed
        while true {
            // ~4 million floating point operations per unit.
            for _ in 0..<1_000_000 {
                x = x * 1.000_000_1 + 0.000_000_1
                x = x.squareRoot() * x.squareRoot()
            }
            let stop = lock.withLock { s -> Bool in s.cpu += 1; return s.stop }
            if stop { break }
        }
        if x == .infinity { print(x) }   // keeps the optimizer from removing the loop
    }

    static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void burn(device float *out [[buffer(0)]], uint id [[thread_position_in_grid]]) {
        float x = float(id) * 0.0001;
        for (int i = 0; i < 1024; i++) {
            x = fma(x, 1.0000001, 0.0000001);
            x = sin(x) * cos(x) + x;
        }
        out[id] = x;
    }
    """

    private func gpuLoop() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            gpuError = "Metal isn't available."
            return
        }
        gpuName = device.name
        do {
            let library = try device.makeLibrary(source: Self.kernelSource, options: nil)
            guard let fn = library.makeFunction(name: "burn") else { gpuError = "Shader missing."; return }
            let pipeline = try device.makeComputePipelineState(function: fn)
            let count = 1 << 20
            guard let buffer = device.makeBuffer(length: count * MemoryLayout<Float>.size, options: .storageModePrivate) else { return }
            let width = pipeline.threadExecutionWidth
            let group = MTLSize(width: min(pipeline.maxTotalThreadsPerThreadgroup, width * 8), height: 1, depth: 1)
            while !isStopped {
                guard let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { break }
                enc.setComputePipelineState(pipeline)
                enc.setBuffer(buffer, offset: 0, index: 0)
                enc.dispatchThreads(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: group)
                enc.endEncoding()
                cb.commit()
                cb.waitUntilCompleted()
                if cb.status == .error { gpuError = cb.error?.localizedDescription ?? "GPU error"; break }
                lock.withLock { $0.gpu += 1 }
            }
        } catch {
            gpuError = "Couldn't build the GPU test: \(error.localizedDescription)"
        }
    }
}
