import Foundation

/// The app counts File Provider registrations without a successful boot
/// in an App Group plist. This catches extension crashes before main().
/// After repeated misses, withhold registration and leave shared files
/// intact. A successful boot or a new executable resets the count.
enum FileProviderBootHealth {
    /// Consecutive registrations with no successful boot before the breaker
    /// trips. Three, so an isolated bad launch (the bundle-replacement window)
    /// costs nothing, while a genuine loop is caught within three app launches.
    static let tripThreshold = 3

    private static let appGroupId = "group.com.imzhien.psyche"
    private static let fileName = "fp-boot-health.plist"

    private struct State: Codable {
        /// Executable generation this state describes. State for any other
        /// generation is stale and discarded.
        var generation: String
        /// Registrations since the last successful boot.
        var pendingBoots: Int
        /// Set once the breaker trips, purely so the app can log WHY it is
        /// withholding (and so a human reading the file can tell).
        var trippedAt: Date?
    }

    private static var fileURL: URL? {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupId
        ) else { return nil }
        let dir = container.appendingPathComponent("PsycheConfig", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(fileName)
    }

    /// Serializes the read-modify-write between the two processes' own threads.
    /// This is NOT cross-process locking: the app writes at launch and the
    /// appex writes at boot, and the worst case of an interleave is one
    /// miscounted attempt, which the threshold already tolerates.
    private static let queue = DispatchQueue(label: "com.psyche.app.fpBootHealth")

    private static func loadState() -> State? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(State.self, from: data)
    }

    private static func save(_ state: State) {
        guard let url = fileURL,
              let data = try? PropertyListEncoder().encode(state) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// The running executable's generation stamp (its mtime), matching what the
    /// trace log records. Falls back to the version/build string when the mtime
    /// is unreadable — a stable-but-coarser key is better than no scoping.
    static func currentGeneration() -> String {
        let bundle = Bundle.main
        if let execURL = bundle.executableURL,
           let mod = (try? FileManager.default.attributesOfItem(atPath: execURL.path))?[.modificationDate] as? Date {
            return ISO8601DateFormatter().string(from: mod)
        }
        let ver = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(ver)(\(build))"
    }

    /// Called by the APPEX once it is running. Clears the pending count for
    /// this generation, which also un-trips a previously tripped breaker.
    static func recordSuccessfulBoot(generation: String = currentGeneration()) {
        queue.sync {
            save(State(generation: generation, pendingBoots: 0, trippedAt: nil))
        }
    }

    /// Called by the MAIN APP just before it registers the domain. Returns the
    /// new pending count.
    @discardableResult
    static func noteRegistrationAttempt(generation: String = currentGeneration()) -> Int {
        queue.sync {
            let existing = loadState()
            // A different generation means a new binary: start clean.
            let pending = (existing?.generation == generation ? (existing?.pendingBoots ?? 0) : 0) + 1
            var tripped = existing?.generation == generation ? existing?.trippedAt : nil
            if pending >= tripThreshold, tripped == nil { tripped = Date() }
            save(State(generation: generation, pendingBoots: pending, trippedAt: tripped))
            return pending
        }
    }

    /// Whether the app should withhold domain registration this launch.
    ///
    /// Only ever true on iOS-app-on-Mac. The pre-main SIGILL has been seen
    /// exclusively there, and a real iOS device that somehow failed to boot the
    /// appex should keep retrying rather than silently lose Files integration.
    static func shouldWithholdRegistration(generation: String = currentGeneration()) -> Bool {
        guard ProcessInfo.processInfo.isiOSAppOnMac else { return false }
        return queue.sync {
            guard let s = loadState(), s.generation == generation else { return false }
            return s.pendingBoots >= tripThreshold
        }
    }

    /// Human-readable state for logging / the debug RPC.
    static func describe() -> String {
        let gen = currentGeneration()
        guard let s = loadState() else { return "gen=\(gen) pending=0 (no state)" }
        let stale = s.generation == gen ? "" : " (STALE gen=\(s.generation))"
        let tripped = s.trippedAt.map { " trippedAt=\(ISO8601DateFormatter().string(from: $0))" } ?? ""
        return "gen=\(gen) pending=\(s.pendingBoots)\(tripped)\(stale)"
    }
}
