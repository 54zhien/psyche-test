//  App-wide one-shot toast ("Saved", "Table copied", ...). Not markdown
//  specific: screens outside this module call it too. It lives here because
//  it was born in SelectableMarkdownView.swift (the table copy actions were
//  its first user); it can move to a shared UI folder without other changes.

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - PsycheToast

/// Lightweight, self-dismissing toast for one-shot action
/// feedback ("Saved", "Table copied", …). Window-level so it works from both
/// SwiftUI screens and UIKit views (e.g. the markdown table copy actions,
/// which run in a UILabel subclass with no SwiftUI context). Mirrors the
/// capsule style FileBrowserView already uses for its "Copied" toast.
enum PsycheToast {
    /// The same window can contain many independently reused text views. Keep
    /// one confirmation above the transcript, outside any clipping text view.
    @MainActor
    static func showCopied(in source: UIWindow?) {
        PsycheHaptics.play(.tap)
        guard let window = source ?? keyWindow() else { return }
        let capsule = window.subviews.compactMap { $0 as? CopyCapsule }.first ?? CopyCapsule(frame: .zero)
        capsule.show(in: window)
    }

    /// Show a toast with an already-localized message. Safe from any thread.
    /// `systemImage` sets the leading icon (default: success checkmark); pass an
    /// error glyph like "exclamationmark.triangle.fill" for failures.
    static func show(_ message: String, duration: TimeInterval = 1.6,
                     systemImage: String = "checkmark.circle.fill") {
        if Thread.isMainThread {
            present(message, duration: duration, systemImage: systemImage)
        } else {
            DispatchQueue.main.async { present(message, duration: duration, systemImage: systemImage) }
        }
    }

    private static func present(_ message: String, duration: TimeInterval,
                                systemImage: String = "checkmark.circle.fill") {
        guard let window = keyWindow() else { return }

        let label = UILabel()
        label.text = message
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = PsycheUIColors.interactivePrimaryLabel
        // Wraps instead of truncating: a hint that names where to find a
        // setting is useless cut off. Short messages still take one line.
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false

        let check = UIImageView(image: PsycheIcon.uiImage(for: systemImage, pointSize: 17))
        check.tintColor = PsycheUIColors.interactivePrimaryLabel
        check.contentMode = .scaleAspectFit
        check.translatesAutoresizingMaskIntoConstraints = false

        let capsule = UIView()
        capsule.backgroundColor = PsycheUIColors.interactivePrimaryBg
        capsule.layer.cornerRadius = PsycheRadius.surface
        capsule.layer.cornerCurve = .continuous
        capsule.translatesAutoresizingMaskIntoConstraints = false
        capsule.alpha = 0

        capsule.addSubview(check)
        capsule.addSubview(label)
        window.addSubview(capsule)

        NSLayoutConstraint.activate([
            check.leadingAnchor.constraint(equalTo: capsule.leadingAnchor, constant: 16),
            check.centerYAnchor.constraint(equalTo: capsule.centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: 16),
            check.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: check.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: capsule.trailingAnchor, constant: -16),
            label.topAnchor.constraint(equalTo: capsule.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: capsule.bottomAnchor, constant: -10),
            capsule.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            capsule.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -48),
            capsule.leadingAnchor.constraint(greaterThanOrEqualTo: window.leadingAnchor, constant: 24),
            capsule.trailingAnchor.constraint(lessThanOrEqualTo: window.trailingAnchor, constant: -24),
        ])

        UIView.animate(withDuration: 0.25) { capsule.alpha = 1 }
        UIView.animate(withDuration: 0.3, delay: duration, options: [.curveEaseIn]) {
            capsule.alpha = 0
        } completion: { _ in
            capsule.removeFromSuperview()
        }
    }

    private static func keyWindow() -> UIWindow? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        return windows.first { $0.isKeyWindow } ?? windows.first
    }
}

private final class CopyCapsule: UIView {
    private let glass = UIVisualEffectView(effect: nil)
    private let title = UILabel()
    private var hideTask: Task<Void, Never>?
    private var lastRadius: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        translatesAutoresizingMaskIntoConstraints = false
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !UIAccessibility.isReduceTransparencyEnabled {
            glass.effect = UIGlassEffect(style: .regular)
        } else if UIAccessibility.isReduceTransparencyEnabled || MacOS27GlassWorkaround.isActive {
            glass.backgroundColor = PsycheUIColors.bgElevatedPrimary
        } else {
            glass.effect = UIBlurEffect(style: .systemMaterial)
        }
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        title.text = AppLocalized("Copied")
        title.font = .preferredFont(forTextStyle: .subheadline)
        title.adjustsFontForContentSizeCategory = true
        title.textColor = PsycheUIColors.textPrimary
        title.translatesAutoresizingMaskIntoConstraints = false
        let check = UIImageView(image: PsycheIcon.check.uiImage(pointSize: 16))
        check.contentMode = .scaleAspectFit
        check.tintColor = PsycheUIColors.iconPrimary
        check.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(check)
        glass.contentView.addSubview(title)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            check.widthAnchor.constraint(equalToConstant: 16),
            check.heightAnchor.constraint(equalToConstant: 16),
            check.centerYAnchor.constraint(equalTo: centerYAnchor),
            check.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            title.leadingAnchor.constraint(equalTo: check.trailingAnchor, constant: 7),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = bounds.height / 2
        guard radius != lastRadius else { return }
        lastRadius = radius
        if #available(iOS 26.0, *), glass.effect is UIGlassEffect {
            glass.cornerConfiguration = .corners(radius: .fixed(Double(radius)))
        } else {
            glass.layer.cornerRadius = radius
            glass.clipsToBounds = true
        }
    }

    func show(in window: UIWindow) {
        hideTask?.cancel()
        if superview == nil {
            window.addSubview(self)
            NSLayoutConstraint.activate([
                topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor, constant: 56),
                centerXAnchor.constraint(equalTo: window.safeAreaLayoutGuide.centerXAnchor),
                widthAnchor.constraint(lessThanOrEqualTo: window.safeAreaLayoutGuide.widthAnchor, constant: -32)
            ])
            alpha = 0
            if !UIAccessibility.isReduceMotionEnabled { transform = CGAffineTransform(translationX: 0, y: -10) }
        }
        window.bringSubviewToFront(self)
        UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.alpha = 1
            self.transform = .identity
        }
        UIAccessibility.post(notification: .announcement, argument: title.text)
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_250_000_000)
            guard !Task.isCancelled, let self else { return }
            UIView.animate(withDuration: 0.28, delay: 0, options: [.beginFromCurrentState, .curveEaseIn]) {
                self.alpha = 0
            } completion: { finished in
                if finished && self.alpha == 0 { self.removeFromSuperview() }
            }
        }
    }
}
