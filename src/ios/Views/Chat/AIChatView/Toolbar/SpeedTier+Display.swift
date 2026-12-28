import Foundation

extension SpeedTier {
    var title: String {
        switch self {
        case .standard: return AppLocalized("Standard")
        case .fast: return AppLocalized("Fast")
        case .ultrafast: return AppLocalized("Ultrafast")
        }
    }

    var symbol: String {
        switch self {
        case .standard: return "speedometer"
        case .fast: return "bolt"
        case .ultrafast: return "bolt.fill"
        }
    }

    static let entrySymbol = "speedometer"

    var badgeSymbol: String? {
        self == .standard ? nil : symbol
    }
}
