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

    func testOpenAICompatibleChatAndStreamingRequestsUseTheOptionsTimeout() throws {
        let client = OpenAICompatibleClient(providerType: .lmStudio, host: "localhost", port: 1234)
        let chat = try client.chatCompletionRequest(messages: [.system("s"), .user("p")], model: "m",
                                                    options: .structuredOutput)
        XCTAssertEqual(chat.timeoutInterval, 600)
        let chatBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(chat.httpBody)) as? [String: Any])
        XCTAssertEqual(chatBody["stream"] as? Bool, false)
        XCTAssertEqual((chatBody["messages"] as? [[String: String]])?.map { $0["role"] }, ["system", "user"])

        let stream = try client.chatCompletionRequest(prompt: "p", model: "m", options: .structuredOutput, stream: true)
        XCTAssertEqual(stream.timeoutInterval, 600)
        let streamBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(stream.httpBody)) as? [String: Any])
        XCTAssertEqual(streamBody["stream"] as? Bool, true)
    }

    func testOllamaRequestUsesTheOptionsTimeout() throws {
        let client = OllamaClient(host: "localhost", port: 11434)
        let long = try client.chatRequest(messages: [.user("p")], model: nil, options: .structuredOutput)
        XCTAssertEqual(long.timeoutInterval, 600)
        let short = try client.chatRequest(messages: [.user("p")], model: nil, options: .default)
        XCTAssertEqual(short.timeoutInterval, 120)
        XCTAssertGreaterThan(client.session.configuration.timeoutIntervalForResource, 600)
    }

    @MainActor
    func testImportWaitingTextAppearsAfterTenSecondsWithMinutes() {
        XCTAssertNil(StoryImportViewModel.waitingText(elapsed: 9.9))
        XCTAssertEqual(StoryImportViewModel.waitingText(elapsed: 10)?.hasPrefix("Waiting for the model: 10 s."), true)
        XCTAssertEqual(StoryImportViewModel.waitingText(elapsed: 134)?.hasPrefix("Waiting for the model: 2 min 14 s."), true)
        XCTAssertEqual(StoryImportViewModel.waitingText(elapsed: 605)?.hasPrefix("Waiting for the model: 10 min 05 s."), true)
    }

    @MainActor
    func testImportWaitClockRestartsOnEachStepAndRerun() {
        let vm = StoryImportViewModel(llmFactory: { fatalError("unused") })
        XCTAssertNil(vm.stepStartedAt)
        vm.phase = .running(done: 0, total: 3)
        let first = try? XCTUnwrap(vm.stepStartedAt)
        XCTAssertNotNil(first)
        Thread.sleep(forTimeInterval: 0.01)
        vm.phase = .running(done: 1, total: 3)
        XCTAssertGreaterThan(vm.stepStartedAt!, first!)
        let afterSteps = vm.stepStartedAt!
        Thread.sleep(forTimeInterval: 0.01)
        vm.phase = .failed("x")
        XCTAssertEqual(vm.stepStartedAt, afterSteps, "only a new request restarts the clock")
        vm.rerunningChapterID = UUID()
        XCTAssertGreaterThan(vm.stepStartedAt!, afterSteps)
    }
}
