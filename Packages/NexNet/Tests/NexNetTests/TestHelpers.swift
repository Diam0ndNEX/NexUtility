import Testing

/// Plain do/catch checks for "this throws E" (keeps the test macros simple).
func expectThrows<E: Error>(_ type: E.Type, _ what: String = "", _ body: () throws -> Void) {
    do { try body(); Issue.record("expected \(E.self) \(what)") } catch is E {} catch { Issue.record("expected \(E.self), got \(error) \(what)") }
}

func expectThrowsAsync<E: Error>(_ type: E.Type, _ what: String = "", _ body: () async throws -> Void) async {
    do { try await body(); Issue.record("expected \(E.self) \(what)") } catch is E {} catch { Issue.record("expected \(E.self), got \(error) \(what)") }
}
