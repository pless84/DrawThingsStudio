//
//  RequestLogger.swift
//  DrawThingsStudio
//
//  Logs outgoing Draw Things requests (HTTP and gRPC) to a local file for debugging.
//

import Foundation
import AppKit
import DrawThingsClient

final class RequestLogger {
    static let shared = RequestLogger()

    let logFileURL: URL?

    private convenience init() {
        self.init(logFileURL: FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("DrawThingsStudio/request_log.txt"))
    }

    /// Logger writing to `logFileURL` (tests use a temporary file; the app uses `shared`).
    /// `scheduleOpenTimeout` is for tests only: see `TimeoutScheduler`.
    init(logFileURL: URL?, scheduleOpenTimeout: @escaping TimeoutScheduler = RequestLogger.mainThreadTimeout) {
        self.logFileURL = logFileURL
        self.scheduleOpenTimeout = scheduleOpenTimeout
        if let url = logFileURL, !FileManager.default.fileExists(atPath: url.path) {
            try? "DrawThingsStudio Request Log\n".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - HTTP

    func logHTTPRequest(endpoint: String, body: [String: Any]) {
        var entry = "\n── [\(timestamp())] HTTP → \(endpoint) ──\n"

        // Redact base64 image blobs — they're huge and unreadable
        var loggable = body
        if let images = loggable["init_images"] as? [String] {
            loggable["init_images"] = ["<base64 png, \(images.first?.count ?? 0) chars>"]
        }
        if loggable["mask"] is String {
            loggable["mask"] = "<base64 mask>"
        }

        if let data = try? JSONSerialization.data(withJSONObject: loggable, options: [.prettyPrinted, .sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            entry += json + "\n"
        }

        append(entry)
    }

    // MARK: - gRPC

    func logGRPCRequest(config: DrawThingsConfiguration, prompt: String, negativePrompt: String) {
        var entry = "\n── [\(timestamp())] gRPC → generateImage ──\n"
        entry += "prompt:                   \(prompt.prefix(200))\n"
        if !negativePrompt.isEmpty {
            entry += "negativePrompt:           \(negativePrompt.prefix(200))\n"
        }
        entry += "model:                    \(config.model)\n"
        entry += "sampler:                  \(config.sampler)\n"
        entry += "width:                    \(config.width)\n"
        entry += "height:                   \(config.height)\n"
        entry += "steps:                    \(config.steps)\n"
        entry += "guidanceScale:            \(config.guidanceScale)\n"
        entry += "seed:                     \(config.seed.map { String($0) } ?? "random (nil)")\n"
        entry += "shift:                    \(config.shift)\n"
        entry += "strength:                 \(config.strength)\n"
        entry += "batchCount:               \(config.batchCount)\n"
        entry += "batchSize:                \(config.batchSize)\n"
        entry += "t5TextEncoder:            \(config.t5TextEncoder)\n"
        entry += "resolutionDependentShift: \(config.resolutionDependentShift)\n"
        entry += "cfgZeroStar:              \(config.cfgZeroStar)\n"
        entry += "clipSkip:                 \(config.clipSkip)\n"
        entry += "stochasticSamplingGamma:  \(config.stochasticSamplingGamma)\n"
        if !config.loras.isEmpty {
            entry += "loras:\n"
            for lora in config.loras {
                entry += "  \(lora.file)  weight=\(lora.weight)  mode=\(lora.mode)\n"
            }
        }
        append(entry)
    }

    // MARK: - Utilities

    /// Empties the log. Runs on the write queue, so entries logged before the clear are written
    /// first and removed with it, and no write can land in the replaced file.
    func clearLog() {
        guard let url = logFileURL else { return }
        writeQueue.async {
            try? "DrawThingsStudio Request Log\n".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Waits until every queued log write (and clear) has reached the file.
    /// Never call from a `writeQueue` closure: `sync` onto its own serial queue deadlocks.
    func flush() {
        writeQueue.sync {}
    }

    /// Opens a file in its default app. Replaceable for tests.
    var openFile: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// How long "Open log" waits for pending writes before opening the file anyway.
    var openLogTimeout: TimeInterval = 2

    /// Runs `fire` on the main actor after `delay`. `fire` is main-actor isolated, so the compiler
    /// flags a call off the main actor (a warning in Swift 5 mode, an error in Swift 6).
    typealias TimeoutScheduler = (_ delay: TimeInterval, _ fire: @escaping @MainActor @Sendable () -> Void) -> Void

    /// The real fallback timer: runs `fire` on the main thread after `delay`.
    static let mainThreadTimeout: TimeoutScheduler = { delay, fire in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(fire) }
    }

    /// Schedules the "Open log" timeout fallback. A test seam: tests pass their own to `init` and
    /// fire the fallback themselves instead of racing a real timer. It is fixed when the logger is
    /// created, so the app's `shared` logger always uses `mainThreadTimeout`.
    private let scheduleOpenTimeout: TimeoutScheduler

    /// The "Open log" request waiting for pending writes, if any (main actor only).
    private var pendingOpenID: UUID?

    /// Opens the log once every pending write (and clear) has landed, so it shows the current file.
    /// Returns immediately: the open is queued behind the writes and then runs on the main thread,
    /// so a slow or stalled disk never freezes the UI. If the writes haven't landed within
    /// `openLogTimeout` (hung disk), the file is opened anyway, possibly without the newest entries.
    /// Each request opens the file once, whichever comes first; clicks while one is pending are
    /// folded into it.
    func openLog() {
        guard let url = logFileURL, pendingOpenID == nil else { return }
        let id = UUID()
        pendingOpenID = id
        writeQueue.async {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.finishOpen(id, url: url) }
            }
        }
        scheduleOpenTimeout(openLogTimeout) { self.finishOpen(id, url: url) }
    }

    /// Opens the file for request `id` unless that request was already served.
    private func finishOpen(_ id: UUID, url: URL) {
        guard pendingOpenID == id else { return }
        pendingOpenID = nil
        openFile(url)
    }

    // MARK: - Private

    /// Serial queue ensures concurrent callers (e.g. HTTP and gRPC in parallel)
    /// do not interleave writes and corrupt the log file. Internal (not private) so tests can
    /// suspend it to control ordering.
    let writeQueue = DispatchQueue(
        label: "com.drawthingsstudio.requestlogger",
        qos: .background
    )

    private func append(_ text: String) {
        // Do NOT emit to OSLog — request bodies contain user prompts (PII).
        // The local file already captures everything needed for debugging.
        guard let url = logFileURL,
              let data = text.data(using: .utf8) else { return }
        writeQueue.async {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    // Reused across calls to avoid allocating a new DateFormatter on every log entry.
    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private func timestamp() -> String {
        Self.timestampFormatter.string(from: Date())
    }
}
