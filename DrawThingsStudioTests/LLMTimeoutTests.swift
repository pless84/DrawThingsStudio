import XCTest
@testable import DrawThingsStudio

final class LLMTimeoutTests: XCTestCase {
    func testStructuredOutputWaitsTenMinutesAndOthersTwo() {
        XCTAssertEqual(LLMGenerationOptions.structuredOutput.timeout, 600)
        XCTAssertEqual(LLMGenerationOptions.default.timeout, 120)
        XCTAssertEqual(LLMGenerationOptions.creative.timeout, 120)
        XCTAssertGreaterThan(LLMGenerationOptions.maxRequestDuration, LLMGenerationOptions.structuredOutput.timeout)
    }

    func testOpenAICompatibleRequestUsesTheOptionsTimeout() throws {
        let client = OpenAICompatibleClient(providerType: .lmStudio, host: "localhost", port: 1234)
        let long = try client.chatCompletionRequest(prompt: "p", model: "m", options: .structuredOutput)
        XCTAssertEqual(long.timeoutInterval, 600)
        let short = try client.chatCompletionRequest(prompt: "p", model: "m", options: .default)
        XCTAssertEqual(short.timeoutInterval, 120)
        XCTAssertGreaterThan(client.session.configuration.timeoutIntervalForResource, 600,
                             "the session's total limit must not cut a long reply short")
    }

    func testOllamaRequestUsesTheOptionsTimeout() throws {
        let client = OllamaClient(host: "localhost", port: 11434)
        let long = try client.chatRequest(messages: [.user("p")], model: nil, options: .structuredOutput)
        XCTAssertEqual(long.timeoutInterval, 600)
        let short = try client.chatRequest(messages: [.user("p")], model: nil, options: .default)
        XCTAssertEqual(short.timeoutInterval, 120)
        XCTAssertGreaterThan(client.session.configuration.timeoutIntervalForResource, 600)
    }
}
