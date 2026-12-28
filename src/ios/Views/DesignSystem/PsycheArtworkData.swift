import UIKit

enum PsycheArtworkData {
    static func load(_ name: String) -> Data? {
        // Xcode packs datasets into Assets.car. xtool can ship the same bytes
        // as loose resources, using the catalog name as their basename.
        if let data = NSDataAsset(name: name)?.data { return data }
        guard let url = Bundle.main.url(forResource: name, withExtension: "bin") else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }
}
