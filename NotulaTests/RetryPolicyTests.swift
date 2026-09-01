import Foundation
import Testing
@testable import Notula

/// The point of the policy is knowing when *not* to retry. Repeating a call
/// that returned 401 wastes the user's time and hides the one message that
/// would have told them to fix their API key.
struct RetryPolicyTests {
    @Test("Server-side and network failures are retried")
    func transientFailures() {
        #expect(RetryPolicy.isTransient(LLMError.http(429, "rate limited")))
        #expect(RetryPolicy.isTransient(LLMError.http(500, "")))
        #expect(RetryPolicy.isTransient(LLMError.http(503, "")))
        #expect(RetryPolicy.isTransient(LLMError.http(408, "")))
        #expect(RetryPolicy.isTransient(LLMError.malformedResponse))
        #expect(RetryPolicy.isTransient(URLError(.timedOut)))
        #expect(RetryPolicy.isTransient(URLError(.networkConnectionLost)))
        #expect(RetryPolicy.isTransient(URLError(.notConnectedToInternet)))
    }

    @Test("Failures the user has to fix are not retried")
    func settledFailures() {
        #expect(!RetryPolicy.isTransient(LLMError.http(401, "invalid key")))
        #expect(!RetryPolicy.isTransient(LLMError.http(402, "insufficient credits")))
        #expect(!RetryPolicy.isTransient(LLMError.http(404, "no such model")))
        #expect(!RetryPolicy.isTransient(LLMError.missingAPIKey("openrouter")))
        #expect(!RetryPolicy.isTransient(URLError(.cancelled)))
        #expect(!RetryPolicy.isTransient(CancellationError()))
    }

    @MainActor
    @Test("A transient failure is retried until it succeeds")
    func retriesUntilSuccess() async throws {
        var calls = 0
        let value = try await RetryPolicy.run(label: "test", backoff: [.zero, .zero]) {
            calls += 1
            if calls < 3 { throw LLMError.http(503, "") }
            return "done"
        }
        #expect(value == "done")
        #expect(calls == 3)
    }

    @MainActor
    @Test("A settled failure is thrown on the first attempt")
    func doesNotRetrySettledFailures() async {
        var calls = 0
        await #expect(throws: LLMError.self) {
            try await RetryPolicy.run(label: "test", backoff: [.zero, .zero]) {
                calls += 1
                throw LLMError.http(401, "invalid key")
            }
        }
        #expect(calls == 1)
    }

    @MainActor
    @Test("Retrying stops after the configured number of attempts")
    func givesUpEventually() async {
        var calls = 0
        await #expect(throws: LLMError.self) {
            try await RetryPolicy.run(label: "test", attempts: 3, backoff: [.zero, .zero]) {
                calls += 1
                throw LLMError.http(503, "")
            }
        }
        #expect(calls == 3)
    }
}
