import Combine
import CoreGraphics
import EventKit
import Foundation

public enum ConnectorID: String, CaseIterable, Codable, Identifiable, Sendable {
    case calendar
    case reminders
    case gmail
    case googleDrive
    case browserData
    case screenVision

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .calendar: return "Calendar"
        case .reminders: return "Reminders"
        case .gmail: return "Gmail"
        case .googleDrive: return "Google Drive"
        case .browserData: return "Browser History & Bookmarks"
        case .screenVision: return "Screen Reading"
        }
    }

    public var subtitle: String {
        switch self {
        case .calendar: return "Apple Calendar & Google Calendar"
        case .reminders: return "Apple Reminders"
        case .gmail: return "Google OAuth API"
        case .googleDrive: return "Google OAuth API"
        case .browserData: return "Local Browser Data Bridge"
        case .screenVision: return "ScreenCaptureKit + Vision OCR"
        }
    }

    public var systemImage: String {
        switch self {
        case .calendar: return "calendar"
        case .reminders: return "checklist"
        case .gmail: return "envelope"
        case .googleDrive: return "externaldrive.badge.icloud"
        case .browserData: return "clock.arrow.circlepath"
        case .screenVision: return "eye"
        }
    }

    public var defaultEnabled: Bool {
        switch self {
        case .browserData, .screenVision:
            return true
        case .calendar, .reminders, .gmail, .googleDrive:
            return false
        }
    }

    public var requiredGoogleScopes: [String] {
        switch self {
        case .gmail:
            return ["https://www.googleapis.com/auth/gmail.readonly"]
        case .googleDrive:
            return ["https://www.googleapis.com/auth/drive.readonly"]
        case .calendar:
            return ["https://www.googleapis.com/auth/calendar.events"]
        case .reminders, .browserData, .screenVision:
            return []
        }
    }
}

public enum ConnectorStatus: Equatable, Sendable {
    case off
    case connecting
    case connected(detail: String)
    case needsSetup(String)
    case error(String)

    public var label: String {
        switch self {
        case .off:
            return "Off"
        case .connecting:
            return "Connecting..."
        case .connected(let detail):
            return detail.isEmpty ? "Connected" : "Connected · \(detail)"
        case .needsSetup(let reason):
            return reason.isEmpty ? "Permission Needed" : reason
        case .error(let message):
            return message.isEmpty ? "Error" : message
        }
    }

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

private struct ConnectorsPersistedState: Codable, Sendable {
    var enabled: [String: Bool]
    var googleAccountEmail: String?
}

@MainActor
public final class ConnectorsStore: ObservableObject {
    public static let shared = ConnectorsStore()

    @Published public private(set) var enabledStates: [ConnectorID: Bool]
    @Published public private(set) var statuses: [ConnectorID: ConnectorStatus]
    @Published public private(set) var googleAccountEmail: String?

    private let storageURL: URL
    private let oauthConnector: GoogleOAuthConnector

    public init(
        storageURL: URL? = nil,
        oauthConnector: GoogleOAuthConnector = .shared
    ) {
        self.oauthConnector = oauthConnector
        if let storageURL {
            self.storageURL = storageURL
        } else if MorphEnvironment.isTestingEnvironment {
            self.storageURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("morph-connectors-\(ProcessInfo.processInfo.processIdentifier).json")
        } else {
            self.storageURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".morph", isDirectory: true)
                .appendingPathComponent("connectors.json")
        }

        var defaults: [ConnectorID: Bool] = [:]
        for id in ConnectorID.allCases {
            defaults[id] = id.defaultEnabled
        }

        var loadedEmail = oauthConnector.storedAccountEmail()
        if let data = try? Data(contentsOf: self.storageURL),
           let decoded = try? JSONDecoder().decode(ConnectorsPersistedState.self, from: data) {
            for id in ConnectorID.allCases {
                if let value = decoded.enabled[id.rawValue] {
                    defaults[id] = value
                }
            }
            if loadedEmail == nil {
                loadedEmail = decoded.googleAccountEmail
            }
        }

        self.enabledStates = defaults
        self.googleAccountEmail = loadedEmail
        self.statuses = [:]
        refreshStatuses()
    }

    public func isEnabled(_ id: ConnectorID) -> Bool {
        enabledStates[id] ?? id.defaultEnabled
    }

    public func status(for id: ConnectorID) -> ConnectorStatus {
        statuses[id] ?? (isEnabled(id) ? .connected(detail: "") : .off)
    }

    public func setEnabled(_ id: ConnectorID, enabled: Bool) async {
        if enabled {
            enabledStates[id] = true
            persistState()
            await connect(id)
        } else {
            disconnect(id)
        }
    }

    public func connect(_ id: ConnectorID) async {
        enabledStates[id] = true
        persistState()
        statuses[id] = .connecting

        switch id {
        case .calendar:
            await connectCalendar()
        case .reminders:
            await connectReminders()
        case .gmail, .googleDrive:
            await connectGoogleConnector(id)
        case .browserData:
            statuses[.browserData] = .connected(detail: "Local Browser Data")
        case .screenVision:
            if CGPreflightScreenCaptureAccess() {
                statuses[.screenVision] = .connected(detail: "Screen Reading")
            } else if MorphEnvironment.isTestingEnvironment {
                statuses[.screenVision] = .needsSetup("Allow Screen Recording in System Settings")
            } else {
                _ = CGRequestScreenCaptureAccess()
                statuses[.screenVision] = CGPreflightScreenCaptureAccess()
                    ? .connected(detail: "Screen Reading")
                    : .needsSetup("Allow Screen Recording in System Settings")
            }
        }
    }

    public func disconnect(_ id: ConnectorID) {
        enabledStates[id] = false
        statuses[id] = .off
        persistState()
    }

    public func signOutGoogle() {
        try? oauthConnector.clearTokens()
        googleAccountEmail = nil
        for id in [ConnectorID.gmail, .googleDrive] {
            enabledStates[id] = false
            statuses[id] = .off
        }
        if isEnabled(.calendar) {
            refreshStatuses()
        }
        persistState()
    }

    public func refreshStatuses() {
        googleAccountEmail = oauthConnector.storedAccountEmail() ?? googleAccountEmail
        for id in ConnectorID.allCases {
            guard isEnabled(id) else {
                statuses[id] = .off
                continue
            }
            statuses[id] = evaluatePassiveStatus(for: id)
        }
    }

    // MARK: - Private Helpers

    private func evaluatePassiveStatus(for id: ConnectorID) -> ConnectorStatus {
        switch id {
        case .calendar:
            let auth = EKEventStore.authorizationStatus(for: .event)
            if auth == .fullAccess {
                let hasGoogleCal = oauthConnector.hasStoredTokens()
                    && oauthConnector.storedScopes().contains("https://www.googleapis.com/auth/calendar.events")
                return .connected(detail: hasGoogleCal ? "Apple & Google Calendar" : "Apple Calendar")
            }
            return .needsSetup("Allow Calendar access in System Settings")

        case .reminders:
            let auth = EKEventStore.authorizationStatus(for: .reminder)
            if auth == .fullAccess {
                return .connected(detail: "Apple Reminders")
            }
            return .needsSetup("Allow Reminders access in System Settings")

        case .gmail, .googleDrive:
            if !oauthConnector.hasClientCredentials() {
                return .needsSetup("Add Google OAuth Client ID")
            }
            if oauthConnector.hasStoredTokens() {
                let granted = Set(oauthConnector.storedScopes())
                if granted.isEmpty || id.requiredGoogleScopes.allSatisfy({ granted.contains($0) }) {
                    return .connected(detail: googleAccountEmail ?? "Google Account")
                }
                return .needsSetup("Reconnect to grant \(id.displayName) permission")
            }
            return .needsSetup("Sign in with Google")

        case .browserData:
            return .connected(detail: "Local Browser Data")

        case .screenVision:
            return CGPreflightScreenCaptureAccess()
                ? .connected(detail: "Screen Reading")
                : .needsSetup("Allow Screen Recording in System Settings")
        }
    }

    private func connectCalendar() async {
        let current = EKEventStore.authorizationStatus(for: .event)
        if current == .fullAccess {
            statuses[.calendar] = evaluatePassiveStatus(for: .calendar)
            return
        }
        if MorphEnvironment.isTestingEnvironment {
            statuses[.calendar] = .needsSetup("Allow Calendar access in System Settings")
            return
        }
        do {
            let store = EKEventStore()
            let granted = try await store.requestFullAccessToEvents()
            if granted {
                statuses[.calendar] = evaluatePassiveStatus(for: .calendar)
            } else {
                statuses[.calendar] = .needsSetup("Allow Calendar access in System Settings")
            }
        } catch {
            statuses[.calendar] = .error(error.localizedDescription)
        }
    }

    private func connectReminders() async {
        let current = EKEventStore.authorizationStatus(for: .reminder)
        if current == .fullAccess {
            statuses[.reminders] = .connected(detail: "Apple Reminders")
            return
        }
        if MorphEnvironment.isTestingEnvironment {
            statuses[.reminders] = .needsSetup("Allow Reminders access in System Settings")
            return
        }
        do {
            let store = EKEventStore()
            let granted = try await store.requestFullAccessToReminders()
            if granted {
                statuses[.reminders] = .connected(detail: "Apple Reminders")
            } else {
                statuses[.reminders] = .needsSetup("Allow Reminders access in System Settings")
            }
        } catch {
            statuses[.reminders] = .error(error.localizedDescription)
        }
    }

    private func connectGoogleConnector(_ id: ConnectorID) async {
        guard oauthConnector.hasClientCredentials() else {
            statuses[id] = .needsSetup("Add Google OAuth Client ID")
            return
        }

        do {
            _ = try await oauthConnector.validAccessToken(forScopes: id.requiredGoogleScopes)
            googleAccountEmail = oauthConnector.storedAccountEmail()
            statuses[id] = .connected(detail: googleAccountEmail ?? "Google Account")
            persistState()
            return
        } catch GoogleOAuthError.notAuthenticated, GoogleOAuthError.insufficientScopes {
            // Proceed to interactive PKCE loopback sign-in below.
        } catch {
            statuses[id] = .error(error.localizedDescription)
            return
        }

        if MorphEnvironment.isTestingEnvironment {
            statuses[id] = .needsSetup("Sign in with Google")
            return
        }

        do {
            let scopes = combinedGoogleScopes(including: id)
            let session = try await oauthConnector.authenticate(scopes: scopes)
            googleAccountEmail = session.email ?? oauthConnector.storedAccountEmail()
            persistState()
            statuses[id] = .connected(detail: googleAccountEmail ?? "Google Account")
            // Also refresh any other enabled Google connector whose scopes are now satisfied.
            for other in [ConnectorID.gmail, .googleDrive, .calendar] where other != id && isEnabled(other) {
                statuses[other] = evaluatePassiveStatus(for: other)
            }
        } catch GoogleOAuthError.cancelled {
            enabledStates[id] = false
            statuses[id] = .off
            persistState()
        } catch GoogleOAuthError.missingClientCredentials {
            statuses[id] = .needsSetup("Add Google OAuth Client ID")
        } catch {
            statuses[id] = .error(error.localizedDescription)
        }
    }

    private func combinedGoogleScopes(including id: ConnectorID) -> [String] {
        var scopes = id.requiredGoogleScopes
        for candidate in [ConnectorID.gmail, .googleDrive, .calendar] where isEnabled(candidate) {
            for scope in candidate.requiredGoogleScopes where !scopes.contains(scope) {
                scopes.append(scope)
            }
        }
        return scopes
    }

    private func persistState() {
        let state = ConnectorsPersistedState(
            enabled: Dictionary(uniqueKeysWithValues: enabledStates.map { ($0.key.rawValue, $0.value) }),
            googleAccountEmail: googleAccountEmail
        )
        do {
            let dir = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            // Non-fatal persistence failure; keep in-memory state intact.
        }
    }
}
