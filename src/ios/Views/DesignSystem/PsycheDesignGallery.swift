#if DEBUG || PSYCHE_CATALOG
import SwiftUI
import UIKit

/// Both Xcode previews and the standalone iOS target use this root. The
/// production app has no route here and no catalog state is stored globally.
struct PsycheDesignGallery: View {
    @StateObject private var display = CatalogDisplay()
    @StateObject private var session = CatalogSession()
    @Environment(\.dynamicTypeSize) private var inheritedType
    @Environment(\.layoutDirection) private var inheritedDirection
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @State private var tab = CatalogTab.components

    var body: some View {
        TabView(selection: $tab) {
            ForEach(CatalogTab.allCases) { tab in
                NavigationStack {
                    CatalogDirectory(tab: tab)
                        .navigationDestination(for: CatalogItem.self) { CatalogDestination(item: $0) }
                }
                .tag(tab)
                .tabItem {
                    if let image = tab.icon.uiImage(pointSize: 23) {
                        Image(uiImage: image).renderingMode(.template)
                    } else {
                        Image(systemName: tab.fallbackIcon)
                    }
                    Text(verbatim: tab.rawValue)
                }
            }
        }
        .tint(PsycheColors.textPrimary)
        .sheet(isPresented: $display.showOptions) { CatalogOptions() }
        .environmentObject(display)
        .environmentObject(session)
        .environment(\.psycheReduceMotion, display.reduceMotion)
        .environment(\.psycheReduceTransparency, display.opaque)
        .environment(\.layoutDirection, display.rtl ? .rightToLeft : inheritedDirection)
        .environment(\.dynamicTypeSize, display.type.size ?? inheritedType)
        .preferredColorScheme(display.theme.scheme)
        .transaction { transaction in
            if systemReduced || display.reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }
}

struct PsycheDesignGallery_Previews: PreviewProvider {
    static var previews: some View {
        PsycheDesignGallery().previewDisplayName("组件")
        PsycheDesignGallery().preferredColorScheme(.dark).previewDisplayName("深色")
        PsycheDesignGallery().environment(\.dynamicTypeSize, .accessibility2)
            .previewDisplayName("辅助字号")
        NavigationStack { CatalogDestination(item: .approvals) }
            .environmentObject(CatalogDisplay()).environmentObject(CatalogSession())
            .previewDisplayName("工具授权")
    }
}
#endif
