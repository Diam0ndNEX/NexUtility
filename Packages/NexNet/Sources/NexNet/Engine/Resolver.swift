import Foundation
import Darwin

public struct NetError: LocalizedError, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }

    public static let timeout = NetError("Timed out.")
    public static func posix(_ code: Int32, _ what: String) -> NetError {
        NetError("\(what): \(String(cString: strerror(code)))")
    }
}

/// Host name resolution with the system resolver (getaddrinfo), off the main thread.
public enum HostResolver {
    public enum Preference: String, CaseIterable, Codable, Sendable, Identifiable {
        case any, v4, v6
        public var id: String { rawValue }
        public var title: String { switch self { case .any: "Auto"; case .v4: "IPv4"; case .v6: "IPv6" } }
    }

    /// Cleans what people type or paste: "https://example.com/path" → "example.com", "[::1]:80" → "::1".
    public static func cleanHost(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: s), let scheme = url.scheme, ["http", "https", "ftp", "ws", "wss"].contains(scheme.lowercased()), let h = url.host {
            return h.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        }
        if s.hasPrefix("["), let end = s.firstIndex(of: "]") { return String(s[s.index(after: s.startIndex)..<end]) }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        // host:port (only one colon, so not IPv6)
        if s.filter({ $0 == ":" }).count == 1, let c = s.firstIndex(of: ":") { s = String(s[..<c]) }
        if s.hasSuffix(".") && s.count > 1 { s.removeLast() }
        return s
    }

    /// Resolves a host name or literal address. Literal addresses return at once.
    public static func resolve(_ host: String, prefer: Preference = .any) async throws -> [IPAddress] {
        let h = cleanHost(host)
        guard !h.isEmpty else { throw NetError("Enter a host name or IP address.") }
        if let ip = IPAddress(h) {
            if prefer == .v4 && ip.family == .v6 || prefer == .v6 && ip.family == .v4 {
                throw NetError("\(h) is an \(ip.family.rawValue) address.")
            }
            return [ip]
        }
        let result: [IPAddress] = try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_family = prefer == .v4 ? AF_INET : prefer == .v6 ? AF_INET6 : AF_UNSPEC
                hints.ai_socktype = SOCK_STREAM
                hints.ai_flags = AI_ADDRCONFIG
                var res: UnsafeMutablePointer<addrinfo>?
                let rc = getaddrinfo(h, nil, &hints, &res)
                guard rc == 0, let first = res else {
                    let msg = rc == EAI_NONAME ? "Couldn't find \(h). Check the spelling or your connection."
                        : "Couldn't resolve \(h): \(String(cString: gai_strerror(rc)))"
                    cont.resume(throwing: NetError(msg)); return
                }
                defer { freeaddrinfo(first) }
                var out: [IPAddress] = []
                var p: UnsafeMutablePointer<addrinfo>? = first
                while let ai = p {
                    if let sa = ai.pointee.ai_addr, let ip = IPAddress(sockaddr: sa), !out.contains(ip) { out.append(ip) }
                    p = ai.pointee.ai_next
                }
                cont.resume(returning: out)
            }
        }
        guard !result.isEmpty else { throw NetError("\(h) has no \(prefer == .any ? "" : prefer.title + " ")address.") }
        return result
    }

    /// First address, IPv4 preferred for `.any` unless the host only has IPv6 (Happy Eyeballs style is overkill here).
    public static func resolveOne(_ host: String, prefer: Preference = .any) async throws -> IPAddress {
        let all = try await resolve(host, prefer: prefer)
        if prefer == .any, let v6 = all.first(where: { $0.family == .v6 }), all.first?.family == .v6 { return v6 }
        return all.first(where: { $0.family == .v4 }) ?? all[0]
    }

    /// Reverse DNS name (PTR) via getnameinfo; nil when there is none.
    public static func reverse(_ ip: IPAddress, timeout: TimeInterval = 2) async -> String? {
        await withTimeout(timeout, fallback: nil) {
            await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let rc = ip.withSockAddr { sa, len in getnameinfo(sa, len, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD) }
                    cont.resume(returning: rc == 0 ? String(cString: host) : nil)
                }
            }
        }
    }
}

/// Resumes a continuation only once (first of: result, timeout, cancel).
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Error>?
    init(_ c: CheckedContinuation<T, Error>) { cont = c }
    func resume(_ r: Result<T, Error>) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(with: r)
    }
}

/// Runs `work` but gives up after `seconds` and returns `fallback`. Work that can't be cancelled
/// (getaddrinfo) keeps running in the background but no longer holds the caller.
public func withTimeout<T: Sendable>(_ seconds: TimeInterval, fallback: T, _ work: @escaping @Sendable () async -> T) async -> T {
    (try? await withThrowingTimeout(seconds) { await work() }) ?? fallback
}

/// Throwing variant: throws NetError.timeout when the deadline passes first, CancellationError when cancelled.
public func withThrowingTimeout<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let box = TaskBox()
    defer { box.cancelAll() }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
            let once = ResumeOnce(cont)
            box.onCancel = { once.resume(.failure(CancellationError())) }
            box.add(Task {
                do { once.resume(.success(try await work())) } catch { once.resume(.failure(error)) }
            })
            box.add(Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                if !Task.isCancelled { once.resume(.failure(NetError.timeout)) }
            })
        }
    } onCancel: {
        box.cancelAll()
    }
}

/// Holds tasks so a @Sendable cancel handler can cancel them.
final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Task<Void, Never>] = []
    private var cancelled = false
    var onCancel: (() -> Void)?
    func add(_ t: Task<Void, Never>) {
        lock.lock(); let c = cancelled; if !c { tasks.append(t) }; lock.unlock()
        if c { t.cancel() }
    }
    func cancelAll() {
        lock.lock(); cancelled = true; let ts = tasks; tasks = []; let oc = onCancel; onCancel = nil; lock.unlock()
        ts.forEach { $0.cancel() }
        oc?()
    }
}
