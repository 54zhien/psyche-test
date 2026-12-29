import XCTest
@testable import Psyche

/// Exercise the provider's HTTP mapper and the current same-provider retry
/// policy. The offline stream loop tests in scripts/tests/test_provider_retry.py
/// also verify exhaustion, cancellation and an explicit provider switch.
final class Fallback503BudgetTests: XCTestCase {
    private let provider = OpenAIProvider(apiKey: "no-network")

    func testServiceUnavailableKeepsItsStatusAndMessage() {
        let body = #"{"error":{"message":"no_available_workers"}}"#
        let error = provider.mapHTTPError(statusCode: 503, body: body)
        XCTAssertTrue(error.isRetryable)
        XCTAssertFalse(error.isNetworkError)
        XCTAssertEqual(error.httpStatusCode, 503)
        XCTAssertEqual(error.errorDescription, "Service temporarily unavailable: HTTP 503: \(body)")
    }

    func testStatusClassificationUsesTheResponseAndBoundsTheBody() {
        let body = String(repeating: "上游繁忙🧑🏽‍💻", count: 100)
        for code in [500, 502, 503, 504, 529] {
            let error = provider.mapHTTPError(statusCode: code, body: body)
            XCTAssertEqual(error.httpStatusCode, code)
            XCTAssertTrue(error.isRetryable)
            XCTAssertEqual(error.errorDescription, "Service temporarily unavailable: HTTP \(code): \(body.prefix(200))")
        }
        for code in [400, 401, 403, 404, 422, 429, 501, 505] {
            let error = provider.mapHTTPError(statusCode: code, body: "upstream returned 503")
            XCTAssertFalse(error.isRetryable, "HTTP \(code) must not enter the transient-error countdown")
            XCTAssertNil(error.httpStatusCode)
        }
    }

    func testRateLimitAndAuthenticationAreDistinctTerminalErrors() {
        guard case .rateLimited = provider.mapHTTPError(statusCode: 429, body: "slow down") else {
            return XCTFail("429 must map to rateLimited")
        }
        for code in [401, 403] {
            guard case .invalidAPIKey(let detail) = provider.mapHTTPError(statusCode: code, body: "auth") else {
                return XCTFail("authentication error lost for \(code)")
            }
            XCTAssertTrue(detail.contains("HTTP \(code)"))
        }
    }

    func testTransportFailureCanRetryWithoutAnHTTPStatus() {
        let offline = provider.mapError(URLError(.notConnectedToInternet))
        XCTAssertTrue(offline.isNetworkError)
        XCTAssertTrue(offline.isRetryable)
        XCTAssertNil(offline.httpStatusCode)
        for message in ["No response from the server for 120s", "Empty response after 5030 tokens"] {
            let error = Psyche.LLMError.transientError(message: message)
            XCTAssertNil(error.httpStatusCode)
            XCTAssertTrue(error.isRetryable)
        }
    }

    func testStoppingDoesNotBecomeANetworkRetry() {
        for reason in [CancellationError() as Error, URLError(.cancelled)] {
            let error = provider.mapError(reason)
            guard case .cancelled = error else { return XCTFail("cancellation lost in mapping") }
            XCTAssertFalse(error.isRetryable)
            XCTAssertFalse(error.isNetworkError)
        }
    }

    func testDefaultRetryBudget() {
        XCTAssertEqual(AIChatViewModel.retryDelays, [3, 5, 10, 15, 30])
        XCTAssertEqual(AIChatViewModel.retryDelays.reduce(0, +), 63)
    }
}
