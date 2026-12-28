//  Shared by the main chat composer and group-room composer. Both sheets layer
//  above the app window through `floatingSheet(isPresented:content:)` (see
//  FloatingMediaSheet.swift), so triggering the existing `showPhotoPicker` /
//  `showCamera` bindings opens the in-app floating cards instead of a system
//  PhotosPicker screen or full-screen camera cover.

import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ComposerMediaSheetsModifier: ViewModifier {
    @Binding var showPhotoLibrary: Bool
    @Binding var showCamera: Bool
    let onImportPhotos: ([PHAsset]) -> Void
    let onCapturePhoto: (UIImage) -> Void
    /// Called when the camera card actually appears (used by the home-screen
    /// quick-action workflow to mark its cover presented).
    var onCameraPresented: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content
            .floatingSheet(isPresented: $showPhotoLibrary) {
                PhotoLibraryFloatingSheet(onAdd: onImportPhotos)
            }
            .floatingSheet(isPresented: $showCamera) {
                CameraFloatingSheet(onCapture: onCapturePhoto)
                    .onAppear { onCameraPresented?() }
            }
    }
}

/// Present Files directly from the conversation window. A SwiftUI sheet around
/// a second remote controller can leave an empty sheet on a cancelled handoff.
struct ComposerDocumentPicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onPick: @MainActor ([URL]) -> Void
    @Environment(\.scenePhase) private var scenePhase

    func makeUIViewController(context: Context) -> Host { Host() }

    func updateUIViewController(_ host: Host, context: Context) {
        host.update(self, active: scenePhase == .active)
    }

    static func dismantleUIViewController(_ host: Host, coordinator: ()) {
        host.cancel()
    }

    @MainActor
    final class Host: UIViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        private var request: ComposerDocumentPicker?
        private weak var picker: UIDocumentPickerViewController?
        private var requestedAt: CFTimeInterval?
        private var recovery: Task<Void, Never>?
        private var active = false

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presentIfReady()
        }

        func update(_ value: ComposerDocumentPicker, active: Bool) {
            let resumed = active && !self.active
            self.active = active
            guard value.isPresented else {
                if request != nil { cancel() }
                return
            }
            if request == nil {
                // Retain the draft that opened Files even if the UI refreshes.
                request = value
                DispatchQueue.main.async { [weak self] in self?.presentIfReady() }
            } else if resumed {
                if requestedAt == nil { presentIfReady() }
                else { checkPresentation(after: 1) }
            }
        }

        private func presentIfReady() {
            guard active, request?.isPresented == true, requestedAt == nil,
                  let window = viewIfLoaded?.window, window.windowScene?.activationState == .foregroundActive else { return }
            if let transition = transitionCoordinator, transition.isAnimated,
               transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
                   DispatchQueue.main.async { self?.presentIfReady() }
               }) { return }

            // Obtain file URLs first. Import independent copies asynchronously
            // so a provider download cannot block the picker's Done button.
            let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)
            controller.allowsMultipleSelection = true
            controller.delegate = self
            controller.modalPresentationStyle = .pageSheet
            picker = controller
            requestedAt = CACurrentMediaTime()
            present(controller, animated: true)
            controller.presentationController?.delegate = self
            checkPresentation(after: 4)
        }

        /// A Files authentication prompt may interrupt UIKit before presentation.
        /// Only recover if the picker has no presenter AND no window. Never time
        /// out a user who is browsing or waiting on a document provider.
        private func checkPresentation(after delay: Double, dismissed: Bool = false) {
            guard let start = requestedAt else { return }
            recovery?.cancel()
            let wait = dismissed ? delay : max(delay, start + 4 - CACurrentMediaTime())
            recovery = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                catch { return }
                guard let self, self.active, self.requestedAt == start,
                      self.picker?.presentingViewController == nil,
                      self.picker?.viewIfLoaded?.window == nil else { return }
                self.complete([])
            }
        }

        func cancel() {
            let controller = picker
            reset()
            if controller?.isBeingDismissed == false { controller?.dismiss(animated: false) }
        }

        private func reset() {
            recovery?.cancel()
            recovery = nil
            request = nil
            requestedAt = nil
            picker?.delegate = nil
            picker = nil
        }

        private func complete(_ urls: [URL]) {
            guard let current = request else { return }
            reset()
            guard current.isPresented else { return }
            current.isPresented = false
            if !urls.isEmpty { current.onPick(urls) }
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard picker === controller else { return }
            complete(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard picker === controller else { return }
            complete([])
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            // A successful pick can arrive after the dismissal callback.
            guard presentationController.presentedViewController === picker else { return }
            checkPresentation(after: 0.35, dismissed: true)
        }
    }
}
