//
//  DrawThingsAssetManager.swift
//  DrawThingsStudio
//
//  Shared manager for fetching and caching Draw Things assets (models, LoRAs, etc.)
//

import Foundation
import AppKit
import Combine
import OSLog

/// Shared manager for Draw Things assets like models and LoRAs
@MainActor
final class DrawThingsAssetManager: ObservableObject {

    static let shared = DrawThingsAssetManager()

    private let logger = Logger(subsystem: "com.drawthingsstudio", category: "asset-manager")

    // MARK: - Cloud Catalog

    private let cloudCatalog = CloudModelCatalog.shared

    // MARK: - Published State

    /// Models detected from local Draw Things instance
    @Published private(set) var models: [DrawThingsModel] = []
    @Published private(set) var loras: [DrawThingsLoRA] = []
    @Published private(set) var isLoading = false
    @Published private(set) var lastError: String?
    @Published private(set) var lastFetchDate: Date?

    /// Combined model list: local models first, then unique cloud models.
    /// Cached — recomputed only after a fetch, not on every view body evaluation.
    @Published private(set) var allModels: [DrawThingsModel] = []

    private func updateAllModels() {
        let localFilenames = Set(models.map { $0.filename })
        let uniqueCloud = cloudCatalog.models.filter { !localFilenames.contains($0.filename) }
        allModels = models + uniqueCloud
    }

    /// Cloud models only (for displaying separately if needed)
    var cloudModels: [DrawThingsModel] {
        cloudCatalog.models
    }

    /// Whether cloud catalog is currently loading
    var isCloudLoading: Bool {
        cloudCatalog.isLoading
    }

    // MARK: - Initialization

    /// The Draw Things endpoint (transport, host, port) currently configured in settings.
    private(set) var currentEndpoint = ""
    /// The endpoint `models` was fetched from; nil when no local list is loaded.
    private var modelsEndpoint: String?
    private var settingsObserver: AnyCancellable?

    private init() {
        let settings = AppSettings.shared
        settingsObserver = settings.$drawThingsTransport
            .combineLatest(settings.$drawThingsHost, settings.$drawThingsHTTPPort, settings.$drawThingsGRPCPort)
            .sink { [weak self] transport, host, httpPort, grpcPort in
                MainActor.assumeIsolated {
                    self?.endpointDidChange(to: Self.endpointKey(
                        transport: transport, host: host, httpPort: httpPort, grpcPort: grpcPort
                    ))
                }
            }
    }

    /// Identifies a Draw Things endpoint, so a model list is only used for the endpoint it came from.
    static func endpointKey(transport: String, host: String, httpPort: Int, grpcPort: Int) -> String {
        let isGRPC = DrawThingsTransport(rawValue: transport) == .grpc
        return "\(isGRPC ? "grpc" : "http")://\(host):\(isGRPC ? grpcPort : httpPort)"
    }

    /// Called when the Draw Things endpoint in settings changes. Drops a local model list
    /// fetched from another endpoint, so it is never used to check models for this one.
    func endpointDidChange(to endpoint: String) {
        currentEndpoint = endpoint
        if let modelsEndpoint, modelsEndpoint != endpoint {
            setLocalModels([], from: nil)
        }
    }

    private func setLocalModels(_ newModels: [DrawThingsModel], from endpoint: String?) {
        models = newModels
        modelsEndpoint = newModels.isEmpty ? nil : endpoint
        updateAllModels()
    }

    // MARK: - Fetch Assets

    /// Fetch all available assets from Draw Things using the configured transport
    func fetchAssets() async {
        await fetchAssets(using: AppSettings.shared.createDrawThingsClient(), endpoint: currentEndpoint)
    }

    /// Fetches assets from `client`, which talks to `endpoint`. The local model list is
    /// replaced on success and cleared when Draw Things can't be reached or sends no list,
    /// so a stale list never blocks a model. A list from an endpoint that is no longer
    /// the configured one (settings changed during the fetch) is not kept.
    func fetchAssets(using client: any DrawThingsProvider, endpoint: String) async {
        isLoading = true
        lastError = nil

        // First check connection
        let connected = await client.checkConnection()
        guard connected else {
            lastError = "Cannot connect to Draw Things (\(client.transport.displayName))"
            setLocalModels([], from: nil)
            isLoading = false
            return
        }

        // Fetch models
        do {
            let fetchedModels = try await client.fetchModels()
            setLocalModels(endpoint == currentEndpoint ? fetchedModels : [], from: endpoint)
            if fetchedModels.isEmpty && client.transport == .grpc {
                lastError = "Connected via gRPC - 0 models found. Make sure \"Enable Model Browsing\" is turned on in Draw Things settings."
            } else {
                lastError = "Connected via \(client.transport.displayName) - \(fetchedModels.count) models found"
            }
        } catch {
            lastError = "Model fetch failed: \(error.localizedDescription)"
            setLocalModels([], from: nil)
        }

        // Fetch LoRAs
        do {
            let fetchedLoRAs = try await client.fetchLoRAs()
            if !fetchedLoRAs.isEmpty {
                loras = fetchedLoRAs
            }
            let modelCount = models.count
            let loraCount = fetchedLoRAs.count
            lastError = "Connected via \(client.transport.displayName) - \(modelCount) models, \(loraCount) LoRAs"
        } catch {
            let prev = lastError ?? ""
            lastError = "\(prev) | LoRA fetch failed: \(error.localizedDescription)"
        }

        updateAllModels()
        isLoading = false
        lastFetchDate = Date()
    }

    /// Refresh assets if stale (older than 5 minutes) or never fetched
    func refreshIfNeeded() async {
        if let lastFetch = lastFetchDate {
            let staleInterval: TimeInterval = 5 * 60 // 5 minutes
            if Date().timeIntervalSince(lastFetch) < staleInterval {
                return // Not stale yet
            }
        }
        await fetchAssets()
    }

    /// Force refresh assets (local and cloud)
    func forceRefresh() async {
        await fetchAssets()
        await cloudCatalog.forceRefresh()
    }

    /// Fetch cloud catalog if needed (called on view load)
    func fetchCloudCatalogIfNeeded() async {
        await cloudCatalog.fetchIfNeeded()
        updateAllModels()
    }

    /// Force refresh cloud catalog only
    func refreshCloudCatalog() async {
        await cloudCatalog.forceRefresh()
        updateAllModels()
    }

    // MARK: - Helpers

    /// Filenames of the models Draw Things reported as local. Empty when the
    /// local list could not be loaded (model browsing off or not connected).
    var localModelFilenames: Set<String> {
        Set(models.map { $0.filename })
    }

    /// Get model display name for a filename
    func modelDisplayName(for filename: String) -> String {
        if let model = models.first(where: { $0.filename == filename }) {
            return model.name
        }
        return filename
    }

    /// Get LoRA display name for a filename
    func loraDisplayName(for filename: String) -> String {
        if let lora = loras.first(where: { $0.filename == filename }) {
            return lora.name
        }
        return filename
    }
}
