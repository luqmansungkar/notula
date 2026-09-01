import Foundation

/// Which failures are worth trying again, and how long to wait before doing so.
///
/// The distinction that matters is *transient* versus *settled*. A 429, a 503 or
/// a dropped connection means the identical request would probably succeed a
/// moment later. A 401, a missing API key or a rejected model name means it
/// never will, and retrying those only delays telling the user the one thing
/// they can actually act on.
enum RetryPolicy {
    /// Total attempts, including the first. Three is enough to ride out a rate
    /// limit or a flaky connection without leaving the user staring at a
    /// spinner for a minute when the endpoint is genuinely down.
    static let attempts = 3

    /// Waits before the second and third attempts.
    static let backoff: [Duration] = [.seconds(2), .seconds(6)]

    /// True when the same call, made again, has a real chance of succeeding.
    static func isTransient(_ error: Error) -> Bool {
        if error is CancellationError { return false }

        if let llm = error as? LLMError {
            switch llm {
            case let .http(code, _):
                // 408/425/429 and anything 5xx are the server saying "not now"
                // rather than "not ever".
                return code == 408 || code == 425 || code == 429 || (500..<600).contains(code)
            case .malformedResponse:
                // A stream cut off mid-flight surfaces as unparseable output.
                return true
            case .missingAPIKey:
                return false
            }
        }

        if let url = error as? URLError {
            switch url.code {
            case .timedOut, .networkConnectionLost, .notConnectedToInternet,
                 .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                 .resourceUnavailable, .secureConnectionFailed,
                 .internationalRoamingOff, .dataNotAllowed, .callIsActive:
                return true
            default:
                // Including .cancelled and .userAuthenticationRequired: the
                // first is us stopping, the second needs the user.
                return false
            }
        }

        return false
    }

    /// Run `operation`, repeating it on transient failures.
    ///
    /// The isolation parameter keeps this running wherever the caller is, so a
    /// `@MainActor` closure stays on the main actor instead of being forced to
    /// be `Sendable`.
    static func run<T>(
        label: String,
        attempts: Int = attempts,
        backoff: [Duration] = backoff,
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> T
    ) async throws -> T {
        var lastError: Error?

        for attempt in 0..<max(attempts, 1) {
            if attempt > 0 {
                let wait = backoff[min(attempt - 1, backoff.count - 1)]
                try? await Task.sleep(for: wait)
                try Task.checkCancellation()
                DiagnosticLog.write(
                    "\(label): attempt \(attempt + 1) of \(attempts)", category: "retry")
            }

            do {
                return try await operation()
            } catch {
                guard isTransient(error), attempt + 1 < attempts else { throw error }
                lastError = error
                DiagnosticLog.write(
                    "\(label): transient failure — \(error.localizedDescription)", category: "retry")
            }
        }

        // Unreachable while `attempts >= 1`, since the final attempt rethrows.
        throw lastError ?? CancellationError()
    }
}
