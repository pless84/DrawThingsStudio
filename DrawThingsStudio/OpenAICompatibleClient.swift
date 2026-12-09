//
//  OpenAICompatibleClient.swift
//  DrawThingsStudio
//
//  HTTP client for OpenAI-compatible APIs (LM Studio, Jan, etc.)
//

import Foundation
import Combine
import OSLog

/// Client for OpenAI-compatible HTTP APIs (LM Studio, Jan, etc.)
@MainActor
final class OpenAICompatibleClient: LLMProvider, ObservableObject {

    // MARK: - Properties

    private let logger = Logger(subsystem: "com.drawthingsstudio", category: "openai-compat")

    @Published var connectionStatus: LLMConnectionStatus = .disconnected
    @Published var availableModels: [LLMModel] = []

    var host: String
    var port: Int
    var defaultModel: String
    var apiKey: String?
    let providerType: LLMProviderType

    private var baseURL: URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port
        components.path = "/v1"
        return components.url
    }

    private func validatedBaseURL() throws -> URL {
        guard let baseURL else {
            throw LLMError.invalidConfiguration("Invalid \(providerType.displayName) address (\(host):\(port))")
        }
        return baseURL
    }

    /// Model name that leaves the choice to the server (LM Studio: the one loaded model).
    static let automaticModel = "default"

    /// Internal (not private) so unit tests can check its limits.
    let session: URLSession

    // MARK: - LLMProvider Protocol

    var providerName: String {
        providerType.displayName
    }

    // MARK: - Initialization

    init(
        providerType: LLMProviderType = .lmStudio,
        host: String = "localhost",
        port: Int? = nil,
        defaultModel: String = "default",
        apiKey: String? = nil,
        protocolClasses: [AnyClass]? = nil
    ) {
        self.providerType = providerType
        self.host = host
        self.port = port ?? providerType.defaultPort
        self.defaultModel = defaultModel
        self.apiKey = apiKey

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = LLMGenerationOptions.standardTimeout
        // Generation requests set their own wait (`LLMGenerationOptions.timeout`); this caps the total.
        config.timeoutIntervalForResource = LLMGenerationOptions.maxRequestDuration
        // Tests serve replies from a URLProtocol stub (the sandboxed test host can't listen on a port).
        if let protocolClasses { config.protocolClasses = protocolClasses }
        self.session = URLSession(configuration: config)
    }

    /// Convenience initializer for LM Studio
    static func lmStudio(host: String = "localhost", port: Int = 1234) -> OpenAICompatibleClient {
        OpenAICompatibleClient(providerType: .lmStudio, host: host, port: port)
    }

    /// Convenience initializer for Jan
    static func jan(host: String = "localhost", port: Int = 1337, apiKey: String? = nil) -> OpenAICompatibleClient {
        OpenAICompatibleClient(providerType: .jan, host: host, port: port, apiKey: apiKey)
    }

    // MARK: - Request Helper

    /// Add authorization header if API key is set
    private func addAuthHeader(to request: inout URLRequest) {
        if let apiKey = apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
    }

    // MARK: - Connection Check

    func checkConnection() async -> Bool {
        connectionStatus = .connecting

        do {
            guard let baseURL else {
                connectionStatus = .error("Invalid host/port configuration")
                return false
            }

            let url = baseURL.appendingPathComponent("models")
            var request = URLRequest(url: url)
            addAuthHeader(to: &request)

            let (_, response) = try await session.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200 else {
                connectionStatus = .error("Invalid response")
                return false
            }

            connectionStatus = .connected
            logger.info("Connected to \(self.providerType.displayName) at \(self.host):\(self.port)")
            return true
        } catch {
            connectionStatus = .error(error.localizedDescription)
            logger.error("Failed to connect to \(self.providerType.displayName): \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - List Models

    func listModels() async throws -> [LLMModel] {
        let url = try validatedBaseURL().appendingPathComponent("models")
        var request = URLRequest(url: url)
        addAuthHeader(to: &request)

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200 else {
            throw LLMError.requestFailed("Failed to list models")
        }

        let result = try JSONDecoder().decode(OpenAIModelsResponse.self, from: data)

        let models = result.data.map { model in
            LLMModel(
                name: model.id,
                size: nil,
                modifiedAt: Date(timeIntervalSince1970: TimeInterval(model.created ?? 0)),
                digest: nil
            )
        }

        availableModels = models

        // Set default model if we have one and current default is "default"
        if defaultModel == "default", let firstModel = models.first {
            defaultModel = firstModel.name
        }

        return models
    }

    // MARK: - Model Choice

    /// The models of `types` LM Studio has loaded (`/api/v0/models`, state "loaded"); nil for other
    /// servers or when the list can't be read. "llm" = text, "vlm" = vision.
    func loadedModelIDs(types: Set<String> = ["llm", "vlm"]) async -> [String]? {
        guard providerType == .lmStudio, let base = baseURL,
              let url = URL(string: "/api/v0/models", relativeTo: base)?.absoluteURL else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        addAuthHeader(to: &request)
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return Self.loadedModels(in: data, types: types)
    }

    /// Reads LM Studio's `/api/v0/models` reply: ids of loaded models of `types`; nil if unreadable.
    static func loadedModels(in data: Data, types: Set<String>) -> [String]? {
        guard let list = try? JSONDecoder().decode(LMStudioModelList.self, from: data) else { return nil }
        return list.data.filter { $0.state == "loaded" && types.contains($0.type ?? "") }.map(\.id)
    }

    /// Model for image descriptions when the caller names none: a vision model LM Studio has
    /// loaded, else the default model (which may be text-only).
    func defaultVisionModel() async -> String {
        if let vision = await loadedModelIDs(types: ["vlm"])?.first { return vision }
        return defaultModel
    }

    /// The model to send. A chosen model is sent as is. For "automatic", LM Studio needs exactly one
    /// loaded model: with one it is named; with none or several the request would be refused, so
    /// this throws and asks for a choice. Without a readable list (`nil`) the server decides.
    static func chooseModel(requested: String, loaded: [String]?) throws -> String {
        guard requested == automaticModel, let loaded else { return requested }
        guard !loaded.isEmpty else {
            throw LLMError.invalidConfiguration(
                "No model is loaded in LM Studio. Choose one in Settings → LLM Provider → Model; "
                + "the app then loads it when needed.")
        }
        guard loaded.count == 1 else {
            throw LLMError.invalidConfiguration(
                "LM Studio has several models loaded (\(loaded.joined(separator: ", "))). "
                + "Choose one in Settings → LLM Provider → Model, or unload the others.")
        }
        return loaded[0]
    }

    /// The model to send; a chosen LM Studio model that isn't loaded is loaded first.
    func resolvedModel(_ requested: String) async throws -> String {
        guard requested != Self.automaticModel else {
            return try Self.chooseModel(requested: requested, loaded: await loadedModelIDs())
        }
        try await ensureLoaded(requested)
        return requested
    }

    /// True when `model` or one of its instances (`model:2`, …) is loaded.
    /// LM Studio names extra copies of a model `model:2`, `model:3`, …
    static func isLoaded(_ model: String, in loaded: [String]) -> Bool {
        loaded.contains { id in
            guard id != model else { return true }
            guard id.hasPrefix(model + ":") else { return false }
            let suffix = id.dropFirst(model.count + 1)
            return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
        }
    }

    /// With just-in-time loading on, LM Studio's `/v1/models` lists every downloaded model; with it
    /// off, only loaded ones. So a model that is listed there but not loaded means JIT is on.
    static func serverLoadsOnDemand(_ model: String, listed: [String]) -> Bool {
        listed.contains(model)
    }

    /// The ids `/v1/models` lists; nil when unreadable. (Unlike `listModels`, changes nothing.)
    func listedModelIDs() async -> [String]? {
        guard let url = try? validatedBaseURL().appendingPathComponent("models") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        addAuthHeader(to: &request)
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONDecoder().decode(OpenAIModelsResponse.self, from: data) else { return nil }
        return list.data.map(\.id)
    }

    /// Makes sure LM Studio will run `model`. If it isn't loaded and LM Studio loads models on
    /// demand (JIT), the request itself loads it: LM Studio then unloads it when idle and swaps out
    /// the model it loaded before. Only with JIT off is it loaded here. Does nothing for other
    /// servers or when LM Studio's lists can't be read (the request goes out and the server decides).
    func ensureLoaded(_ model: String) async throws {
        guard providerType == .lmStudio,
              let loaded = await loadedModelIDs(types: ["llm", "vlm", "embeddings"]),
              !Self.isLoaded(model, in: loaded),
              let listed = await listedModelIDs(),
              !Self.serverLoadsOnDemand(model, listed: listed) else { return }
        // One load per server and model at a time: a second request waits for the first load
        // instead of loading another copy.
        try await LMStudioModelLoads.shared.run(key: "\(host):\(port)|\(model)") { [self] in
            try await loadModel(model)
        }
    }

    /// `POST /api/v1/models/load`. A large model can take minutes to read from disk.
    func loadModel(_ model: String) async throws {
        guard let base = baseURL,
              let url = URL(string: "/api/v1/models/load", relativeTo: base)?.absoluteURL else {
            throw LLMError.invalidConfiguration("Invalid \(providerType.displayName) address (\(host):\(port))")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = LLMGenerationOptions.structuredOutput.timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        addAuthHeader(to: &request)
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model])
        logger.info("Loading \(model) in LM Studio")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let detail = String(data: data, encoding: .utf8) ?? "status \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            throw LLMError.requestFailed("LM Studio could not load \(model): \(detail)")
        }
    }

    // MARK: - Generate Text

    /// The `chat/completions` request; waits `options.timeout` for the reply
    /// (for a stream, for each piece of it).
    func chatCompletionRequest(
        messages: [ChatMessage],
        model: String,
        options: LLMGenerationOptions,
        stream: Bool = false
    ) throws -> URLRequest {
        let url = try validatedBaseURL().appendingPathComponent("chat/completions")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = options.timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        addAuthHeader(to: &request)

        let body: [String: Any] = [
            "model": model,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            "temperature": options.temperature,
            "top_p": options.topP,
            "max_tokens": options.maxTokens,
            "stream": stream
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func chatCompletionRequest(
        prompt: String,
        model: String,
        options: LLMGenerationOptions,
        stream: Bool = false
    ) throws -> URLRequest {
        try chatCompletionRequest(messages: [.user(prompt)], model: model, options: options, stream: stream)
    }

    func generateText(prompt: String) async throws -> String {
        try await generateText(prompt: prompt, model: defaultModel, options: .default)
    }

    func generateText(
        prompt: String,
        model: String,
        options: LLMGenerationOptions = .default
    ) async throws -> String {
        let request = try chatCompletionRequest(prompt: prompt, model: try await resolvedModel(model), options: options)

        logger.debug("Generating text with model: \(model)")

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse
        }

        guard httpResponse.statusCode == 200 else {
            let errorMessage = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw LLMError.requestFailed("Status \(httpResponse.statusCode): \(errorMessage)")
        }

        let result = try JSONDecoder().decode(OpenAIChatResponse.self, from: data)

        guard let content = result.choices.first?.message.content else {
            throw LLMError.invalidResponse
        }

        logger.debug("Generated \(content.count) characters")

        return content
    }

    // MARK: - Generate Text Streaming

    func generateTextStreaming(
        prompt: String,
        onToken: @escaping (String) -> Void
    ) async throws -> String {
        try await generateTextStreaming(prompt: prompt, model: defaultModel, options: .default, onToken: onToken)
    }

    func generateTextStreaming(
        prompt: String,
        model: String,
        options: LLMGenerationOptions = .default,
        onToken: @escaping (String) -> Void
    ) async throws -> String {
        let request = try chatCompletionRequest(prompt: prompt, model: try await resolvedModel(model),
                                                options: options, stream: true)

        logger.debug("Starting streaming generation with model: \(model)")

        let (bytes, response) = try await session.bytes(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200 else {
            throw LLMError.requestFailed("Streaming request failed")
        }

        var fullResponse = ""

        for try await line in bytes.lines {
            // SSE format: "data: {...}" or "data: [DONE]"
            guard line.hasPrefix("data: ") else { continue }

            let jsonString = String(line.dropFirst(6))

            if jsonString == "[DONE]" {
                break
            }

            guard let data = jsonString.data(using: .utf8) else { continue }

            do {
                let chunk = try JSONDecoder().decode(OpenAIStreamChunk.self, from: data)
                if let content = chunk.choices.first?.delta.content {
                    fullResponse += content
                    onToken(content)
                }
            } catch {
                // Skip malformed chunks
                logger.warning("Failed to parse stream chunk: \(error.localizedDescription)")
            }
        }

        return fullResponse
    }

    // MARK: - Image Description (Vision)

    func describeImage(
        _ imageData: Data,
        systemPrompt: String,
        userMessage: String,
        model: String
    ) async throws -> String {
        let url = try validatedBaseURL().appendingPathComponent("chat/completions")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        addAuthHeader(to: &request)

        let base64Image = imageData.base64EncodedString()
        let dataURL = "data:image/jpeg;base64,\(base64Image)"

        let body: [String: Any] = [
            "model": try await resolvedModel(model),
            "messages": [
                ["role": "system", "content": systemPrompt],
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": userMessage],
                        ["type": "image_url", "image_url": ["url": dataURL]]
                    ]
                ]
            ],
            "stream": false
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse
        }
        guard httpResponse.statusCode == 200 else {
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw LLMError.requestFailed("Vision request failed (status \(httpResponse.statusCode)): \(errorBody)")
        }

        let result = try JSONDecoder().decode(OpenAIChatResponse.self, from: data)
        guard let content = result.choices.first?.message.content else {
            throw LLMError.invalidResponse
        }
        return content
    }

    // MARK: - Chat Completion

    func chat(
        messages: [ChatMessage],
        model: String? = nil,
        options: LLMGenerationOptions = .default
    ) async throws -> String {
        let request = try chatCompletionRequest(messages: messages, model: try await resolvedModel(model ?? defaultModel),
                                                options: options)

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200 else {
            throw LLMError.requestFailed("Chat request failed")
        }

        let result = try JSONDecoder().decode(OpenAIChatResponse.self, from: data)

        guard let content = result.choices.first?.message.content else {
            throw LLMError.invalidResponse
        }

        return content
    }
}

// MARK: - OpenAI API Response Types

private struct OpenAIModelsResponse: Codable {
    let data: [OpenAIModel]
    let object: String?
}

private struct OpenAIModel: Codable {
    let id: String
    let object: String?
    let created: Int?
    let ownedBy: String?

    enum CodingKeys: String, CodingKey {
        case id, object, created
        case ownedBy = "owned_by"
    }
}

private struct OpenAIChatResponse: Codable {
    let id: String?
    let object: String?
    let created: Int?
    let model: String?
    let choices: [OpenAIChoice]
    let usage: OpenAIUsage?
}

private struct OpenAIChoice: Codable {
    let index: Int
    let message: OpenAIMessage
    let finishReason: String?

    enum CodingKeys: String, CodingKey {
        case index, message
        case finishReason = "finish_reason"
    }
}

private struct OpenAIMessage: Codable {
    let role: String
    let content: String?
}

private struct OpenAIUsage: Codable {
    let promptTokens: Int?
    let completionTokens: Int?
    let totalTokens: Int?

    enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case totalTokens = "total_tokens"
    }
}

private struct OpenAIStreamChunk: Codable {
    let id: String?
    let object: String?
    let created: Int?
    let model: String?
    let choices: [OpenAIStreamChoice]
}

private struct OpenAIStreamChoice: Codable {
    let index: Int
    let delta: OpenAIDelta
    let finishReason: String?

    enum CodingKeys: String, CodingKey {
        case index, delta
        case finishReason = "finish_reason"
    }
}

private struct OpenAIDelta: Codable {
    let role: String?
    let content: String?
}

/// LM Studio's own model list, which says which models are loaded.
private struct LMStudioModelList: Decodable {
    struct Model: Decodable {
        let id: String
        let type: String?
        let state: String?
    }
    let data: [Model]
}

/// Runs at most one job per key at a time; callers with the same key share the running job.
/// A caller that is cancelled stops waiting at once; the job itself runs to the end (LM Studio
/// finishes a load anyway), and later callers still share it.
actor LMStudioModelLoads {
    static let shared = LMStudioModelLoads()
    private var running: [String: Task<Void, Error>] = [:]

    func run(key: String, _ job: @escaping () async throws -> Void) async throws {
        let task: Task<Void, Error>
        if let existing = running[key] {
            task = existing
        } else {
            task = Task { try await job() }
            running[key] = task
            Task { [weak self] in
                _ = try? await task.value
                await self?.finished(key, task)
            }
        }
        try await Self.wait(for: task)
    }

    private func finished(_ key: String, _ task: Task<Void, Error>) {
        if running[key] == task { running[key] = nil }
    }

    /// Waits for `task` but returns (throwing `CancellationError`) as soon as the caller is cancelled.
    private static func wait(for task: Task<Void, Error>) async throws {
        let gate = ResumeOnce()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                gate.install(continuation)
                Task {
                    do { try await task.value; gate.resume(.success(())) }
                    catch { gate.resume(.failure(error)) }
                }
            }
        } onCancel: {
            gate.resume(.failure(CancellationError()))
        }
    }
}

/// Resumes a continuation exactly once, whichever comes first: the result or a cancellation
/// (which may arrive before the continuation is installed).
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var early: Result<Void, Error>?
    private var done = false

    func install(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        if let early {
            done = true
            lock.unlock()
            continuation.resume(with: early)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(_ result: Result<Void, Error>) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        guard let continuation else {
            if early == nil { early = result }
            lock.unlock()
            return
        }
        done = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
    }
}
