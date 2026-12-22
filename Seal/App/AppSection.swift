import Foundation

enum AppSection: String, CaseIterable, Hashable {
    case apps
    case source
    case location
    case settings

    var title: String {
        switch self {
        case .apps: "应用"
        case .source: "应用集"
        case .location: "定位"
        case .settings: "我的"
        }
    }

    var systemImage: String {
        switch self {
        case .apps: "square.grid.2x2"
        case .source: "square.stack.3d.up"
        case .location: "location.north.circle.fill"
        case .settings: "person.crop.circle"
        }
    }
}
