import Foundation
import os.log

private let logger = AppLogger(category: "ISHCoordinator")

/// Result of a coordinated shell command execution.
struct ISHCommandResult {
    let output: String
    let exitCode: Int
}

/// Errors specific to the execution coordinator.
enum ISHCoordinatorError: Error, LocalizedError {
    case kernelNotBooted
    case noSession

    var errorDescription: String? {
        switch self {
        case .kernelNotBooted: return "iSH kernel is not booted"
        case .noSession: return "No session ID provided"
        }
    }
}

/// Each command runs in its own shell, with separate pipes and a filesystem
/// context. Track live processes by session so Stop can target them without
/// serializing parallel commands in the same workspace.
actor ISHExecutionCoordinator {
    static let shared = ISHExecutionCoordinator()

    /// Killing a process group scans the kernel PID table under pids_lock.
    /// Serialize these scans off the main thread to avoid blocking the UI.
    static let killQueue = DispatchQueue(label: "com.psyche.ish.killpg", qos: .userInitiated)

    /// Limit the in-memory output retained on timeout. The caller separately
    /// truncates the head and tail for the model context.
    static let kMaxPartialOutputChars = 256_000

    // MARK: - State

    /// Tracks the most recently mounted session — kept for backward compat
    /// with consumers that still rely on `mountedSessionIdSnapshot`. Once the
    /// change-event tracker is fully migrated to fs_context based routing
    /// this field can go away.
    private(set) var mountedSessionId: String? {
        didSet {
            Self.mountedSidLock.lock()
            Self.mountedSidStorage = mountedSessionId
            Self.mountedSidLock.unlock()
        }
    }

    // Both Stop paths read the same registration, without an actor hop.
    private static let commands = ISHShellRegistry()

    /// Set of sessions for which the static (memory/skills/shared/external)
    /// mount layer has been initialized. The per-session 4 buckets are now
    /// handled by PsycheFsRouter's hook, not by bind_mount, so they don't
    /// need to be re-mounted on session switch.
    private var staticMountsInitialized: Set<String> = []

    /// Maps linux mount paths (e.g. "/var/psyche/memory") to their host
    /// persistent URLs. Holds only the static (global) mounts and external
    /// folders today. Per-session buckets are no longer in this map; use
    /// PsycheFsRouter to resolve their host paths.
    private var mountedPaths: [String: URL] = [:]

    // MARK: - Public API

    nonisolated static func reserve(sessionId: String, ownerId: String?) -> ISHShellRegistry.Command {
        commands.reserve(sessionId: sessionId, ownerId: ownerId)
    }

    /// Arm Stop and the deadline without waiting for a blocked mount actor.
    nonisolated func execute(
        sessionId: String,
        command: String,
        timeout: TimeInterval?,
        ownerId: String? = nil,
        reservation: ISHShellRegistry.Command? = nil,
        lineCallback: @escaping (String) -> Void,
        pidCallback: @escaping (Int32) -> Void
    ) async throws -> ISHCommandResult {
        let launch = reservation ?? Self.commands.command(sessionId: sessionId, ownerId: ownerId)
        guard ISHKernel.shared.isBooted, !Task.isCancelled else {
            _ = launch.claim()
            try Task.checkCancellation()
            throw ISHCoordinatorError.kernelNotBooted
        }
        return try await runCommand(sessionId: sessionId, launch: launch, command: command,
                                    timeout: timeout, lineCallback: lineCallback, pidCallback: pidCallback)
    }

    private func prepareLaunch(_ sessionId: String, launch: ISHShellRegistry.Command) -> UInt64? {
        guard launch.isRunning else { return nil }
        guard ensureStaticMountsInitialized(for: sessionId), launch.isRunning else { return nil }
        mountedSessionId = sessionId
        return PsycheFsRouter.shared.context(for: sessionId)
    }

    /// Called from loadSession() for UI readiness. Per-session buckets are
    /// routed by PsycheFsRouter's hook now (no bind-mount swap needed), so
    /// this just kicks off the one-time static mount layer and remembers
    /// the most-recently-active session for backward-compat consumers.
    @discardableResult
    func mountForSession(_ sessionId: String) -> Bool {
        // [MOUNT-DIAG] So we can see the exact ordering between session load
        // and the deferred external-mount snapshot apply.
        let booted = ISHKernel.shared.isBooted
        let snapCount = Self.getExternalMountSnapshot().count
        logger.info("MOUNT-DIAG mountForSession-entry sid=\(sessionId) booted=\(booted) externalSnapshotCount=\(snapCount) staticInit=\(self.staticMountsInitialized.count)")
        guard booted else {
            logger.warning("MOUNT mountForSession(\(sessionId)) skipped — kernel not booted")
            mountedSessionId = nil
            return false
        }
        _ = PsycheFsRouter.shared.context(for: sessionId)
        guard ensureStaticMountsInitialized(for: sessionId) else { return false }
        mountedSessionId = sessionId
        return true
    }

    /// Ensure the static mount layer (memory/skills/shared + external folders)
    /// is in place. Safe to call repeatedly; idempotent at the iSH kernel level.
    @discardableResult
    func ensureMounted(for sessionId: String) -> Bool {
        guard ISHKernel.shared.isBooted else {
            logger.warning("MOUNT ensureMounted(\(sessionId)) skipped — kernel not booted")
            return false
        }
        guard ensureStaticMountsInitialized(for: sessionId) else { return false }
        if mountedSessionId == nil { mountedSessionId = sessionId }
        return true
    }

    private func ensureStaticMountsInitialized(for sessionId: String) -> Bool {
        // Static mounts are session-independent, but performMount needs a sid
        // to log against; once the first session has initialized them, all
        // others are no-ops. The per-session buckets are NOT touched here —
        // they're hooked by PsycheFsRouter.
        if !staticMountsInitialized.isEmpty { return true }
        guard performMount(sessionId) else {
            logger.error("MOUNT incomplete, will retry on next request")
            return false
        }
        staticMountsInitialized.insert(sessionId)
        return true
    }

    #if DEBUG
    /// DEBUG-only snapshot of the current mount table, for diagnostic logging
    /// from call sites that need to print mount state.
    func debugMountSnapshot() -> (sessionId: String?, paths: [String: URL]) {
        return (mountedSessionId, mountedPaths)
    }
    #endif

    /// Resolve a Linux path under /var/psyche/ to its current host URL.
    ///
    /// PsycheFsRouter is consulted FIRST, before the static bind-mount table:
    ///  - For a legacy session with no Bot binding, the router returns nil for
    ///    `/var/psyche/memory` and `/var/psyche/shared`, so those paths fall
    ///    through to the global `mountedPaths` exactly as before.
    ///  - For a Bot-bound session, the router returns that Bot's isolated
    ///    `memory` / `workspace` / `browser` / `private_shared`, so
    ///    `file_read` / `file_write` / `file_edit` see the same host paths as
    ///    iSH `shell_execute` and can never read or write the global dirs.
    /// Per-session lookups need a sessionId because the router routes by
    /// fs_context; pass it via `sessionId` for those paths.
    func hostURL(for linuxPath: String, sessionId: String? = nil) -> URL? {
        if let sid = sessionId ?? mountedSessionId,
           let url = PsycheFsRouter.shared.hostURL(forGuest: linuxPath, sid: sid) {
            return url
        }
        for (prefix, hostBase) in mountedPaths {
            if linuxPath == prefix {
                return hostBase
            }
            if linuxPath.hasPrefix(prefix + "/") {
                let sub = String(linuxPath.dropFirst(prefix.count + 1))
                return hostBase.appendingPathComponent(sub)
            }
        }
        return nil
    }

    /// Kill all currently-running commands across every session. Kept as the
    /// "broad stop" used by emergency cancel paths.
    func stopCurrentCommand() {
        Self.signal(Self.commands.targets(sessionId: nil, ownerId: nil))
    }

    /// Kill commands filed under one workspace, including sibling agents.
    func stopCurrentCommand(sessionId: String) {
        Self.signal(Self.commands.targets(sessionId: sessionId, ownerId: nil))
    }

    /// Drop in-flight state when a session is deleted/cleared. Does not kill
    /// processes — the caller should stopCurrentCommand(sessionId:) first if
    /// it wants a hard stop.
    func sessionDidTerminate(sessionId: String) {
        Self.commands.forget(sessionId: sessionId)
        staticMountsInitialized.remove(sessionId)
        if mountedSessionId == sessionId { mountedSessionId = nil }
    }

    // MARK: - Private

    /// Bridge ISHShellExecutor's callback API to async/await.
    nonisolated private func runCommand(
        sessionId: String,
        launch: ISHShellRegistry.Command,
        command: String,
        timeout: TimeInterval?,
        lineCallback: @escaping (String) -> Void,
        pidCallback: @escaping (Int32) -> Void
    ) async throws -> ISHCommandResult {
        let effectiveTimeout = timeout ?? 300 // 5 minute default

        return try await withCheckedThrowingContinuation { continuation in
            let process = ISHShellProcess()
            // [T-ish-shell-timeout-preserve-output] Mirror every line the
            // command emits, so a timeout can hand back what it actually
            // printed instead of only announcing that it died.
            //
            // The timeout path cannot read the executor's own buffer: its
            // `ISHShellExecutionResult` is built by the completion callback,
            // which by definition never runs for a command we killed. But the
            // line callback has already delivered every one of those lines, so
            // keeping a copy here costs one append per line and needs no new
            // plumbing through ISHShellExecutor.
            //
            // Locked, not a bare `var`: lines arrive on the MAIN queue
            // (ISHShellExecutor dispatches them there) while the timeout body
            // runs on a utility queue, so the two genuinely race. The lock is a
            // per-call local, so there is no cross-command contention.
            let partialLock = NSLock()
            var partial = ISHShellOutputTail(limit: Self.kMaxPartialOutputChars)

            func recordPartial(_ line: String) {
                partialLock.lock()
                defer { partialLock.unlock() }
                partial.append(line)
            }

            /// Take a copy-on-write snapshot under the lock. Joining the
            /// retained lines must not hold up the main queue.
            func partialSnapshot() -> (text: String, truncated: Bool) {
                partialLock.lock()
                let retained = partial
                partialLock.unlock()
                return retained.snapshot()
            }

            /// Hand back what the command printed, then why the transcript
            /// stops. The notice goes AFTER the output: the model reads in
            /// order, and the last thing it should see is why it ends.
            /// [T-ish-shell-timeout-preserve-output]
            func outputEndingWith(_ notice: String, emptyNotice: String) -> String {
                let snapshot = partialSnapshot()
                if snapshot.text.isEmpty { return emptyNotice }
                // The dropped part is the OLDEST output, so say so where it
                // would have been: above what was kept.
                let kept = snapshot.truncated
                    ? "[Earlier output beyond the last \(Self.kMaxPartialOutputChars) chars was dropped]\n\n" + snapshot.text
                    : snapshot.text
                return kept + "\n\n" + notice
            }

            // [T-shell-stop-abandon] Stop sends the kill, but a task blocked
            // inside a host syscall (an iCloud / File Provider folder waiting
            // to sync) cannot act on it until that call returns - possibly
            // never. Waiting for its exit left the tool "running" with a
            // Stop button that did nothing. Stop therefore also arms this:
            // if the command has not exited `stopAbandonGrace` after the
            // kill, the tool gets its result now and the process is left
            // behind (its reader context is released so it does not leak).
            func abandon() {
                guard launch.claim(cancelled: true) else { return }
                let pid = launch.pid
                pidCallback(0)
                if pid == 0 {
                    continuation.resume(returning: ISHCommandResult(output: "[Stopped by user during launch]", exitCode: -1))
                    return
                }
                let notice = "[Stopped by user. The command did not exit within \(Int(Self.stopAbandonGrace))s of the stop signal - it is probably blocked in file I/O (for example an iCloud folder waiting to sync) - so Psyche stopped waiting for it.]"
                let output = outputEndingWith(notice, emptyNotice: notice)
                logger.warning("[ShellStop] abandoned pid=\(pid) sid=\(sessionId.prefix(8)) — no exit \(Self.stopAbandonGrace)s after stop")
                continuation.resume(returning: ISHCommandResult(output: output, exitCode: -1))
                Self.killQueue.async { ISHShellExecutor.stopProcess(process, finalize: true) }
            }

            // Timeout safety net. Return from the continuation body immediately:
            // a synchronous mount or exec here would delay delivery of the result.
            let armed = launch.arm(timeout: effectiveTimeout, abandon: abandon, stop: {
                Self.killQueue.async { ISHShellExecutor.stopProcess(process, finalize: false) }
            }) {
                guard launch.claim(cancelled: true) else { return }
                let pid = launch.pid
                // [T-shell-stop-abandon] The tool gets its result FIRST; the
                // kill follows on killQueue. killProcessGroup takes the
                // kernel's pids_lock and can block for an unbounded time, and
                // killQueue is serial - doing the kill before the resume (and
                // scheduling this on killQueue at all) let one blocked kill
                // hold every later timeout and Stop behind it, so a command
                // stuck in host I/O outlived its own timeout.
                pidCallback(0)
                let notice = "[Command timed out after \(Int(effectiveTimeout))s"
                let timedOutput = outputEndingWith(
                    notice + " — above is partial output captured before the timeout]",
                    emptyNotice: notice + " with no output captured]")
                logger.warning("Command timed out after \(effectiveTimeout)s — killing process group pid=\(pid), preserving \(timedOutput.count) chars of output")
                continuation.resume(returning: ISHCommandResult(output: timedOutput, exitCode: -1))
                if pid > 0 {
                    Self.killQueue.async { ISHShellExecutor.stopProcess(process, finalize: true) }
                }
            }
            guard armed else { return }
            Task {
                guard let fsContext = await self.prepareLaunch(sessionId, launch: launch) else {
                    guard launch.claim() else { return }
                    continuation.resume(returning: ISHCommandResult(output: "Error: iSH filesystem mount incomplete", exitCode: -1))
                    return
                }
                guard launch.isRunning else { return }
                // Load user-defined env vars (nonisolated, reads from disk + Keychain)
                let customEnv = EnvVarStore.allAsDict()

                // Feed the command as a script via stdin pipe to /bin/sh.
                // This avoids shell quoting issues with multi-line or special-char commands.
                // The command runs inside a subshell with stdin redirected to /dev/null,
                // so child processes (e.g. stdio MCP servers) get immediate EOF instead of
                // inheriting the spent pipe and hanging forever. Pipe input within the
                // command (e.g. echo "data" | cmd) still works because the shell creates
                // new pipes that override the subshell's fd 0.
                //
                // The `{ exec 0</dev/null; } 2>/dev/null` form only silences stderr for the
                // exec builtin itself (in case /dev/null is missing from meta.db), without
                // persistently redirecting the subshell's fd 2 — the command's own stderr
                // must still reach us so `--help` text and error messages are captured.
                // [T-heredoc-trailing-newline] The command is wrapped in a subshell and
                // must be followed by a NEWLINE before the closing `)`. Without it, a
                // command ending in a heredoc terminator (…\nEOF) becomes `…\nEOF)` —
                // the `)` glued onto the terminator line, so ash never recognises the
                // terminator and fails deterministically with
                // `unexpected end of file (expecting ")")`. A newline puts the closing
                // `)` on its own line; it is a no-op for every other command.
                let scriptContent = "cd /root\n({ exec 0</dev/null; } 2>/dev/null || true; \(command)\n)\n"
                let stdinData = scriptContent.data(using: .utf8)

                guard launch.isRunning else { return }
                let pid = ISHShellExecutor.executeExecutable(
                    "/bin/sh",
                    arguments: nil,
                    // [T-envvar-disable] Always the current set, even empty. The
                    // executor adds nothing for nil today (no fallback to the
                    // kernel's terminal environment), but an explicit dictionary
                    // keeps "exactly the enabled variables" independent of that.
                    environment: customEnv,
                    stdinData: stdinData,
                    fsContext: fsContext,
                    process: process,
                    lineCallback: { line, _ in
                        guard launch.isRunning else { return }
                        recordPartial(line)
                        lineCallback(line)
                    }, completion: { result in
                        guard launch.claim() else { return }
                        var output = result.output
                        let errOutput = result.errorOutput
                        if !errOutput.isEmpty {
                            output += (output.isEmpty ? "" : "\n") + errOutput
                        }

                        if result.exitCode != 0 && !output.contains("exit code") {
                            output += "\n(exit code: \(result.exitCode))"
                        }

                        let whitespace = CharacterSet.whitespacesAndNewlines
                        if output.unicodeScalars.allSatisfy({ whitespace.contains($0) }) {
                            output = "(command completed with no output)"
                        }

                        logger.info("Command completed. Exit code: \(result.exitCode), output: \(output.utf8.count) bytes")
                        continuation.resume(returning: ISHCommandResult(output: output, exitCode: Int(result.exitCode)))
                    })

                if pid <= 0 {
                    guard launch.claim() else { return }
                    let errorMsg: String
                    switch ISHShellExecutorError(rawValue: Int(pid)) {
                    case .processCreationFailed:
                        errorMsg = "Failed to create process"
                    case .execFailed:
                        errorMsg = "Failed to execute command"
                    case .timeout:
                        errorMsg = "Command timed out"
                    case .cancelled:
                        errorMsg = "Command cancelled"
                    default:
                        errorMsg = "Execution error (code: \(pid))"
                    }
                    logger.error("ISHShellExecutor failed: \(errorMsg)")
                    continuation.resume(returning: ISHCommandResult(output: "Error: \(errorMsg)", exitCode: -1))
                    return
                }

                switch launch.publish(pid: pid) {
                case .running: pidCallback(pid)
                case .cancelled:
                    Self.killQueue.async { ISHShellExecutor.stopProcess(process, finalize: true) }
                case .finished: break
                }
            }
        }
    }

    // MARK: - Mounts

    private func performMount(_ sid: String) -> Bool {
        let mountStart = CFAbsoluteTimeGetCurrent()
        let fm = FileManager.default

        logger.info("MOUNT START for session \(sid)")

        // [MOUNT-DIAG] Capture external-snapshot state as performMount sees it.
        // If this prints 0 entries on a cold launch where the user has mounts
        // configured, the cold-start race is confirmed: performMount ran
        // before MountedFoldersManager.activateAll's resolve task pushed the
        // snapshot. The subsequent applyExternalMountSnapshot() (kicked from
        // pushExternalMountSnapshot once resolve finishes) should fix it up.
        let extSnap = Self.getExternalMountSnapshot()
        let booted = ISHKernel.shared.isBooted
        logger.info("MOUNT-DIAG performMount-entry sid=\(sid) booted=\(booted) snapshotCount=\(extSnap.count) staticInit=\(self.staticMountsInitialized.count)")

        // Ensure parent dirs exist in meta.db
        guard RootfsManager.shared.ensureFakefsMetadata(for: AIChatViewModel.psycheLinuxBaseDir, isDirectory: true) else { return false }

        // Only the global (cross-session) directories are bind-mounted here.
        // The per-session buckets (offloads/attachments/workspace/browser) are
        // routed dynamically by PsycheFsRouter's path-translate hook based on
        // the calling task's fs_context, so they don't need a static mount and
        // don't need to be swapped on session change.
        let subdirs: [(persistDir: URL, linuxDir: String)] = [
            (AIChatViewModel.psycheMemoryPersistentDir, AIChatViewModel.psycheMemoryLinuxDir),
            (AIChatViewModel.psycheSkillsPersistentDir, AIChatViewModel.psycheSkillsLinuxDir),
            (AIChatViewModel.psycheSharedPersistentDir, AIChatViewModel.psycheSharedLinuxDir),
            (AIChatViewModel.psycheMcpServersPersistentDir, AIChatViewModel.psycheMcpServersLinuxDir),
        ]

        for (idx, (persistDir, linuxDir)) in subdirs.enumerated() {
            logger.info("MOUNT [\(idx)] === Mounting subdir ===")
            logger.info("MOUNT [\(idx)] linuxDir        = \"\(linuxDir)\"")
            logger.info("MOUNT [\(idx)] linuxDir.count  = \(linuxDir.count)")
            logger.info("MOUNT [\(idx)] linuxDir bytes  = \(Array(linuxDir.utf8).map { String(format: "%02x", $0) }.joined(separator: " "))")
            logger.info("MOUNT [\(idx)] persistDir      = \"\(persistDir.path)\"")
            logger.info("MOUNT [\(idx)] persistDir.count= \(persistDir.path.count)")

            // Ensure persistent directory exists on host
            do { try fm.createDirectory(at: persistDir, withIntermediateDirectories: true) }
            catch {
                logger.error("MOUNT cannot create \(persistDir.path): \(error)")
                return false
            }

            // Remove old data directory or stale symlink so fakefs_bind_mount can succeed.
            // We must clear the path at data/<linuxDir> so that the C layer can create
            // a symlink there pointing to persistDir.
            if let hostDir = resolveHostPath(linuxDir) {
                logger.info("MOUNT [\(idx)] resolved hostDir = \"\(hostDir.path)\"")
                // Use lstat (not stat) so we can distinguish symlinks from directories.
                // FileManager.attributesOfItem follows symlinks, which breaks detection.
                var lstatBuf = stat()
                let lstatOk = lstat(hostDir.path, &lstatBuf) == 0

                if lstatOk && (lstatBuf.st_mode & S_IFMT) == S_IFLNK {
                    // It's a symlink — check if it resolves to the right place.
                    // Use resolvingSymlinksInPath on both sides to normalize aliases
                    // (e.g. GroupContainersAlias vs "Group Containers" on iOS).
                    let resolvedDest = hostDir.resolvingSymlinksInPath().standardized.path
                    let expectedDest = persistDir.resolvingSymlinksInPath().standardized.path
                    if resolvedDest != expectedDest {
                        logger.info("MOUNT [\(idx)] removing stale symlink (resolved to \(resolvedDest), expected \(expectedDest))")
                        unlink(hostDir.path)
                    } else {
                        logger.info("MOUNT [\(idx)] symlink already correct, skipping removal")
                    }
                } else if lstatOk {
                    // Real file or directory — migrate contents to persistent storage, then remove
                    let isDir = (lstatBuf.st_mode & S_IFMT) == S_IFDIR
                    if isDir {
                        logger.info("MOUNT [\(idx)] migrating real dir to persistDir")
                        if let enumerator = fm.enumerator(at: hostDir, includingPropertiesForKeys: nil, options: []) {
                            while let srcURL = enumerator.nextObject() as? URL {
                                let rel = srcURL.path.replacingOccurrences(of: hostDir.path, with: "")
                                let dstURL = persistDir.appendingPathComponent(rel)
                                if !fm.fileExists(atPath: dstURL.path) {
                                    try? fm.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                                    try? fm.copyItem(at: srcURL, to: dstURL)
                                }
                            }
                        }
                    }
                    // Force-remove whatever is at hostDir (file, dir, or non-empty dir)
                    // Safety: only remove paths under data/var/psyche/ to avoid accidentally
                    // deleting other fakefs directories (e.g. data/dev/) due to path bugs.
                    let dataVarPsyche = RootfsManager.shared.dataPath.appendingPathComponent("var/psyche").path
                    guard hostDir.path.hasPrefix(dataVarPsyche) else {
                        logger.error("MOUNT [\(idx)] SAFETY: refusing removeItem outside var/psyche: \(hostDir.path)")
                        return false
                    }
                    let kind = isDir ? "dir" : "file"
                    logger.info("MOUNT [\(idx)] removing real \(kind) at \(hostDir.path)")
                    do {
                        try fm.removeItem(at: hostDir)
                    } catch {
                        logger.error("MOUNT [\(idx)] removeItem failed: \(error.localizedDescription)")
                    }
                }
            }

            // Bind mount: creates symlink in data/ pointing to persistDir
            // Log files in the persistent directory before bind mount
            let persistContents = (try? fm.contentsOfDirectory(atPath: persistDir.path)) ?? []
            logger.info("MOUNT [\(idx)] persistDir has \(persistContents.count) items: \(persistContents.joined(separator: ", "))")

            logger.info("MOUNT [\(idx)] calling bindMountPath(\"\(linuxDir)\", toHostPath: \"\(persistDir.path)\")")
            let err = ISHKernel.shared.bindMountPath(linuxDir, toHostPath: persistDir.path)
            if err < 0 {
                logger.error("MOUNT [\(idx)] bind mount FAILED: \(linuxDir) -> \(persistDir.path) err=\(err)")
                return false
            } else {
                logger.info("MOUNT [\(idx)] bind mount OK: \(linuxDir) -> \(persistDir.path)")

                // Verify: list files visible via the host symlink path after mount
                if let hostDir = resolveHostPath(linuxDir) {
                    // Check what the symlink points to
                    var lstatBuf2 = stat()
                    if lstat(hostDir.path, &lstatBuf2) == 0 && (lstatBuf2.st_mode & S_IFMT) == S_IFLNK {
                        let symlinkTarget = try? fm.destinationOfSymbolicLink(atPath: hostDir.path)
                        logger.info("MOUNT [\(idx)] symlink at \(hostDir.path) -> \(symlinkTarget ?? "nil")")
                    } else {
                        logger.info("MOUNT [\(idx)] hostDir \(hostDir.path) is NOT a symlink (or doesn't exist)")
                    }
                    let hostContents = (try? fm.contentsOfDirectory(atPath: hostDir.path)) ?? []
                    logger.info("MOUNT [\(idx)] hostDir after mount has \(hostContents.count) items: \(hostContents.joined(separator: ", "))")
                }

                // Register existing files in meta.db so iSH fakefs can see them (recursive)
                let metaStart = CFAbsoluteTimeGetCurrent()
                let registered = registerFakefsMetadataRecursively(for: persistDir, linuxPrefix: linuxDir)
                // registerTree always visits the root, even for an empty directory.
                guard registered > 0 else {
                    mountedPaths.removeValue(forKey: linuxDir)
                    return false
                }
                mountedPaths[linuxDir] = persistDir
                let metaMs = (CFAbsoluteTimeGetCurrent() - metaStart) * 1000
                logger.info("MOUNT [\(idx)] registered \(registered) meta.db entries (batch) in \(String(format: "%.1f", metaMs))ms")
            }
        }

        // After session-scoped mounts, also bind-mount every user-mounted
        // external folder (see MountedFoldersManager) so iSH shell can read/write
        // them just like /var/psyche/shared.
        guard mountExternalFoldersLocked() else { return false }

        let elapsed = (CFAbsoluteTimeGetCurrent() - mountStart) * 1000
        logger.info("MOUNT bind-mounted \(subdirs.count) dirs for session \(sid) in \(String(format: "%.1f", elapsed))ms")
        return true
    }

    /// One entry in an external-folder mount snapshot.
    struct ExternalMountSpec: Sendable {
        let linuxDir: String
        let hostPath: String
        /// When true, iSH will expose this mount as a read-only directory
        /// (mode 0555), so shell writes fail with EACCES.
        let readOnly: Bool
    }

    /// Thread-safe shared snapshot of external-folder mounts. Written by
    /// MountedFoldersManager (main actor) and read by the coordinator actor
    /// during `performMount`. Using a lock instead of actor-isolated state
    /// avoids cross-actor hops during synchronous mount code.
    private static let externalMountLock = NSLock()
    nonisolated(unsafe) private static var externalMountSnapshotStorage: [ExternalMountSpec] = []

    /// Lock-protected mirror of `mountedSessionId`, kept in sync by the
    /// actor's `didSet` observer. Exposed via `mountedSessionIdSnapshot` so
    /// callers running on other actors (e.g. `BrowserUseOffloadBridge` on the
    /// main actor) can read the current mount owner without awaiting this
    /// actor. Without this, every cross-actor peek was a suspension point
    /// that serialized behind whatever was queued on the coordinator —
    /// which, during shell execution, is a continuation parked on the
    /// main-queue completion hop, starving the bridge's MainActor task.
    private static let mountedSidLock = NSLock()
    nonisolated(unsafe) private static var mountedSidStorage: String?

    // MARK: - [T-shell-stop-abandon] Nonisolated Stop

    static let stopAbandonGrace: TimeInterval = 3

    nonisolated static func hasStoppableCommand(sessionId: String, ownerId: String?) -> Bool {
        commands.hasRunning(sessionId: sessionId, ownerId: ownerId)
    }

    /// [T-shell-stop-blocked-by-actor] The kernel's pids_lock can block.
    /// Neither the UI nor the coordinator should queue behind a signal.
    nonisolated private static func signal(_ targets: [ISHShellRegistry.Target]) {
        // Latch cancellation synchronously, including when pid is still 0.
        // The registered stop closure queues the potentially blocking signal.
        for target in targets { target.stop() }
    }

    /// Snapshot once so a new command in the same workspace cannot be swept
    /// into the grace period after Stop has picked the processes to signal.
    @discardableResult
    nonisolated static func stopAllNonisolated(sessionId: String? = nil, ownerId: String? = nil) -> Int {
        let pending = commands.targets(sessionId: sessionId, ownerId: ownerId)
        guard !pending.isEmpty else { return 0 }
        signal(pending)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + stopAbandonGrace) {
            for entry in pending { entry.abandon() }
        }
        return pending.count
    }

    /// Read the current mount owner without an actor hop. Safe to call from
    /// any thread. Returns nil when no session is mounted (kernel not booted
    /// or session just terminated).
    nonisolated static var mountedSessionIdSnapshot: String? {
        mountedSidLock.lock()
        defer { mountedSidLock.unlock() }
        return mountedSidStorage
    }

    /// [T-browser-pool-caller-session] The chat that issued an offloaded CLI
    /// command, from the fs_context its task group was stamped with
    /// (`noff_current_fs_context()` on the handler's guest thread).
    ///
    /// `mountedSessionIdSnapshot` is only the most recently mounted session:
    /// shells from different chats run concurrently (see `execute`), so it
    /// names whichever chat started a command last, not the caller. Falls back
    /// to it only when the command carries no fs_context (interactive terminal).
    nonisolated static func callerSessionId(fsContext: UInt64) -> (sid: String?, source: String) {
        if let sid = PsycheFsRouter.shared.sid(for: fsContext) { return (sid, "fs_context") }
        return (mountedSessionIdSnapshot, fsContext == 0 ? "mounted (no fs_context)" : "mounted (unknown fs_context)")
    }

    static func setExternalMountSnapshot(_ snapshot: [ExternalMountSpec]) {
        externalMountLock.lock()
        externalMountSnapshotStorage = snapshot
        externalMountLock.unlock()
    }

    private static func getExternalMountSnapshot() -> [ExternalMountSpec] {
        externalMountLock.lock()
        defer { externalMountLock.unlock() }
        return externalMountSnapshotStorage
    }

    /// Tracks the set of external-folder linux paths currently bind-mounted so
    /// we can unbind stale ones when the user renames or removes a mount.
    private var externalMountLinuxPaths: Set<String> = []

    /// Apply the current shared snapshot to the kernel bind-mount table.
    /// Called by MountedFoldersManager after it updates the shared snapshot.
    /// No-op if kernel not booted (the snapshot will be applied on the next
    /// performMount when shell execution begins).
    func applyExternalMountSnapshot() {
        // [MOUNT-DIAG] Caller-side dump so we can see exactly what state the
        // coordinator was in when MountedFoldersManager pushed a snapshot —
        // particularly whether the kernel had booted by the time we got
        // here (vs the push falling on deaf ears at cold start).
        let snapshot = Self.getExternalMountSnapshot()
        let booted = ISHKernel.shared.isBooted
        logger.info("MOUNT-DIAG apply-entry snapshotCount=\(snapshot.count) booted=\(booted) staticInit=\(self.staticMountsInitialized.count) currentLinuxPaths=\(self.externalMountLinuxPaths.sorted())")
        for (i, e) in snapshot.enumerated() {
            logger.info("MOUNT-DIAG apply-entry [\(i)] \(e.linuxDir) -> \(e.hostPath) (ro=\(e.readOnly))")
        }
        guard booted else {
            logger.info("MOUNT external: kernel not booted, will apply snapshot on next performMount")
            return
        }
        if !mountExternalFoldersLocked() { staticMountsInitialized.removeAll() }
    }

    /// Internal: actually perform the external-folder bind mounts.
    /// Reconciles the bind-mount table against the shared snapshot —
    /// unbinds stale ones, binds new ones, updates changed host paths.
    /// Caller guarantees kernel is booted.
    private func mountExternalFoldersLocked() -> Bool {
        let snapshot = Self.getExternalMountSnapshot()
        logger.info("MOUNT external: applying snapshot with \(snapshot.count) entries")
        let desiredPaths = Set(snapshot.map(\.linuxDir))

        // Unbind any stale external mounts (renamed or removed entries).
        for stale in externalMountLinuxPaths.subtracting(desiredPaths) {
            let err = ISHKernel.shared.bindUnmountPath(stale)
            if err < 0 {
                logger.warning("MOUNT external: bindUnmountPath(\(stale)) err=\(err)")
            } else {
                logger.info("MOUNT external: unbound stale \(stale)")
            }
            mountedPaths.removeValue(forKey: stale)
        }
        externalMountLinuxPaths = desiredPaths

        guard !snapshot.isEmpty else { return true }

        // Ensure the parent /var/psyche/mounts dir exists in meta.db so fakefs
        // can list it.
        guard RootfsManager.shared.ensureFakefsMetadata(for: AIChatViewModel.psycheMountsLinuxDir, isDirectory: true) else { return false }
        var complete = true

        for (idx, entry) in snapshot.enumerated() {
            logger.info("MOUNT external [\(idx)] \(entry.linuxDir) -> \(entry.hostPath) (ro=\(entry.readOnly))")

            // [MOUNT-DIAG] Verify the host path is reachable from this process
            // BEFORE asking the kernel to bind it. Reports stat result + iCloud
            // FileProvider container state — common failure shapes:
            //   - ENOENT: bookmark resolved to a path that no longer exists
            //   - EPERM: security scope wasn't acquired (or expired)
            //   - EACCES: scope acquired but parent dir not readable yet (XPC
            //             still warming up after cold start)
            var hostStat = stat()
            let statRC = stat(entry.hostPath, &hostStat)
            if statRC == 0 {
                let isDir = (hostStat.st_mode & S_IFMT) == S_IFDIR
                logger.info("MOUNT-DIAG host-pre-check [\(idx)] OK isDir=\(isDir) mode=0o\(String(hostStat.st_mode & 0o777, radix: 8)) size=\(hostStat.st_size)")
            } else {
                let errStr = String(cString: strerror(errno))
                logger.error("MOUNT-DIAG host-pre-check [\(idx)] stat() FAILED errno=\(errno) (\(errStr)) — host path unreachable from app sandbox; bind will likely still 'succeed' but reads will fail")
            }

            let bindStart = CFAbsoluteTimeGetCurrent()
            let err = ISHKernel.shared.bindMountPath(
                entry.linuxDir,
                toHostPath: entry.hostPath,
                readOnly: entry.readOnly
            )
            let bindMs = (CFAbsoluteTimeGetCurrent() - bindStart) * 1000
            if err < 0 {
                logger.error("MOUNT external [\(idx)] bind mount FAILED err=\(err) bindMs=\(String(format: "%.1f", bindMs))")
                mountedPaths.removeValue(forKey: entry.linuxDir)
                complete = false
                continue
            }
            logger.info("MOUNT-DIAG bind [\(idx)] OK err=\(err) bindMs=\(String(format: "%.1f", bindMs))")

            // Register the top-level mount dir in meta.db. We deliberately do
            // NOT enumerate + register every file recursively: external vaults
            // can be huge, and fakefs auto-creates inodes on demand via
            // bind_mount_ensure_inode() when the shell actually touches a path.
            guard RootfsManager.shared.ensureFakefsMetadata(for: entry.linuxDir, isDirectory: true, includingParents: false) else {
                mountedPaths.removeValue(forKey: entry.linuxDir)
                complete = false
                continue
            }
            mountedPaths[entry.linuxDir] = URL(fileURLWithPath: entry.hostPath)

            // [MOUNT-DIAG] Post-bind verification: try to list one host-path
            // entry. If this comes back empty/fails after a successful stat
            // above, the security scope likely lapsed between resolve and bind.
            if let urls = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: entry.hostPath), includingPropertiesForKeys: nil) {
                let names = urls.prefix(3).map { $0.lastPathComponent }
                logger.info("MOUNT-DIAG host-post-check [\(idx)] readable, \(urls.count) entries — sample: \(names)")
            } else {
                logger.error("MOUNT-DIAG host-post-check [\(idx)] contentsOfDirectory FAILED — host scope likely not held; iSH `ls` will return empty")
            }
        }

        if complete { logger.info("MOUNT external: bind-mounted \(snapshot.count) external folder(s)") }
        return complete
    }

    // MARK: - Host paths and fakefs metadata

    private func resolveHostPath(_ linuxPath: String) -> URL? {
        guard linuxPath.hasPrefix("/"), !linuxPath.contains("..") else { return nil }
        let relative = String(linuxPath.dropFirst())
        if relative.isEmpty {
            return RootfsManager.shared.dataPath
        }
        return RootfsManager.shared.dataPath.appendingPathComponent(relative)
    }

    /// Mount and skill restore share a bounded walk. Preserve all guest
    /// modes, skip hidden files and count checked entries, including the root.
    @discardableResult
    func registerFakefsMetadataRecursively(for hostDir: URL, linuxPrefix: String) -> Int {
        do {
            let report = try RootfsManager.shared.fakeFSMetadata.registerTree(
                at: hostDir, linuxPrefix: linuxPrefix, skippingHidden: true, updatingModes: false
            )
            logger.info("MOUNT metadata: \(report.checked) checked, \(report.inserted) inserted")
            return report.checked
        } catch {
            logger.warning("MOUNT metadata registration failed: \(error)")
            return 0
        }
    }
}
