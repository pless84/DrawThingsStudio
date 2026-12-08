import XCTest
import AppKit
import SwiftData
@testable import DrawThingsStudio

/// Fake Draw Things connection for the local model list and the model checks.
private final class ModelListProvider: DrawThingsProvider {
    let transport: DrawThingsTransport
    var connected = true
    var models: [DrawThingsModel] = []
    var fetchError: Error?
    private(set) var connectionChecks = 0
    /// When set, checkConnection waits until `release()` is called.
    var gated = false
    private var gate: CheckedContinuation<Void, Never>?

    init(transport: DrawThingsTransport = .grpc, models: [String] = []) {
        self.transport = transport
        self.models = models.map { DrawThingsModel(filename: $0) }
    }

    var isWaiting: Bool { gate != nil }
    func release() { gate?.resume(); gate = nil }

    private(set) var sawCancellation = false

    func checkConnection() async -> Bool {
        connectionChecks += 1
        if gated { await withCheckedContinuation { gate = $0 } }
        sawCancellation = Task.isCancelled
        return connected
    }
    func generateImage(
        prompt: String, sourceImage: NSImage?, mask: NSImage?,
        config: DrawThingsGenerationConfig, onProgress: ((GenerationProgress) -> Void)?
    ) async throws -> [NSImage] { [] }
    func fetchModels() async throws -> [DrawThingsModel] {
        if let fetchError { throw fetchError }
        return models
    }
    var loras: [DrawThingsLoRA] = []
    var loraError: Error?
    /// When set, fetchLoRAs waits until `release()` is called.
    var gatedLoRAs = false

    func fetchLoRAs() async throws -> [DrawThingsLoRA] {
        if gatedLoRAs { await withCheckedContinuation { gate = $0 } }
        if let loraError { throw loraError }
        return loras
    }
}

@MainActor
final class AssetManagerLocalModelsTests: XCTestCase {
    private var manager: DrawThingsAssetManager { .shared }
    private var savedMakeClient: (() -> any DrawThingsProvider)?
    private var savedEndpoint = ""

    private static func offline() -> ModelListProvider {
        let provider = ModelListProvider()
        provider.connected = false
        return provider
    }

    override func setUp() async throws {
        try await super.setUp()
        // Never reach the real Draw Things from background fetches.
        savedMakeClient = manager.makeClient
        savedEndpoint = manager.currentEndpoint
        manager.makeClient = { Self.offline() }
        manager.endpointRefetchDelay = .zero
        manager.backgroundReloadInterval = 0
        manager.lastBackgroundReload = nil
    }

    override func tearDown() async throws {
        manager.cancelPendingRefetch()
        await manager.backgroundFetch?.value
        manager.endpointRefetchDelay = .zero
        manager.makeClient = { Self.offline() }
        if manager.currentEndpoint != savedEndpoint {
            manager.endpointDidChange(to: savedEndpoint)
            await manager.backgroundFetch?.value
        }
        // Leave the shared manager without a local list for the other tests.
        await manager.fetchAssets(using: Self.offline(), endpoint: manager.currentEndpoint)
        if let savedMakeClient { manager.makeClient = savedMakeClient }
        manager.endpointRefetchDelay = .milliseconds(800)
        manager.backgroundReloadInterval = 30
        manager.lastBackgroundReload = nil
        try await super.tearDown()
    }

    private func load(_ filenames: [String]) async {
        await manager.fetchAssets(using: ModelListProvider(models: filenames), endpoint: manager.currentEndpoint)
    }

    func testSuccessfulFetchStoresTheLocalList() async {
        await load(["a.ckpt", "b.ckpt"])
        XCTAssertEqual(manager.localModelFilenames, ["a.ckpt", "b.ckpt"])
    }

    func testUnreachableDrawThingsClearsTheOldList() async {
        await load(["a.ckpt"])
        let offline = ModelListProvider()
        offline.connected = false
        await manager.fetchAssets(using: offline, endpoint: manager.currentEndpoint)
        XCTAssertEqual(manager.localModelFilenames, [])
    }

    func testFailedModelFetchClearsTheOldList() async {
        await load(["a.ckpt"])
        let failing = ModelListProvider()
        failing.fetchError = URLError(.timedOut)
        await manager.fetchAssets(using: failing, endpoint: manager.currentEndpoint)
        XCTAssertEqual(manager.localModelFilenames, [])
    }

    func testEmptyModelListClearsTheOldList() async {
        await load(["a.ckpt"])
        await load([])
        XCTAssertEqual(manager.localModelFilenames, [])
    }

    func testEndpointChangeDropsTheListFromTheOldEndpoint() async {
        let original = manager.currentEndpoint
        await load(["a.ckpt"])
        manager.endpointDidChange(to: original)
        XCTAssertEqual(manager.localModelFilenames, ["a.ckpt"], "same endpoint keeps the list")
        manager.endpointDidChange(to: "grpc://other-host:7859")
        XCTAssertEqual(manager.localModelFilenames, [])
        manager.endpointDidChange(to: original)
    }

    private func loadLoRAs(_ filenames: [String]) async {
        let provider = ModelListProvider(models: ["a.ckpt"])
        provider.loras = filenames.map { DrawThingsLoRA(filename: $0) }
        await manager.fetchAssets(using: provider, endpoint: manager.currentEndpoint)
    }

    func testEndpointChangeDropsTheLoRAsFromTheOldHost() async {
        let original = manager.currentEndpoint
        await loadLoRAs(["host_a_lora.safetensors"])
        manager.endpointDidChange(to: original)
        XCTAssertEqual(manager.loras.map(\.filename), ["host_a_lora.safetensors"], "same endpoint keeps the LoRAs")

        manager.endpointRefetchDelay = .seconds(60)
        manager.endpointDidChange(to: "grpc://other-host:7859")
        XCTAssertEqual(manager.loras, [])
        // The new host has no LoRAs: the old ones don't come back.
        await loadLoRAs([])
        XCTAssertEqual(manager.loras, [])
    }

    func testEmptyLoRAListFromTheSameHostKeepsTheLoRAs() async {
        await loadLoRAs(["host_a_lora.safetensors"])
        await loadLoRAs([])
        XCTAssertEqual(manager.loras.map(\.filename), ["host_a_lora.safetensors"])
        // Drop them for the other tests; tearDown restores the endpoint.
        manager.endpointDidChange(to: "grpc://other-host:7859")
    }

    func testEndpointChangeFetchesTheListFromTheNewEndpoint() async {
        await load(["a.ckpt"])
        manager.makeClient = { ModelListProvider(models: ["b.ckpt"]) }
        manager.endpointDidChange(to: "grpc://other-host:7859")
        await manager.backgroundFetch?.value
        XCTAssertEqual(manager.localModelFilenames, ["b.ckpt"])
    }

    func testSameEndpointDoesNotFetchAgain() async {
        let provider = ModelListProvider(models: ["b.ckpt"])
        manager.makeClient = { provider }
        manager.endpointDidChange(to: manager.currentEndpoint)
        await manager.backgroundFetch?.value
        XCTAssertEqual(provider.connectionChecks, 0)
    }

    func testUnknownListIsReloadedInTheBackground() async {
        let provider = ModelListProvider(models: ["a.ckpt"])
        manager.makeClient = { provider }
        manager.reloadLocalModelsIfUnknown()
        await manager.backgroundFetch?.value
        XCTAssertEqual(manager.localModelFilenames, ["a.ckpt"])

        manager.reloadLocalModelsIfUnknown()
        await manager.backgroundFetch?.value
        XCTAssertEqual(provider.connectionChecks, 1, "a loaded list is not reloaded")
    }

    func testBackgroundReloadIsThrottled() async {
        let provider = Self.offline()
        manager.makeClient = { provider }
        manager.backgroundReloadInterval = 3600
        manager.reloadLocalModelsIfUnknown()
        await manager.backgroundFetch?.value
        manager.reloadLocalModelsIfUnknown()
        await manager.backgroundFetch?.value
        XCTAssertEqual(provider.connectionChecks, 1)
    }

    func testOlderFetchFinishingLastDoesNotOverwriteTheNewerResult() async throws {
        let slow = Self.offline()
        slow.gated = true
        let endpoint = manager.currentEndpoint
        let older = Task { await manager.fetchAssets(using: slow, endpoint: endpoint) }
        for _ in 0..<1000 where !slow.isWaiting { await Task.yield() }
        XCTAssertTrue(slow.isWaiting)

        await load(["b.ckpt"])
        slow.release()
        await older.value

        XCTAssertEqual(manager.localModelFilenames, ["b.ckpt"])
        XCTAssertFalse(manager.isLoading)
    }

    func testDefaultClientNeverConnectsInTheUnitTestHost() async {
        XCTAssertTrue(DrawThingsAssetManager.isRunningUnitTests)
        let client = DrawThingsAssetManager.makeDefaultClient()
        XCTAssertTrue(client is OfflineDrawThingsClient)
        let connected = await client.checkConnection()
        XCTAssertFalse(connected)
    }

    func testUnitTestDetectionUsesTheLaunchEnvironment() {
        // Set by Xcode before the test host launches, so the flag is right at first use.
        XCTAssertNotNil(ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"])
        XCTAssertTrue(DrawThingsAssetManager.detectUnitTests(environment: ["XCTestConfigurationFilePath": "/x"]))
        XCTAssertFalse(DrawThingsAssetManager.detectUnitTests(environment: [:]))
    }

    func testReloadWaitsForAPendingEndpointRefetch() async {
        let provider = ModelListProvider(models: ["a.ckpt"])
        manager.makeClient = { provider }
        manager.endpointRefetchDelay = .seconds(60)
        manager.endpointDidChange(to: "grpc://other-host:7859")
        let pending = manager.backgroundFetch
        XCTAssertTrue(manager.isRefetchPending)

        manager.reloadLocalModelsIfUnknown()
        await Task.yield()
        XCTAssertEqual(manager.backgroundFetch, pending, "the pending refetch stays the background fetch")
        XCTAssertEqual(provider.connectionChecks, 0)
    }

    func testEndpointChangeDoesNotCancelARunningFetch() async {
        let slow = ModelListProvider(models: ["a.ckpt"])
        slow.gated = true
        manager.makeClient = { slow }
        manager.reloadLocalModelsIfUnknown()
        let running = manager.backgroundFetch
        for _ in 0..<1000 where !slow.isWaiting { await Task.yield() }
        XCTAssertTrue(slow.isWaiting)

        manager.endpointRefetchDelay = .seconds(60)
        manager.endpointDidChange(to: "grpc://other-host:7859")
        slow.release()
        await running?.value

        XCTAssertFalse(slow.sawCancellation)
        XCTAssertEqual(manager.localModelFilenames, [], "a list from the old endpoint is not kept")
    }

    func testConnectionFailureForTheOldEndpointSaysSettingsChanged() async {
        let slow = Self.offline()
        slow.gated = true
        let endpoint = manager.currentEndpoint
        let fetch = Task { await manager.fetchAssets(using: slow, endpoint: endpoint) }
        for _ in 0..<1000 where !slow.isWaiting { await Task.yield() }
        manager.endpointRefetchDelay = .seconds(60)
        manager.endpointDidChange(to: "grpc://other-host:7859")
        slow.release()
        await fetch.value
        XCTAssertEqual(manager.lastError?.contains("settings changed"), true, manager.lastError ?? "nil")
    }

    /// Starts a fetch whose LoRA load waits, changes the endpoint meanwhile, then lets it finish.
    private func changeEndpointDuringLoRAFetch(_ slow: ModelListProvider) async {
        slow.gatedLoRAs = true
        let endpoint = manager.currentEndpoint
        let fetch = Task { await manager.fetchAssets(using: slow, endpoint: endpoint) }
        for _ in 0..<1000 where !slow.isWaiting { await Task.yield() }
        XCTAssertTrue(slow.isWaiting)
        manager.endpointRefetchDelay = .seconds(60)
        manager.endpointDidChange(to: "grpc://other-host:7859")
        slow.release()
        await fetch.value
    }

    func testLoRAsFromTheOldEndpointAreNotKept() async {
        let slow = ModelListProvider(models: ["a.ckpt"])
        slow.loras = [DrawThingsLoRA(filename: "old_host_lora.safetensors")]
        let fetchDate = manager.lastFetchDate
        await changeEndpointDuringLoRAFetch(slow)

        XCTAssertFalse(manager.loras.contains { $0.filename == "old_host_lora.safetensors" })
        XCTAssertEqual(manager.localModelFilenames, [], "the model list from the old endpoint is dropped")
        XCTAssertEqual(manager.lastError?.contains("settings changed"), true, manager.lastError ?? "nil")
        XCTAssertEqual(manager.lastFetchDate, fetchDate)
        XCTAssertFalse(manager.isLoading)
    }

    func testFailedLoRAFetchForTheOldEndpointSaysSettingsChanged() async {
        let slow = ModelListProvider(models: ["a.ckpt"])
        slow.loraError = URLError(.timedOut)
        await changeEndpointDuringLoRAFetch(slow)

        XCTAssertEqual(manager.lastError, "Draw Things settings changed during the model fetch; refreshing")
        XCTAssertEqual(manager.localModelFilenames, [])
        XCTAssertFalse(manager.isLoading)
    }

    func testListFromAnOutdatedEndpointIsNeverStored() async {
        let slow = ModelListProvider(models: ["a.ckpt"])
        slow.gatedLoRAs = true
        let fetch = Task { await manager.fetchAssets(using: slow, endpoint: "grpc://old-host:7859") }
        // A correct fetch stops before the LoRAs; give it time to get there or finish.
        for _ in 0..<1000 where !slow.isWaiting { await Task.yield() }
        XCTAssertGreaterThan(slow.connectionChecks, 0)
        XCTAssertEqual(manager.localModelFilenames, [], "not even while the LoRAs load")
        slow.release()
        await fetch.value
    }

    func testListFromAnOutdatedEndpointIsNotKept() async {
        await manager.fetchAssets(using: ModelListProvider(models: ["a.ckpt"]), endpoint: "grpc://old-host:7859")
        XCTAssertEqual(manager.localModelFilenames, [])
    }

    func testEndpointKeyUsesThePortOfTheTransport() {
        XCTAssertEqual(
            DrawThingsAssetManager.endpointKey(transport: "grpc", host: "h", httpPort: 7860, grpcPort: 7859),
            "grpc://h:7859"
        )
        XCTAssertEqual(
            DrawThingsAssetManager.endpointKey(transport: "http", host: "h", httpPort: 7860, grpcPort: 7859),
            "http://h:7860"
        )
        XCTAssertNotEqual(
            DrawThingsAssetManager.endpointKey(transport: "grpc", host: "h", httpPort: 7860, grpcPort: 7859),
            DrawThingsAssetManager.endpointKey(transport: "grpc", host: "other", httpPort: 7860, grpcPort: 7859)
        )
    }
}

@MainActor
final class StoryStudioModelCheckTests: XCTestCase {
    private func makeStudio(model: String, refiner: String?, transport: DrawThingsTransport)
        throws -> (StoryStudioViewModel, ModelContainer) {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let project = StoryProject(name: "P", baseModelName: model, baseRefinerModel: refiner); ctx.insert(project)
        let chapter = StoryChapter(title: "C", sortOrder: 0); ctx.insert(chapter)
        chapter.project = project
        let scene = StoryScene(title: "S", sortOrder: 0); ctx.insert(scene)
        scene.chapter = chapter
        let vm = StoryStudioViewModel()
        vm.setModelContext(ctx)
        vm.selectedProject = project
        vm.selectedChapter = chapter
        vm.selectedScene = scene
        vm.client = ModelListProvider(transport: transport)
        vm.localModelFilenames = { ["local.ckpt"] }
        vm.reloadLocalModels = {}
        return (vm, container)
    }

    func testUnknownLocalListWarnsAndStartsAReload() throws {
        let (vm, container) = try makeStudio(model: "local.ckpt", refiner: nil, transport: .http)
        _ = container
        var reloads = 0
        vm.localModelFilenames = { [] }
        vm.reloadLocalModels = { reloads += 1 }
        vm.generateScene()
        XCTAssertTrue(vm.isGenerating)
        XCTAssertNotNil(vm.modelWarning)
        XCTAssertEqual(reloads, 1)
        vm.cancelGeneration()
    }

    func testKnownLocalListDoesNotReload() throws {
        let (vm, container) = try makeStudio(model: "local.ckpt", refiner: nil, transport: .http)
        _ = container
        var reloads = 0
        vm.reloadLocalModels = { reloads += 1 }
        vm.generateScene()
        XCTAssertNil(vm.modelWarning)
        XCTAssertEqual(reloads, 0)
        vm.cancelGeneration()
    }

    func testCloudRefinerBlocksGenerationOverGRPC() throws {
        let (vm, container) = try makeStudio(model: "local.ckpt", refiner: "flux-2-klein-9b-kv", transport: .grpc)
        _ = container
        vm.generateScene()
        XCTAssertFalse(vm.isGenerating)
        XCTAssertTrue(vm.errorMessage?.hasPrefix("The project refiner model “flux-2-klein-9b-kv”") == true,
                      vm.errorMessage ?? "nil")

        vm.errorMessage = nil
        vm.generateChapter(vm.selectedChapter!)
        XCTAssertFalse(vm.isGenerating)
        XCTAssertTrue(vm.errorMessage?.contains("refiner model") == true, vm.errorMessage ?? "nil")
    }

    func testRefinerIsNotCheckedOverHTTP() throws {
        let (vm, container) = try makeStudio(model: "local.ckpt", refiner: "flux-2-klein-9b-kv", transport: .http)
        _ = container
        vm.generateScene()
        XCTAssertTrue(vm.isGenerating)
        XCTAssertNil(vm.errorMessage)
        vm.cancelGeneration()
    }

    func testCloudProjectModelStillBlocks() throws {
        let (vm, container) = try makeStudio(model: "flux-2-klein-9b-kv", refiner: nil, transport: .http)
        _ = container
        vm.generateScene()
        XCTAssertFalse(vm.isGenerating)
        XCTAssertTrue(vm.errorMessage?.hasPrefix("The project model “flux-2-klein-9b-kv”") == true,
                      vm.errorMessage ?? "nil")
    }
}
