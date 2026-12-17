import Foundation

public enum Phase: String, Sendable { case began, changed, ended }

/// Abstract output of the gesture engine. The app maps these onto macOS events.
public enum Action: Equatable, Sendable, CustomStringConvertible {
    /// Relative pointer move in screen points (+y is down).
    case moveCursor(dx: Double, dy: Double)
    case leftClick
    case leftDown
    case leftUp
    case rightClick
    case smartZoom
    case lookUp
    /// Wheel deltas in pixels, CGEvent convention (+dy reveals content above),
    /// computed for *natural* scrolling; the executor flips them if natural is off.
    case scroll(dx: Double, dy: Double, phase: Phase)
    case navigateBack
    case navigateForward
    case notificationCenter
    case missionControl
    case appExpose
    case spaceLeft
    case spaceRight
    case showDesktop
    case showApps
    /// One volume step (like the volume keys).
    case volumeUp
    case volumeDown
    /// Magnification delta (0 = none, 0.1 = 10% bigger), NSEvent convention.
    case magnify(Double, Phase)
    /// Rotation delta in degrees, counter-clockwise positive, NSEvent convention.
    case rotate(Double, Phase)

    public var description: String {
        switch self {
        case let .moveCursor(dx, dy): return String(format: "move(%.1f, %.1f)", dx, dy)
        case let .scroll(dx, dy, p): return String(format: "scroll(%.1f, %.1f, %@)", dx, dy, p.rawValue)
        case let .magnify(m, p): return String(format: "magnify(%.3f, %@)", m, p.rawValue)
        case let .rotate(r, p): return String(format: "rotate(%.1f°, %@)", r, p.rawValue)
        case .leftClick: return "leftClick"
        case .leftDown: return "leftDown"
        case .leftUp: return "leftUp"
        case .rightClick: return "rightClick"
        case .smartZoom: return "smartZoom"
        case .lookUp: return "lookUp"
        case .navigateBack: return "navigateBack"
        case .navigateForward: return "navigateForward"
        case .notificationCenter: return "notificationCenter"
        case .missionControl: return "missionControl"
        case .appExpose: return "appExpose"
        case .spaceLeft: return "spaceLeft"
        case .spaceRight: return "spaceRight"
        case .showDesktop: return "showDesktop"
        case .showApps: return "showApps"
        case .volumeUp: return "volumeUp"
        case .volumeDown: return "volumeDown"
        }
    }

    /// Continuous actions are too chatty for normal logging.
    public var isContinuous: Bool {
        switch self {
        case .moveCursor, .scroll, .magnify(_, .changed), .rotate(_, .changed): return true
        default: return false
        }
    }
}
