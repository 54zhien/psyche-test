//  macOS 27 (iOS app on Mac) navigation bar workaround. Shipping code - used
//  by the session list and AIChatView - so it must stay outside `#if DEBUG`.

import SwiftUI

// On macOS 27, sticky List headers can expand the top scroll edge blur over
// the sidebar. The detail bar can also lose its backdrop in an active window.
// Disable the top edge effect and give the bar a background on that platform.
// Both call sites ship in Release, so keep these types outside #if DEBUG.
enum MacOS27GlassWorkaround {
    /// Scope: running on a Mac, on system 27.
    ///
    /// This app runs on the Mac as "Designed for iPad" (the iOS binary run
    /// as-is, `Wrapper/Psyche.app`, `LSRequiresIPhoneOS=true`) — it is NOT a Mac
    /// Catalyst build, so `#if targetEnvironment(macCatalyst)` is always false
    /// here and gating on it compiles the whole workaround out as dead code
    /// (already tried once). The only reliable test is the runtime
    /// `isiOSAppOnMac`; the Catalyst branch is kept as well so this still holds
    /// if the build form ever changes.
    ///
    /// System version: for iOS-on-Mac, `UIDevice.systemVersion` reports the HOST
    /// macOS major version (measured: 27.0), so `#available(iOS 27.0, *)`
    /// excludes macOS 26 exactly as intended.
    static let isActive: Bool = {
        guard #available(iOS 27.0, *) else { return false }
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return ProcessInfo.processInfo.isiOSAppOnMac
        #endif
    }()
}

/// See MacOS27GlassWorkaround. The choice of `background` matters:
/// - The detail column MUST use an opaque colour (`PsycheColors.bgCanvas`) —
///   its backdrop does not render in an active window, so any Material would
///   fail the same way.
/// - The sidebar uses `Material.bar`: the sidebar column's backdrop DOES render
///   in the foreground (the runaway blur is itself the proof), and the material
///   blends with the Mac sidebar's system grey without leaving a colour seam.
struct MacOS27OpaqueNavigationBar<S: ShapeStyle>: ViewModifier {
    let background: S

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), MacOS27GlassWorkaround.isActive {
            content
                .scrollEdgeEffectHidden(true, for: .top)
                .toolbarBackground(background, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        } else {
            content
        }
    }
}
