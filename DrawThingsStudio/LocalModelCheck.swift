//
//  LocalModelCheck.swift
//  DrawThingsStudio
//
//  Checks a chosen model name against Draw Things' local model files.
//
//  The model pickers also list cloud catalog entries (CloudModelCatalog). Their
//  "filename" is a catalog identifier such as `flux-2-klein-9b-kv`, not a file
//  Draw Things has on disk. Sending one to Draw Things makes it generate noise
//  instead of an image, so generation is blocked when the local model list is
//  known and the model is not in it.
//

import Foundation

nonisolated enum LocalModelCheck: Equatable {
    /// No model chosen.
    case empty
    /// The model is one of Draw Things' local model files.
    case local
    /// Draw Things sent its local model list and the model is not in it.
    case notInstalled(model: String)
    /// Draw Things sent no local model list (model browsing off or not
    /// connected), so the model cannot be checked.
    case unverified(model: String)

    /// Checks `model` against the filenames of Draw Things' local models.
    /// An empty `localFilenames` means the local list is unknown.
    static func evaluate(model: String, localFilenames: Set<String>) -> LocalModelCheck {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        if localFilenames.isEmpty { return .unverified(model: trimmed) }
        return localFilenames.contains(trimmed) ? .local : .notInstalled(model: trimmed)
    }

    /// Error to show instead of generating, or nil if generation may go ahead.
    /// `role` names the model in the message, e.g. "model" or "refiner model".
    func blockingError(role: String = "model") -> String? {
        guard case .notInstalled(let model) = self else { return nil }
        return "The \(role) “\(model)” is not installed in Draw Things (it is probably a cloud catalog name, not a local file). Pick a local model from the list, or refresh the model list if you just installed it."
    }

    /// Warning to show while still generating, or nil if there is nothing to warn about.
    func warning(role: String = "model") -> String? {
        guard case .unverified(let model) = self else { return nil }
        return "Can't check that the \(role) “\(model)” is installed: no list of Draw Things' local models is loaded. Make sure Draw Things is running with “Enable Model Browsing” on, then refresh the models."
    }

    /// The models a generation sends to Draw Things, ready for `evaluate(_:localFilenames:)`.
    /// The HTTP API has no refiner field, so the refiner is only included when it is sent.
    static func sentModels(
        model: String, refinerModel: String, sendsRefiner: Bool,
        modelRole: String = "model", refinerRole: String = "refiner model"
    ) -> [(model: String, role: String)] {
        sendsRefiner ? [(model, modelRole), (refinerModel, refinerRole)] : [(model, modelRole)]
    }

    /// Whether a generation sends the refiner model: only gRPC has a refiner field.
    /// `client` is the transport of the connection the generation will reuse, if one
    /// exists; otherwise the transport in `settings` is used to make one.
    static func sendsRefiner(client: DrawThingsTransport?, settings: DrawThingsTransport) -> Bool {
        (client ?? settings) == .grpc
    }

    /// Local filenames to mark picker entries with: nil when the local list is
    /// unknown (not given, or empty because Draw Things sent none), so no entry
    /// is labelled as not installed.
    static func knownLocalFilenames(_ models: [DrawThingsModel]?) -> Set<String>? {
        guard let models, !models.isEmpty else { return nil }
        return Set(models.map(\.filename))
    }

    /// Checks several models at once (e.g. model and refiner model).
    /// Returns the first blocking error, if any, and the distinct warnings in order.
    static func evaluate(
        _ models: [(model: String, role: String)],
        localFilenames: Set<String>
    ) -> (error: String?, warnings: [String]) {
        var warnings: [String] = []
        for (model, role) in models {
            let check = evaluate(model: model, localFilenames: localFilenames)
            if let error = check.blockingError(role: role) {
                return (error, [])
            }
            if let warning = check.warning(role: role), !warnings.contains(warning) {
                warnings.append(warning)
            }
        }
        return (nil, warnings)
    }
}
