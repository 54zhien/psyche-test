import SwiftUI

// This is the only application entry point of the isolated gallery.
// No app stores, host language override, providers or permission requests.
@main
struct PsycheCatalogApp: App {
    var body: some Scene {
        WindowGroup { PsycheDesignGallery() }
    }
}

extension Bundle {
    var languageBundle: Bundle? { nil }
}
