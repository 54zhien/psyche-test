import SwiftUI
import UIKit

struct ISHTerminalView: View {
    var sessionId: String? = nil
    var showCloseButton: Bool = false
    var initCommand: String? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = ISHTerminalViewModel()
    @State private var showFileBrowser = false
    @State private var showRootfsManagement = false
    @State private var ctrlActive = false
    @State private var keyboardActive = true
    /// Whether the software keyboard is currently visible (separate from first
    /// responder state). On Mac Catalyst or iPad with external keyboard, the
    /// software keyboard can be hidden while the input view remains first
    /// responder and continues to receive hardware key events.
    @State private var softwareKeyboardVisible = false
    /// URL captured from an OSC `PsycheOpenURL` marker emitted by
    /// /usr/local/bin/psyche-open — presented in an in-app WKWebView sheet.
    @State private var linkPreviewURL: URL?
    /// Track whether a sheet is presented so we can resign first responder
    /// and stop fighting with text fields inside the sheet.
    private var isSheetPresented: Bool { showFileBrowser || showRootfsManagement }

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                TerminalCanvasView(
                    emulator: viewModel.emulator,
                    onResize: { cols, rows in
                        viewModel.handleResize(cols: cols, rows: rows)
                    },
                    onPaste: { data in
                        viewModel.sendInput(data)
                    },
                    onTap: {
                        // Toggle the keyboard. Mirrors TerminalKeyboardAccessory's
                        // Show/Hide button: if visible, hide; if hidden but input
                        // view is still first responder (external keyboard / user
                        // swiped it away), toggle off-then-on to force a fresh
                        // becomeFirstResponder cycle; otherwise just activate.
                        if softwareKeyboardVisible {
                            keyboardActive = false
                        } else if keyboardActive {
                            keyboardActive = false
                            DispatchQueue.main.async { keyboardActive = true }
                        } else {
                            keyboardActive = true
                        }
                    },
                    onDoubleTap: {
                        viewModel.sendInput(Data([0x09]))
                    }
                )

                // Invisible keyboard input capture
                TerminalInputView(
                    onInput: { data in viewModel.sendInput(data) },
                    applicationCursorKeys: viewModel.emulator.applicationCursorKeys,
                    isActive: $keyboardActive,
                    ctrlActive: $ctrlActive,
                    isTerminalVisible: !isSheetPresented
                )
                .frame(width: 1, height: 1)
                .opacity(0)
            }
            // Terminal fills behind the keyboard so bounds changes never trigger SIGWINCH.
            .ignoresSafeArea(.keyboard)

            // Shortcut capsules float directly over the terminal canvas without a backing bar.
            TerminalKeyboardAccessory(
                onInput: { data in viewModel.sendInput(data) },
                ctrlActive: $ctrlActive,
                onShowFileBrowser: { showFileBrowser = true },
                onShowRootfsManagement: { showRootfsManagement = true },
                keyboardActive: $keyboardActive,
                softwareKeyboardVisible: softwareKeyboardVisible,
                onPaste: {
                    guard let text = UIPasteboard.general.string, !text.isEmpty,
                          let data = text.data(using: .utf8) else { return }
                    viewModel.sendInput(data)
                }
            )
        }
        .background(Color.black.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showCloseButton {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        PsycheIconView(systemName: "xmark")
                            .foregroundStyle(Color.white)
                    }
                    .accessibilityLabel(Text("Close"))
                    .environment(\.colorScheme, .dark)
                }
            }
            ToolbarItem(placement: .principal) {
                TerminalTitle(keyboardVisible: softwareKeyboardVisible && !isSheetPresented && linkPreviewURL == nil)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    viewModel.clearScreen()
                } label: {
                    PsycheIconView(systemName: "paintbrush")
                        .foregroundStyle(Color.white)
                }
                .accessibilityLabel(Text("Clear"))
                .environment(\.colorScheme, .dark)
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .onAppear {
            viewModel.startShell(sessionId: sessionId, initCommand: initCommand)
            // Claim the broker so AIChatView (which sits beneath our
            // fullScreenCover) stops presenting web URLs on top — otherwise
            // its .sheet(item: $safariURL) tries to present while the
            // fullScreenCover is up, SwiftUI dismisses the terminal to make
            // room for the sheet, and the user sees "terminal closes,
            // browser opens, loading forever". Cleared in .onDisappear.
            PsycheOpenURLBroker.shared.terminalVisible = true
        }
        .onChange(of: sessionId) { sid in
            viewModel.startShell(sessionId: sid, initCommand: initCommand)
        }
        .onDisappear {
            PsycheOpenURLBroker.shared.terminalVisible = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            TerminalRedrawLog.log("keyboardWillShow endFrame=\(end) active=\(keyboardActive)")
            softwareKeyboardVisible = true
            if !isSheetPresented {
                keyboardActive = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            TerminalRedrawLog.log("keyboardWillHide active=\(keyboardActive)")
            softwareKeyboardVisible = false
            // Do NOT set keyboardActive = false here. On Mac Catalyst and
            // iPad with external keyboard, the software keyboard is hidden
            // but the TerminalKeyInputView must remain first responder to
            // receive hardware key events. Resigning first responder here
            // would break all keyboard input for interactive programs like
            // `gh auth login`, `read`, vim, etc.
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if !isSheetPresented {
                keyboardActive = true
            }
        }
        .sheet(isPresented: $showFileBrowser) {
            NavigationStack {
                FileBrowserView()
            }
            .psycheEditorPresentation()
        }
        .sheet(isPresented: $showRootfsManagement) {
            NavigationStack {
                RootfsManagementView()
            }
            .psycheEditorPresentation()
        }
        // In-app WKWebView preview for URLs emitted by `psyche-open` via
        // the OSC 1337 PsycheOpenURL marker. `TerminalEmulator` parses the
        // marker and forwards the URL through `PsycheOpenURLBroker`.
        // `.dropFirst()` skips the broker's current value on first attach
        // so a stale URL from an earlier session isn't re-presented.
        .onReceive(PsycheOpenURLBroker.shared.$pendingURL.dropFirst().compactMap { $0 }) { url in
            // Only web schemes are routed here — psyche:// resource
            // previews need AIChatView's `handlePsycheURLTap` and aren't
            // reachable from the standalone terminal. Consume either way
            // so the broker doesn't leak a stale pendingURL back to chat
            // on next attach.
            if PsycheOpenURLBroker.isWebScheme(url.scheme),
               linkPreviewURL?.absoluteString != url.absoluteString {
                linkPreviewURL = url
            }
            PsycheOpenURLBroker.shared.consume()
        }
        .sheet(item: $linkPreviewURL) { url in
            // Reuse the exact same preview the AIChat markdown-link tap
            // uses — `PsycheLinkPreviewView` with its toolbar (reload /
            // stop / Safari / share / expand to fullscreen). The underlying
            // `WebViewHolder` reads the user's Browser Settings UA and
            // shares the global process pool, so cookies / HSTS state /
            // user agent match the rest of the app. `browserPool: nil`
            // is fine — the preview view doesn't actually use it.
            PsycheLinkPreviewView(url: url, browserPool: nil)
        }
    }
}

// MARK: - View Model

/// Mounts run on the coordinator. The view model receives readiness and
/// feeds the emulator on the main queue, and sends input on its serial queue.
class ISHTerminalViewModel: ObservableObject, @unchecked Sendable {
    let emulator = TerminalEmulator()
    private let logger = AppLogger(category: "ISHTerminalViewModel")

    private var isShellStarted = false

    private var currentSessionId: String?
    private var generation: UInt64 = 0
    private var ready = false
    private var pendingInput = Data()

    func startShell(sessionId: String? = nil, initCommand: String? = nil) {
        if isShellStarted && currentSessionId == sessionId && ISHKernel.shared.isCurrentTerminal(generation) { return }
        currentSessionId = sessionId
        isShellStarted = true
        ready = false
        pendingInput.removeAll()
        emulator.feed(ANSIParser.cancelSequence)
        generation = ISHKernel.shared.beginTerminal { [weak self] data, dropped in
            guard let self else { return }
            if dropped { self.emulator.feed(ANSIParser.cancelSequence) }
            self.emulator.feed(data)
        }
        emulator.onResponse = { [weak self] data in self?.sendInput(data) }
        let token = generation

        let totalStart = CFAbsoluteTimeGetCurrent()
        var stepStart = totalStart

        // If the rootfs was reset while the
        // kernel was already booted this session, the kernel's fakefs is mounted
        // against a deleted data/ + meta.db tree. It cannot be re-mounted or
        // un-booted in-process (become_first_process() is irreversible), so
        // reusing it here — the isBooted branch below skips install+boot — drives
        // executeCommand against freed/deleted state and crashes. Refuse to start
        // and tell the user to relaunch, which triggers a fresh install+boot.
        if ISHKernel.shared.isBooted && RootfsManager.shared.didResetWhileBooted {
            isShellStarted = false
            logger.warning("[StartShell] rootfs was reset this session; refusing to reuse stale kernel mount")
            let msg = "\r\n" + AppLocalized("The Linux environment was reset. Please restart the app to reinstall it before using the terminal.") + "\r\n"
            if let data = msg.data(using: .utf8) {
                emulator.feed(data)
            }
            return
        }

        // Boot kernel if needed
        if !ISHKernel.shared.isBooted {
            do {
                stepStart = CFAbsoluteTimeGetCurrent()
                try RootfsManager.shared.installIfNeeded()
                logger.info("[StartShell] installIfNeeded: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms")
            } catch {
                isShellStarted = false
                let msg = "Failed to install rootfs: \(error.localizedDescription)\r\n"
                if let data = msg.data(using: .utf8) {
                    emulator.feed(data)
                }
                return
            }

            stepStart = CFAbsoluteTimeGetCurrent()
            let rootPath = RootfsManager.shared.rootfsPath.path
            let err = ISHKernel.shared.boot(withRootPath: rootPath)
            logger.info("[StartShell] boot: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms")
            if err < 0 {
                isShellStarted = false
                let msg = "Failed to boot kernel: \(err)\r\n"
                if let data = msg.data(using: .utf8) {
                    emulator.feed(data)
                }
                return
            }
            PsycheFsRouter.shared.installHook()
        } else {
            logger.info("[StartShell] kernel already booted, skipping install+boot")
        }

        stepStart = CFAbsoluteTimeGetCurrent()
        guard RootfsManager.shared.applyDefaultMountOverlay() else {
            isShellStarted = false
            emulator.feed(Data("Failed to register the rootfs overlay.\r\n".utf8))
            return
        }
        logger.info("[StartShell] applyDefaultMountOverlay: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms")

        Task { @MainActor in MirrorSpeedTestViewModel.shared.autoDetectOnceIfNeeded() }

        // Mount /var/psyche/* for this session BEFORE starting the shell — the
        // shell must see the mounts — but do it ASYNCHRONOUSLY.
        //
        // This used to block the main thread
        // on a DispatchSemaphore until the mount finished. `mountForSession` is
        // isolated to the `ISHExecutionCoordinator` actor and ends up taking
        // iSH's global `pids_lock`, so any guest process holding that lock
        // stalls the wait — and this runs from `.onAppear`, inside a
        // CATransaction commit. Field crash 2026-08-23 20:11: one hung
        // `ssh` left a parent in `do_wait` re-acquiring `pids_lock` every
        // second, `startShell` never got past this line, and the scene-update
        // watchdog killed the app after 10s (0x8BADF00D, 9% CPU — pure block,
        // not a busy loop).
        //
        // Nothing about this needs the main thread to wait. Returning lets the
        // frame commit; the rest of the startup resumes on the main actor once
        // the mount lands. If the kernel is wedged the terminal simply does not
        // open — which is a bad screen, not a terminated app.
        if let sid = sessionId {
            let mountStart = CFAbsoluteTimeGetCurrent()
            logger.info("[StartShell] mountForSession dispatched (async) for \(sid)")
            Task { @MainActor [weak self] in
                let mounted = await ISHExecutionCoordinator.shared.mountForSession(sid)
                guard let self, self.generation == token,
                      ISHKernel.shared.isCurrentTerminal(token) else { return }
                guard mounted else {
                    self.isShellStarted = false
                    self.emulator.feed(Data("Failed to mount the session filesystem.\r\n".utf8))
                    return
                }
                self.logger.info("[StartShell] mountForSession: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - mountStart) * 1000))ms")
                self.finishStartShell(totalStart: totalStart,
                                      sessionId: sessionId,
                                      initCommand: initCommand)
            }
            return
        }

        finishStartShell(totalStart: totalStart, sessionId: sessionId, initCommand: initCommand)
    }

    /// The half of `startShell` that must run AFTER the session mount is in
    /// place: env vars, the login shell itself, and the initial input.
    ///
    /// Split out so the mount can be awaited
    /// instead of blocked on.
    ///
    /// Callers must be on the main thread: both entry points satisfy that —
    /// `startShell` runs from `.onAppear`, and the async path hops through
    /// `MainActor.run` first. Not annotated `@MainActor` because the enclosing
    /// class is not, and annotating just this method would make the
    /// synchronous call from `startShell` illegal.
    private func finishStartShell(totalStart: CFAbsoluteTime,
                                  sessionId: String?,
                                  initCommand: String?) {
        // Inject user-defined environment variables
        let stepStart = CFAbsoluteTimeGetCurrent()
        let customEnv = EnvVarStore.allAsDict()
        // [T-envvar-disable] Always assign, even when empty. With the old
        // `if !customEnv.isEmpty` guard, deleting or disabling the last
        // variable left the kernel holding the previous environment, so the
        // next terminal still received the variables the user turned off.
        ISHKernel.shared.customEnvironment = customEnv
        logger.info("[StartShell] envVars: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms (\(customEnv.count) vars)")

        // Start as login shell (-l) so /etc/profile and /etc/profile.d/*.sh
        // are sourced, enabling command history and line editing.
        let token = generation
        let context = sessionId.map { PsycheFsRouter.shared.context(for: $0) } ?? 0
        ISHKernel.shared.startTerminal(token, command: ["/bin/sh", "-l"], fsContext: context) { [weak self] status in
            guard let self, self.generation == token else { return }
            guard status == 0 else {
                self.isShellStarted = false
                self.pendingInput.removeAll()
                self.emulator.feed(Data("Failed to start shell: \(status)\r\n".utf8))
                return
            }
            self.ready = true
            self.handleResize(cols: self.emulator.cols, rows: self.emulator.rows)
            if sessionId != nil { self.sendInput(Data("cd /var/psyche && clear\n".utf8)) }
            // Pre-fill without submitting. Early keystrokes follow initial input.
            if let cmd = initCommand, !cmd.isEmpty { self.sendInput(Data(cmd.utf8)) }
            if !self.pendingInput.isEmpty {
                self.sendInput(self.pendingInput)
                self.pendingInput.removeAll()
            }
            self.logger.info("[StartShell] ready: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - totalStart) * 1000))ms")
        }
    }

    /// Serial queue for sending input to the kernel TTY.
    /// tty_input() acquires a pthread mutex that can block when the kernel is busy,
    /// so we must never call it on the main thread.
    private let inputQueue = DispatchQueue(label: "com.psyche.terminal.input")

    func sendInput(_ data: Data) {
        let token = generation
        guard isShellStarted, ISHKernel.shared.isCurrentTerminal(token) else { return }
        guard ready else {
            if data.count <= 64 * 1024 - pendingInput.count { pendingInput.append(data) }
            else { logger.warning("[StartShell] early input exceeds 64 KiB") }
            return
        }
        let tEnq = TerminalRedrawLog.nowMs()
        let size = data.count
        inputQueue.async {
            let tDeq = TerminalRedrawLog.nowMs()
            ISHKernel.shared.sendInput(data, generation: token)
            let tWrite = TerminalRedrawLog.nowMs()
            TerminalRedrawLog.log(String(format: "sendInput bytes=%d enq->deq=%.1fms write=%.1fms",
                size, tDeq - tEnq, tWrite - tDeq))
        }
    }

    func clearScreen() {
        // Send "clear" command to the shell so it redraws the prompt
        if let data = "clear\n".data(using: .utf8) {
            sendInput(data)
        }
        // Clear scrollback buffer for a completely fresh view
        emulator.activeBuffer.clearScrollback()
    }

    func handleResize(cols: Int, rows: Int) {
        emulator.resize(cols: cols, rows: rows)
        // Keep resizing ordered with input and off the UI thread. Sending
        // SIGWINCH can wait behind a guest holding the kernel pid lock.
        guard ready else { return }
        let token = generation
        inputQueue.async {
            ISHKernel.shared.setTerminalSize(Int32(cols), rows: Int32(rows), generation: token)
        }
    }
}

// MARK: - Terminal chrome

enum TerminalChrome {
    static let stone = Color(red: 0.96, green: 0.95, blue: 0.92)
}

private struct TerminalTitle: View {
    let keyboardVisible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 8) {
            // A prompt in the title only. The shell owns the actual prompt and cursor.
            HStack(alignment: .bottom, spacing: 1) {
                Text(verbatim: "Ψ")
                    .font(.system(size: 19, weight: .semibold, design: .serif))
                Rectangle()
                    .fill(keyboardVisible ? PsycheColors.glassButtonGold : Color.white.opacity(0.35))
                    .frame(width: 7, height: 2)
                    .padding(.bottom, 4)
                    .animation(PsycheMotion.resolved(.easeOut(duration: 0.16), reduceMotion: reduceMotion),
                               value: keyboardVisible)
            }
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
            Text("Psyche Shell")
                .font(PsycheTypography.labelLarge)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(contrast == .increased ? Color.white : TerminalChrome.stone)
        .padding(.horizontal, 15)
        .frame(height: 44)
        .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: false))
        .accessibilityAddTraits(.isHeader)
        .environment(\.colorScheme, .dark)
    }
}

#Preview {
    NavigationStack {
        ISHTerminalView()
    }
}
