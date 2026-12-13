import SwiftUI

enum ScreenPosition: String, CaseIterable, Identifiable {
    case leftTop, leftCenter, leftBottom
    case rightTop, rightCenter, rightBottom
    case topCenter

    enum VerticalAlignment {
        case top, center, bottom
    }

    var id: String { self.rawValue }

    var name: String {
        switch self {
        case .leftTop: return "Left Top"
        case .leftCenter: return "Left Center"
        case .leftBottom: return "Left Bottom"
        case .rightTop: return "Right Top"
        case .rightCenter: return "Right Center"
        case .rightBottom: return "Right Bottom"
        case .topCenter: return "Top Center"
        }
    }

    var isTopCenter: Bool {
        self == .topCenter
    }

    var isLeft: Bool {
        switch self {
        case .leftTop, .leftCenter, .leftBottom:
            return true
        case .rightTop, .rightCenter, .rightBottom, .topCenter:
            return false
        }
    }

    var isRight: Bool {
        switch self {
        case .rightTop, .rightCenter, .rightBottom:
            return true
        case .leftTop, .leftCenter, .leftBottom, .topCenter:
            return false
        }
    }

    var verticalAlignment: VerticalAlignment {
        switch self {
        case .leftTop, .rightTop, .topCenter:
            return .top
        case .leftCenter, .rightCenter:
            return .center
        case .leftBottom, .rightBottom:
            return .bottom
        }
    }

    var collapseChevronSymbol: String {
        switch self {
        case .topCenter:
            return "chevron.up.2"
        case .leftTop, .leftCenter, .leftBottom:
            return "chevron.left.2"
        case .rightTop, .rightCenter, .rightBottom:
            return "chevron.right.2"
        }
    }
}

class AppSettings: ObservableObject {
    @Published var position: ScreenPosition = .rightCenter {
        didSet {
            UserDefaults.standard.set(position.rawValue, forKey: "screenPosition")
        }
    }
    @Published var displayCount: Int = 3 {
        didSet {
            UserDefaults.standard.set(displayCount, forKey: "displayCount")
        }
    }

    @Published var isCollapsed: Bool = true
    @Published var isDraggingOut: Bool = false
    @Published var notchHeight: CGFloat = 0

    static let shared = AppSettings()

    private init() {
        let savedPosRaw = UserDefaults.standard.string(forKey: "screenPosition") ?? ""
        self.position = ScreenPosition(rawValue: savedPosRaw) ?? .rightCenter

        let savedCount = UserDefaults.standard.integer(forKey: "displayCount")
        self.displayCount = savedCount > 0 ? savedCount : 3
    }
}
