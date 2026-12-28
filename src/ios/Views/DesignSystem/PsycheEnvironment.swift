import SwiftUI
import UIKit

/// Hardware display corner geometry helper used to align bottom Liquid Glass capsules
/// concentrically with the physical iPhone display corners.
@MainActor
enum PsycheDisplayGeometry {
    /// Active screen's physical display corner radius in points (e.g. ~55pt on iPhone Pro,
    /// ~47pt on standard Face ID iPhones, 0pt on Home-button devices).
    static var displayCornerRadius: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = activeScene?.keyWindow
        if #available(iOS 26.0, *), let window {
            let radius = window.effectiveRadius(corner: [.bottomLeft, .bottomRight])
            if radius > 0 { return radius }
        }
        let bottomSafe = window?.safeAreaInsets.bottom ?? 0
        if UIDevice.current.userInterfaceIdiom == .phone, bottomSafe > 0 {
            return (window?.safeAreaInsets.top ?? 0) >= 54 ? 55 : 47
        }
        return bottomSafe >= 30 ? 55 : 0
    }

    /// Physical screen-edge inset (horizontal and bottom) that places a capsule of height `capsuleHeight`
    /// so its corner circle center coincides with the physical display corner center (`R_screen - H/2`).
    static func concentricEdgeInset(forCapsuleHeight capsuleHeight: CGFloat) -> CGFloat {
        let screenRadius = displayCornerRadius
        let capsuleRadius = capsuleHeight / 2
        guard screenRadius > capsuleRadius else {
            return 16
        }
        let concentric = screenRadius - capsuleRadius
        return UIDevice.current.userInterfaceIdiom == .phone ? concentric : max(12, concentric)
    }

    /// Current active window's bottom safe area inset (0 on Home-button devices, ~34pt on Face ID iPhones).
    static var bottomSafeAreaInset: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
        return window?.safeAreaInsets.bottom ?? 0
    }

    /// Current active window's top safe area inset (status bar height only; excludes any visible
    /// navigation bar). Used by pages that ignore the container top safe area to draw their own
    /// top chrome while the system navigation bar stays present but transparent.
    static var topSafeAreaInset: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
        return window?.safeAreaInsets.top ?? 0
    }
}

private struct NewChatActionKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var newChatAction: (() -> Void)? {
        get { self[NewChatActionKey.self] }
        set { self[NewChatActionKey.self] = newValue }
    }
}
