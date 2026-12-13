import AppKit

enum SessionTabPosition: String, CaseIterable, Identifiable {
    case top, bottom, left, right

    var id: Self { self }
    var title: String { rawValue.capitalized }
    var isVertical: Bool { self == .left || self == .right }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: Self { self }
    var title: String {
        switch self {
        case .system: "Follow System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var nativeAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    private enum Key {
        static let showSidebarAddresses = "settings.showSidebarAddresses"
        static let showSidebarUsernames = "settings.showSidebarUsernames"
        static let showSessionAddresses = "settings.showSessionAddresses"
        static let showSessionUsernames = "settings.showSessionUsernames"
        static let recoverNetworkSessions = "settings.recoverNetworkSessions"
        static let sessionTabPosition = "settings.sessionTabPosition"
        static let appearance = "settings.appearance"
    }

    private let defaults: UserDefaults

    @Published var sessionTabPosition: SessionTabPosition {
        didSet { defaults.set(sessionTabPosition.rawValue, forKey: Key.sessionTabPosition) }
    }

    @Published var appearance: AppAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) }
    }

    @Published var recoverNetworkSessions: Bool {
        didSet { defaults.set(recoverNetworkSessions, forKey: Key.recoverNetworkSessions) }
    }

    @Published var showSidebarAddresses: Bool {
        didSet { defaults.set(showSidebarAddresses, forKey: Key.showSidebarAddresses) }
    }

    @Published var showSidebarUsernames: Bool {
        didSet { defaults.set(showSidebarUsernames, forKey: Key.showSidebarUsernames) }
    }

    @Published var showSessionAddresses: Bool {
        didSet { defaults.set(showSessionAddresses, forKey: Key.showSessionAddresses) }
    }

    @Published var showSessionUsernames: Bool {
        didSet { defaults.set(showSessionUsernames, forKey: Key.showSessionUsernames) }
    }

    init(defaults: UserDefaults = NethrivaDataProfile.defaults) {
        self.defaults = defaults
        sessionTabPosition = defaults.string(forKey: Key.sessionTabPosition).flatMap(SessionTabPosition.init(rawValue:)) ?? .top
        appearance = defaults.string(forKey: Key.appearance).flatMap(AppAppearance.init(rawValue:)) ?? .system
        recoverNetworkSessions = defaults.object(forKey: Key.recoverNetworkSessions) as? Bool ?? false
        showSidebarAddresses = defaults.object(forKey: Key.showSidebarAddresses) as? Bool ?? true
        showSidebarUsernames = defaults.bool(forKey: Key.showSidebarUsernames)
        showSessionAddresses = defaults.object(forKey: Key.showSessionAddresses) as? Bool ?? true
        showSessionUsernames = defaults.bool(forKey: Key.showSessionUsernames)
    }

    func sidebarEndpoint(for connection: RemoteConnection) -> String? {
        guard showSidebarAddresses else { return nil }
        return endpoint(for: connection, showUsername: showSidebarUsernames)
    }

    func sessionEndpoint(for connection: RemoteConnection) -> String? {
        guard showSessionAddresses else { return nil }
        return endpoint(for: connection, showUsername: showSessionUsernames)
    }

    private func endpoint(for connection: RemoteConnection, showUsername: Bool) -> String {
        guard connection.kind != .localShell else { return "This Mac" }
        if connection.kind == .serial { return connection.host }
        let username = showUsername && !connection.username.isEmpty
            ? "\(connection.username)@"
            : ""
        return "\(username)\(connection.host):\(connection.port)"
    }
}
