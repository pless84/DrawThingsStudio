import XCTest
@testable import DrawThingsStudio

/// Serves LM Studio replies in-process and records the model each chat request names.
private final class LMStudioStub: URLProtocol {
    struct State {
        var modelsJSON = Data()
        var sentModels: [String] = []
        /// Every request, in order: "load <model>" or "chat <model>".
        var calls: [String] = []
        var loadFails = false
        var loadDelay: TimeInterval = 0
        /// LM Studio's just-in-time loading: `/v1/models` then lists every model, not only loaded ones.
        var jitOn = false
    }
    private static let lock = NSLock()
    private static var _state = State()
    static var state: State {
        get { lock.lock(); defer { lock.unlock() }; return _state }
        set { lock.lock(); _state = newValue; lock.unlock() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path ?? ""
        var body = Data()
        var stream = false
        if path.hasSuffix("/chat/completions") {
            let sent = Self.bodyJSON(of: request)
            stream = sent["stream"] as? Bool ?? false
            Self.state.sentModels.append(sent["model"] as? String ?? "<none>")
            Self.state.calls.append("chat \(sent["model"] as? String ?? "<none>")")
            let message = #"{"choices":[{"index":0,"message":{"role":"assistant","content":"ok"}}]}"#
            let chunk = #"data: {"choices":[{"index":0,"delta":{"content":"ok"}}]}"# + "\n\ndata: [DONE]\n\n"
            body = Data((stream ? chunk : message).utf8)
        } else if path == "/api/v0/models" {
            body = Self.state.modelsJSON
        } else if path == "/v1/models" {
            let all = ((try? JSONSerialization.jsonObject(with: Self.state.modelsJSON)) as? [String: Any])?["data"]
                as? [[String: Any]] ?? []
            let listed = all.filter { Self.state.jitOn || ($0["state"] as? String) == "loaded" }
                .map { ["id": $0["id"] as? String ?? "", "object": "model"] }
            body = (try? JSONSerialization.data(withJSONObject: ["object": "list", "data": listed])) ?? Data()
        } else if path == "/api/v1/models/load" {
            let model = Self.bodyJSON(of: request)["model"] as? String ?? "<none>"
            Self.state.calls.append("load \(model)")
            if Self.state.loadDelay > 0 { Thread.sleep(forTimeInterval: Self.state.loadDelay) }
            if Self.state.loadFails {
                let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(#"{"error":"Model not found"}"#.utf8))
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            // Loaded from now on.
            Self.state.modelsJSON = modelsJSON([(model, "llm", "loaded")])
            body = Data(#"{"type":"llm","instance_id":"\#(model)","status":"loaded"}"#.utf8)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": stream ? "text/event-stream" : "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func bodyJSON(of request: URLRequest) -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}

/// A trimmed `/api/v0/models` reply as LM Studio 0.3 sends it.
private func modelsJSON(_ models: [(id: String, type: String, state: String)]) -> Data {
    let entries = models.map {
        #"{"id":"\#($0.id)","object":"model","type":"\#($0.type)","publisher":"x","arch":"mistral","state":"\#($0.state)","max_context_length":32768}"#
    }
    return Data(#"{"object":"list","data":[\#(entries.joined(separator: ","))]}"#.utf8)
}

final class LLMModelWiringTests: XCTestCase {

    private func makeClient(model: String = OpenAICompatibleClient.automaticModel,
                            loaded: [(id: String, type: String, state: String)]) -> OpenAICompatibleClient {
        LMStudioStub.state = .init(modelsJSON: modelsJSON(loaded))
        return OpenAICompatibleClient(providerType: .lmStudio, host: "localhost", port: 1234,
                                      defaultModel: model, protocolClasses: [LMStudioStub.self])
    }

    private let oneLoaded: [(id: String, type: String, state: String)] = [
        ("cydonia", "llm", "loaded"), ("qwen3", "llm", "not-loaded"), ("nomic-embed", "embeddings", "loaded")
    ]

    // MARK: Reading LM Studio's list

    func testLoadedModelsReadsStateAndType() {
        let data = modelsJSON([("cydonia", "llm", "loaded"), ("cydonia:2", "llm", "loaded"),
                               ("qwen-vl", "vlm", "loaded"), ("qwen3", "llm", "not-loaded"),
                               ("nomic-embed", "embeddings", "loaded")])
        XCTAssertEqual(OpenAICompatibleClient.loadedModels(in: data, types: ["llm", "vlm"]),
                       ["cydonia", "cydonia:2", "qwen-vl"])
        XCTAssertEqual(OpenAICompatibleClient.loadedModels(in: data, types: ["vlm"]), ["qwen-vl"])
        XCTAssertNil(OpenAICompatibleClient.loadedModels(in: Data("<html>".utf8), types: ["llm"]))
    }

    // MARK: Every request path sends the resolved model

    func testAutomaticRequestsNameTheLoadedModel() async throws {
        let client = makeClient(loaded: oneLoaded)
        _ = try await client.generateText(prompt: "p", model: client.defaultModel, options: .default)
        _ = try await client.generateTextStreaming(prompt: "p", model: client.defaultModel, options: .default) { _ in }
        _ = try await client.chat(messages: [.user("p")])
        _ = try await client.describeImage(Data([1]), systemPrompt: "s", userMessage: "u", model: client.defaultModel)
        XCTAssertEqual(LMStudioStub.state.sentModels, ["cydonia", "cydonia", "cydonia", "cydonia"])
    }

    func testAChosenModelIsSentAsIs() async throws {
        let client = makeClient(model: "qwen3", loaded: oneLoaded)
        _ = try await client.generateText(prompt: "p", model: client.defaultModel, options: .default)
        XCTAssertEqual(LMStudioStub.state.sentModels, ["qwen3"])
    }

    func testSeveralLoadedModelsStopBeforeSending() async {
        let client = makeClient(loaded: [("cydonia", "llm", "loaded"), ("cydonia:2", "llm", "loaded")])
        do {
            _ = try await client.generateText(prompt: "p", model: client.defaultModel, options: .default)
            XCTFail("expected an error asking for a model")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("cydonia, cydonia:2"), error.localizedDescription)
        }
        XCTAssertEqual(LMStudioStub.state.sentModels, [])
    }

    // MARK: Image descriptions

    func testDescribeImagePrefersALoadedVisionModel() async {
        let client = makeClient(model: "cydonia", loaded: [("cydonia", "llm", "loaded"), ("qwen-vl", "vlm", "loaded")])
        let model = await client.defaultVisionModel()
        XCTAssertEqual(model, "qwen-vl")
    }

    func testDescribeImageFallsBackToTheDefaultModel() async {
        let client = makeClient(model: "cydonia", loaded: [("cydonia", "llm", "loaded")])
        let model = await client.defaultVisionModel()
        XCTAssertEqual(model, "cydonia")
    }

    // MARK: AI Generate's first selection

    func testAIGenerateStartsOnTheSettingsModelWhenListed() {
        XCTAssertEqual(AIGenerationViewModel.initialModel(configured: "qwen3", available: ["cydonia", "qwen3"],
                                                          loaded: ["cydonia"]), "qwen3")
    }

    func testAIGenerateOtherwiseStartsOnALoadedLanguageModel() {
        XCTAssertEqual(AIGenerationViewModel.initialModel(configured: "", available: ["a-embed", "b", "c"],
                                                          loaded: ["c"]), "c")
        XCTAssertEqual(AIGenerationViewModel.initialModel(configured: "gone", available: ["a-embed", "b"],
                                                          loaded: []), "b")
        XCTAssertEqual(AIGenerationViewModel.initialModel(configured: "", available: [], loaded: []),
                       OpenAICompatibleClient.automaticModel)
    }

    // MARK: Loading a chosen model

    private let nothingLoaded: [(id: String, type: String, state: String)] = [
        ("cydonia", "llm", "not-loaded"), ("qwen3", "llm", "not-loaded")
    ]

    func testAChosenModelThatIsNotLoadedIsLoadedFirst() async throws {
        let client = makeClient(model: "qwen3", loaded: nothingLoaded)
        _ = try await client.generateText(prompt: "p", model: client.defaultModel, options: .default)
        _ = try await client.generateText(prompt: "p", model: client.defaultModel, options: .default)
        XCTAssertEqual(LMStudioStub.state.calls, ["load qwen3", "chat qwen3", "chat qwen3"])
    }

    func testALoadedInstanceIsNotLoadedAgain() async throws {
        let client = makeClient(model: "cydonia", loaded: [("cydonia:2", "llm", "loaded")])
        _ = try await client.chat(messages: [.user("p")])
        XCTAssertEqual(LMStudioStub.state.calls, ["chat cydonia"])
    }

    func testRequestsAtTheSameTimeShareOneLoad() async throws {
        let client = makeClient(model: "qwen3", loaded: nothingLoaded)
        LMStudioStub.state.loadDelay = 0.3
        async let a = client.generateText(prompt: "p", model: client.defaultModel, options: .default)
        async let b = client.generateText(prompt: "p", model: client.defaultModel, options: .default)
        _ = try await (a, b)
        XCTAssertEqual(LMStudioStub.state.calls.filter { $0.hasPrefix("load") }, ["load qwen3"])
        XCTAssertEqual(LMStudioStub.state.calls.filter { $0.hasPrefix("chat") }.count, 2)
    }

    func testAFailedLoadSaysSoAndSendsNothing() async {
        let client = makeClient(model: "qwen3", loaded: nothingLoaded)
        LMStudioStub.state.loadFails = true
        do {
            _ = try await client.generateText(prompt: "p", model: client.defaultModel, options: .default)
            XCTFail("expected the load error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("could not load qwen3"), error.localizedDescription)
        }
        XCTAssertEqual(LMStudioStub.state.calls, ["load qwen3"])
    }

    func testAutomaticWithNothingLoadedLoadsNothingAndAsks() async {
        let client = makeClient(loaded: nothingLoaded)
        do {
            _ = try await client.generateText(prompt: "p", model: client.defaultModel, options: .default)
            XCTFail("expected an error asking for a model")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("No model is loaded"), error.localizedDescription)
        }
        XCTAssertEqual(LMStudioStub.state.calls, [])
    }

    // MARK: Just-in-time loading and cancelling

    func testWithJITOnLMStudioLoadsTheModelItself() async throws {
        let client = makeClient(model: "qwen3", loaded: nothingLoaded)
        LMStudioStub.state.jitOn = true
        _ = try await client.generateText(prompt: "p", model: client.defaultModel, options: .default)
        XCTAssertEqual(LMStudioStub.state.calls, ["chat qwen3"])
    }

    func testCancellingStopsWaitingForALoadButTheLoadIsShared() async throws {
        let client = makeClient(model: "qwen3", loaded: nothingLoaded)
        LMStudioStub.state.loadDelay = 1.5
        let started = Date()
        let first = Task { try await client.generateText(prompt: "p", model: client.defaultModel, options: .default) }
        try await Task.sleep(for: .milliseconds(300))
        first.cancel()
        do {
            _ = try await first.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0, "cancel must not wait for the load")
        // A new request joins the load still running instead of starting another.
        _ = try await client.generateText(prompt: "p", model: client.defaultModel, options: .default)
        XCTAssertEqual(LMStudioStub.state.calls, ["load qwen3", "chat qwen3"])
    }
}
