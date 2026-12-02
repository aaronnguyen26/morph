import Foundation
import Combine
import SwiftUI
import UserNotifications

public enum CalendarViewMode: String, CaseIterable, Identifiable, Codable {
    case day = "1 Day"
    case threeDay = "3 Days"
    case week = "Week"
    case month = "Month"
    
    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .day: return "1D"
        case .threeDay: return "3D"
        case .week: return "W"
        case .month: return "M"
        }
    }
    
    public var iconName: String {
        switch self {
        case .day: return "calendar.day.timeline.left"
        case .threeDay: return "calendar.day.timeline.leading"
        case .week: return "calendar.badge.clock"
        case .month: return "calendar"
        }
    }
}

@MainActor
public final class CalendarModel: ObservableObject {
    @Published public var selectedDate: Date = Date() {
        didSet {
            if isMacCalendarSyncEnabled && eventKitEngine.isAuthorized {
                _ = eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
                mergeAllEvents()
            }
        }
    }
    @Published public var displayedMonth: Date = Date()
    @Published public var viewMode: CalendarViewMode = .month {
        didSet {
            UserDefaults.standard.set(viewMode.rawValue, forKey: "com.morph.calendar_view_mode")
        }
    }
    @Published public var events: [CalendarEvent] = []
    @Published public var isSyncing: Bool = false
    @Published public var activeAlertEvent: CalendarEvent?
    @Published public var showNotchAlert: Bool = false
    @Published public var configuredUserEmail: String?
    @Published public var isSignedIn: Bool = false
    @Published public var isAddingEvent: Bool = false
    @Published public var notificationsEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: "com.morph.calendar.notifications_enabled")
        }
    }
    @Published public var notificationLeadMinutes: Int = 10 {
        didSet {
            UserDefaults.standard.set(notificationLeadMinutes, forKey: "com.morph.calendar.lead_minutes")
        }
    }
    @Published public var isMacCalendarSyncEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isMacCalendarSyncEnabled, forKey: "com.morph.calendar.enable_mac_calendar")
        }
    }
    private var sentNotificationEventIDs = Set<String>()
    public var deletedEventIDs = Set<String>()
    
    public let engine: GoogleCalendarEngine
    public let eventKitEngine: EventKitCalendarEngine
    public let icsEngine: GoogleICSEngine
    public let apiBridge: GoogleCalendarAPIBridge
    private var cancellables = Set<AnyCancellable>()
    private var alertTimer: AnyCancellable?
    private var liveSyncTimer: AnyCancellable?
    
    private static var isTestingEnvironment: Bool {
        return MorphEnvironment.isTestingEnvironment
    }
    
    public init(
        engine: GoogleCalendarEngine? = nil,
        eventKitEngine: EventKitCalendarEngine? = nil,
        icsEngine: GoogleICSEngine? = nil,
        apiBridge: GoogleCalendarAPIBridge? = nil
    ) {
        if let engine = engine {
            self.engine = engine
        } else if Self.isTestingEnvironment {
            self.engine = GoogleCalendarEngine()
        } else {
            self.engine = GoogleCalendarEngine.shared
        }
        
        if let ek = eventKitEngine {
            self.eventKitEngine = ek
        } else if Self.isTestingEnvironment {
            self.eventKitEngine = EventKitCalendarEngine()
        } else {
            self.eventKitEngine = EventKitCalendarEngine.shared
        }
        
        if let ics = icsEngine {
            self.icsEngine = ics
        } else if Self.isTestingEnvironment {
            self.icsEngine = GoogleICSEngine()
        } else {
            self.icsEngine = GoogleICSEngine.shared
        }
        
        if let api = apiBridge {
            self.apiBridge = api
        } else if Self.isTestingEnvironment {
            self.apiBridge = GoogleCalendarAPIBridge()
        } else {
            self.apiBridge = GoogleCalendarAPIBridge.shared
        }
        
        self.events = []
        if UserDefaults.standard.object(forKey: "com.morph.calendar.notifications_enabled") != nil {
            self.notificationsEnabled = UserDefaults.standard.bool(forKey: "com.morph.calendar.notifications_enabled")
        }
        if UserDefaults.standard.object(forKey: "com.morph.calendar.lead_minutes") != nil {
            let savedLead = UserDefaults.standard.integer(forKey: "com.morph.calendar.lead_minutes")
            if savedLead > 0 {
                self.notificationLeadMinutes = savedLead
            }
        }
        if UserDefaults.standard.object(forKey: "com.morph.calendar.enable_mac_calendar") != nil {
            self.isMacCalendarSyncEnabled = UserDefaults.standard.bool(forKey: "com.morph.calendar.enable_mac_calendar")
        } else {
            self.isMacCalendarSyncEnabled = false
        }
        
        if UserDefaults.standard.object(forKey: "com.morph.calendar_view_mode") != nil,
           let savedMode = UserDefaults.standard.string(forKey: "com.morph.calendar_view_mode"),
           let mode = CalendarViewMode(rawValue: savedMode) {
            self.viewMode = mode
        }
        
        setupEngineObservers()
        startAlertWatcher()
        
        if !Self.isTestingEnvironment {
            requestNotificationPermission()
            if configuredUserEmail == nil {
                self.configuredUserEmail = "aaronn.nguyen.work@gmail.com"
                self.isSignedIn = true
            }
            if self.isMacCalendarSyncEnabled && self.eventKitEngine.isAuthorized {
                _ = self.eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
                mergeAllEvents()
            }
            Task {
                await syncGoogleCalendarAndApiAsync()
            }
        }
    }
    
    private func setupEngineObservers() {
        engine.$isSyncing
            .assign(to: \.isSyncing, on: self)
            .store(in: &cancellables)
            
        engine.$isSignedIn
            .sink { [weak self] signedIn in
                guard let self = self else { return }
                if signedIn || self.configuredUserEmail != nil {
                    self.isSignedIn = true
                }
            }
            .store(in: &cancellables)
            
        engine.$configuredUserEmail
            .assign(to: \.configuredUserEmail, on: self)
            .store(in: &cancellables)
            
        engine.$rawEvents
            .sink { [weak self] newEvents in
                guard let self = self else { return }
                if self.configuredUserEmail != nil {
                    self.mergeAllEvents(overrideGoogleEvents: newEvents)
                } else if !newEvents.isEmpty {
                    self.mergeAllEvents(overrideGoogleEvents: newEvents)
                } else {
                    self.events = []
                    self.evaluateUpcomingAlerts()
                }
            }
            .store(in: &cancellables)
            
        eventKitEngine.$events
            .sink { [weak self] newEvents in
                guard let self = self else { return }
                if self.configuredUserEmail != nil {
                    self.mergeAllEvents(overrideEventKitEvents: newEvents)
                } else if !newEvents.isEmpty {
                    self.mergeAllEvents(overrideEventKitEvents: newEvents)
                }
            }
            .store(in: &cancellables)
            
        icsEngine.$events
            .sink { [weak self] newEvents in
                guard let self = self else { return }
                if self.configuredUserEmail != nil {
                    self.mergeAllEvents(overrideICSEvents: newEvents)
                } else if !newEvents.isEmpty {
                    self.mergeAllEvents(overrideICSEvents: newEvents)
                }
            }
            .store(in: &cancellables)
            
        apiBridge.$events
            .sink { [weak self] newEvents in
                guard let self = self else { return }
                if self.configuredUserEmail != nil {
                    self.mergeAllEvents(overrideAPIEvents: newEvents)
                } else if !newEvents.isEmpty {
                    self.mergeAllEvents(overrideAPIEvents: newEvents)
                }
            }
            .store(in: &cancellables)
            
        apiBridge.$isAuthenticated
            .sink { [weak self] isAuth in
                guard let self = self else { return }
                if isAuth {
                    self.isSignedIn = true
                    if self.configuredUserEmail == nil, let primary = self.apiBridge.primaryEmail {
                        self.configuredUserEmail = primary
                    }
                }
            }
            .store(in: &cancellables)
    }
    
    public func mergeAllEvents(
        overrideGoogleEvents: [CalendarEvent]? = nil,
        overrideEventKitEvents: [CalendarEvent]? = nil,
        overrideICSEvents: [CalendarEvent]? = nil,
        overrideAPIEvents: [CalendarEvent]? = nil
    ) {
        var combined: [CalendarEvent] = []
        var seenIDs = Set<String>()
        
        func isDeleted(_ evt: CalendarEvent) -> Bool {
            let rawId = evt.id.hasPrefix("gcal_") ? String(evt.id.dropFirst(5)) : evt.id
            return deletedEventIDs.contains(evt.id) || 
                   deletedEventIDs.contains(rawId) || 
                   deletedEventIDs.contains("gcal_\(rawId)")
        }
        
        func isAlreadyIncluded(_ evt: CalendarEvent) -> Bool {
            if isDeleted(evt) { return true }
            if seenIDs.contains(evt.id) { return true }
            return combined.contains { existing in
                existing.title.lowercased() == evt.title.lowercased() &&
                abs(existing.startTime.timeIntervalSince(evt.startTime)) < 90
            }
        }
        
        let googleEvents = overrideGoogleEvents ?? engine.rawEvents
        let ekEvents = overrideEventKitEvents ?? eventKitEngine.events
        let ics = overrideICSEvents ?? icsEngine.events
        let apiEvents = overrideAPIEvents ?? apiBridge.events
        
        // 1. Ingest Google Calendar REST API events (highest fidelity from Google Cloud OAuth)
        for evt in apiEvents {
            if !isAlreadyIncluded(evt) {
                seenIDs.insert(evt.id)
                combined.append(evt)
            }
        }
        
        // 2. Ingest Google Calendar Engine events
        for evt in googleEvents {
            if !isAlreadyIncluded(evt) {
                seenIDs.insert(evt.id)
                combined.append(evt)
            }
        }
        
        // 3. Ingest native macOS EventKit events (includes Google Calendar if connected in macOS)
        for evt in ekEvents {
            if !isAlreadyIncluded(evt) {
                seenIDs.insert(evt.id)
                combined.append(evt)
            }
        }
        
        // 4. Ingest Google private ICS Feed events
        for evt in ics {
            if !isAlreadyIncluded(evt) {
                seenIDs.insert(evt.id)
                combined.append(evt)
            }
        }
        
        // 5. Ingest optimistic local / user-added events in self.events that do not originate from external Google/EventKit/ICS sync feeds
        for evt in self.events {
            let isExternalFeedEvent = evt.id.hasPrefix("google_") || evt.id.hasPrefix("gcal_") || evt.id.hasPrefix("ics_")
            if !isExternalFeedEvent && !isAlreadyIncluded(evt) {
                seenIDs.insert(evt.id)
                combined.append(evt)
            }
        }
        
        let finalEvents = combined
        
        if configuredUserEmail != nil {
            // Real profile user signed in: strictly show merged real events
            self.events = finalEvents.sorted(by: { $0.startTime < $1.startTime })
        } else if !finalEvents.isEmpty {
            self.events = finalEvents.sorted(by: { $0.startTime < $1.startTime })
        } else {
            self.events = []
        }
        
        evaluateUpcomingAlerts()
    }
    
    public func configureUser(email: String) {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.contains("@") else { return }
        self.configuredUserEmail = clean
        self.isSignedIn = true
        engine.configureAccount(email: clean)
        mergeAllEvents()
        
        // Seamlessly sync Google Calendar API and accounts without prompting for Apple Calendar
        if !Self.isTestingEnvironment {
            Task {
                await syncGoogleCalendarAndApiAsync()
            }
        }
    }
    
    public func clearUser() {
        self.configuredUserEmail = nil
        self.isSignedIn = false
        self.events = []
        self.activeAlertEvent = nil
        self.showNotchAlert = false
        engine.clearAccount()
        eventKitEngine.events = []
        icsEngine.events = []
    }

    
    private func startAlertWatcher() {
        // Watch for events starting within the next 15 minutes and trigger notch notification
        alertTimer = Timer.publish(every: 30, tolerance: 10, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self = self, !self.events.isEmpty else { return }
                self.evaluateUpcomingAlerts()
            }

        // Periodically poll Google Calendar REST API so browser edits reflect in Morph (3 min coalesced)
        guard !Self.isTestingEnvironment else { return }
        liveSyncTimer = Timer.publish(every: 180, tolerance: 30, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self = self else { return }
                guard (self.apiBridge.isAuthenticated || self.isSignedIn), !self.apiBridge.isSyncing else { return }
                Task { @MainActor in
                    await self.syncGoogleCalendarAndApiAsync()
                }
            }
    }
    
    public func requestNotificationPermission() {
        guard !Self.isTestingEnvironment else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            // System notification permission recorded
        }
    }
    
    public func toggleNotifications() {
        notificationsEnabled.toggle()
        if notificationsEnabled {
            requestNotificationPermission()
            evaluateUpcomingAlerts()
        }
    }
    
    public func cycleNotificationLeadMinutes() {
        switch notificationLeadMinutes {
        case 5: notificationLeadMinutes = 10
        case 10: notificationLeadMinutes = 15
        case 15: notificationLeadMinutes = 30
        default: notificationLeadMinutes = 5
        }
        evaluateUpcomingAlerts()
    }
    
    private var dismissedAlertEventIDs = Set<String>()
    private var alertAutoDismissTask: Task<Void, Never>?
    
    public func evaluateUpcomingAlerts() {
        if events.isEmpty {
            self.showNotchAlert = false
            self.activeAlertEvent = nil
            return
        }
        
        let now = Date()
        let leadSeconds = Double(notificationLeadMinutes * 60)
        let upcoming = events.filter { evt in
            let diff = evt.startTime.timeIntervalSince(now)
            return diff > 0 && diff <= leadSeconds && !dismissedAlertEventIDs.contains(evt.id)
        }
        
        if let next = upcoming.sorted(by: { $0.startTime < $1.startTime }).first {
            if self.activeAlertEvent?.id != next.id || !self.showNotchAlert {
                self.activeAlertEvent = next
                self.showNotchAlert = true
                
                // Cancel previous auto-dismiss task if any
                alertAutoDismissTask?.cancel()
                
                // Auto-dismiss the notch alert after 12 seconds so the collapsed island doesn't stay blocked
                alertAutoDismissTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 12_000_000_000)
                    guard let self = self, !Task.isCancelled else { return }
                    if self.activeAlertEvent?.id == next.id {
                        self.dismissNotchAlert(for: next.id)
                    }
                }
                
                // Dispatch native macOS notification if enabled and not already sent for this event instance
                if notificationsEnabled && !sentNotificationEventIDs.contains(next.id) {
                    dispatchSystemNotification(for: next)
                    sentNotificationEventIDs.insert(next.id)
                }
            }
        } else {
            self.showNotchAlert = false
            self.activeAlertEvent = nil
        }
    }
    
    private func dispatchSystemNotification(for event: CalendarEvent) {
        guard !Self.isTestingEnvironment else { return }
        let content = UNMutableNotificationContent()
        content.title = "Upcoming Meeting in \(event.minutesUntilStart)m"
        content.subtitle = event.title
        var bodyText = event.formattedTimeRange
        if let loc = event.location, !loc.isEmpty {
            bodyText += " • \(loc)"
        }
        if event.meetLink != nil {
            bodyText += " • Google Meet attached"
        }
        content.body = bodyText
        content.sound = .default
        
        let request = UNNotificationRequest(
            identifier: "morph_cal_\(event.id)",
            content: content,
            trigger: nil // Deliver immediately
        )
        
        UNUserNotificationCenter.current().add(request) { _ in }
    }
    
    public func dismissNotchAlert(for eventId: String? = nil) {
        if let id = eventId ?? activeAlertEvent?.id {
            dismissedAlertEventIDs.insert(id)
        }
        alertAutoDismissTask?.cancel()
        alertAutoDismissTask = nil
        showNotchAlert = false
        activeAlertEvent = nil
    }
    
    public struct CalendarBriefingInfo: Equatable {
        public let headline: String
        public let detail: String
        public let meetLink: String?
        public let event: CalendarEvent?
        
        public init(headline: String, detail: String, meetLink: String? = nil, event: CalendarEvent? = nil) {
            self.headline = headline
            self.detail = detail
            self.meetLink = meetLink
            self.event = event
        }
    }
    
    public func fetchTodayBriefing() -> CalendarBriefingInfo {
        let cal = Calendar.current
        let todayEvents = events.filter { cal.isDate($0.startTime, inSameDayAs: Date()) }
            .sorted(by: { $0.startTime < $1.startTime })
            
        let now = Date()
        let upcoming = todayEvents.filter { $0.endTime > now }
        
        if let next = upcoming.first {
            let formatter = DateFormatter()
            formatter.dateFormat = "h:mm a"
            let timeStr = formatter.string(from: next.startTime)
            
            let diffMinutes = Int(next.startTime.timeIntervalSince(now) / 60)
            let relativeText: String
            if diffMinutes > 0 {
                relativeText = "in \(diffMinutes)m"
            } else if diffMinutes == 0 {
                relativeText = "starting now"
            } else {
                relativeText = "in progress"
            }
            
            let headline = "\(timeStr) • \(next.title)"
            let detail = "(\(relativeText))"
            return CalendarBriefingInfo(headline: headline, detail: detail, meetLink: next.meetLink, event: next)
        } else if !todayEvents.isEmpty {
            return CalendarBriefingInfo(
                headline: "Done for today",
                detail: "\(todayEvents.count) event\(todayEvents.count == 1 ? "" : "s") completed",
                meetLink: nil,
                event: nil
            )
        } else {
            return CalendarBriefingInfo(
                headline: "No events today",
                detail: "Schedule is completely clear",
                meetLink: nil,
                event: nil
            )
        }
    }
    
    public var nextUpcomingEvent: CalendarEvent? {
        let now = Date()
        return events
            .filter { $0.endTime > now }
            .sorted(by: { $0.startTime < $1.startTime })
            .first
    }
    
    public var eventsForSelectedDate: [CalendarEvent] {
        return eventsForDate(selectedDate)
            .sorted(by: { $0.startTime < $1.startTime })
    }
    
    public func eventsForDate(_ date: Date) -> [CalendarEvent] {
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: date)
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        return events.filter { evt in
            if evt.isAllDay {
                if cal.isDate(evt.startTime, inSameDayAs: date) {
                    return true
                }
                // Single-day all-day events/tasks (<= 24h) belong strictly to their start day
                if evt.endTime.timeIntervalSince(evt.startTime) <= 86401 {
                    return false
                }
                let inclusiveEnd = evt.endTime.addingTimeInterval(-1)
                return evt.startTime < dayEnd && inclusiveEnd >= dayStart
            }
            if cal.isDate(evt.startTime, inSameDayAs: date) {
                return true
            }
            return evt.startTime < dayEnd && evt.endTime > dayStart
        }
    }
    
    public var availableCalendarLabels: [CalendarLabelOption] {
        if !apiBridge.availableCalendars.isEmpty {
            return apiBridge.availableCalendars.map { cal in
                let color = cal.colorHex ?? (cal.isPrimary ? "#3b6fb5" : "#6ab7ff")
                return CalendarLabelOption(id: cal.id, name: cal.summary, colorHex: color, isPrimary: cal.isPrimary)
            }
        }
        
        // Secondary fallback: extract unique calendar names and colors from existing loaded events
        var seenNames = Set<String>()
        var options: [CalendarLabelOption] = []
        for evt in events {
            if let name = evt.calendarName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, !seenNames.contains(name.lowercased()) {
                seenNames.insert(name.lowercased())
                let hex = evt.colorHex ?? "#6ab7ff"
                options.append(CalendarLabelOption(id: name.lowercased(), name: name, colorHex: hex, isPrimary: options.isEmpty))
            }
        }
        if !options.isEmpty {
            return options
        }
        
        // Final fallback: standard Google Calendar palette with recognizable names
        return [
            CalendarLabelOption(id: "primary", name: "Personal", colorHex: "#4285f4", isPrimary: true),
            CalendarLabelOption(id: "work", name: "Work", colorHex: "#34a853", isPrimary: false),
            CalendarLabelOption(id: "study", name: "Study", colorHex: "#a142f4", isPrimary: false),
            CalendarLabelOption(id: "focus", name: "Focus", colorHex: "#f4511e", isPrimary: false),
            CalendarLabelOption(id: "general", name: "General", colorHex: "#039be5", isPrimary: false)
        ]
    }
    
    public func previousMonth() {
        if let prev = Calendar.current.date(byAdding: .month, value: -1, to: displayedMonth) {
            displayedMonth = prev
        }
    }
    
    public func nextMonth() {
        if let next = Calendar.current.date(byAdding: .month, value: 1, to: displayedMonth) {
            displayedMonth = next
        }
    }
    
    // MARK: - Multi-Day & View Mode Navigation Helpers
    public func datesForThreeDays(startingFrom baseDate: Date? = nil) -> [Date] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: baseDate ?? selectedDate)
        return (0..<3).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
    }
    
    public func eventsForThreeDays(startingFrom baseDate: Date? = nil) -> [Date: [CalendarEvent]] {
        var map: [Date: [CalendarEvent]] = [:]
        for day in datesForThreeDays(startingFrom: baseDate) {
            map[day] = eventsForDate(day)
        }
        return map
    }
    
    public func datesForCurrentWeek(containing baseDate: Date? = nil) -> [Date] {
        let cal = Calendar.current
        let target = baseDate ?? selectedDate
        let weekday = cal.component(.weekday, from: target) // 1 = Sunday, 2 = Monday, ...
        // We align Monday as the first day of the week
        let daysToSubtract = (weekday == 1) ? 6 : (weekday - 2)
        guard let monday = cal.date(byAdding: .day, value: -daysToSubtract, to: cal.startOfDay(for: target)) else {
            return [target]
        }
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: monday) }
    }
    
    public func eventsForCurrentWeek(containing baseDate: Date? = nil) -> [Date: [CalendarEvent]] {
        var map: [Date: [CalendarEvent]] = [:]
        for day in datesForCurrentWeek(containing: baseDate) {
            map[day] = eventsForDate(day)
        }
        return map
    }
    
    public func nextPeriod() {
        let cal = Calendar.current
        switch viewMode {
        case .day:
            if let next = cal.date(byAdding: .day, value: 1, to: selectedDate) {
                selectedDate = next
                displayedMonth = next
            }
        case .threeDay:
            if let next = cal.date(byAdding: .day, value: 3, to: selectedDate) {
                selectedDate = next
                displayedMonth = next
            }
        case .week:
            let weekday = cal.component(.weekday, from: selectedDate)
            let monOffset = (weekday == 1) ? -6 : (2 - weekday)
            let currentMonday = cal.date(byAdding: .day, value: monOffset, to: cal.startOfDay(for: selectedDate)) ?? selectedDate
            if let nextMonday = cal.date(byAdding: .day, value: 7, to: currentMonday) {
                selectedDate = nextMonday
                displayedMonth = nextMonday
            }
        case .month:
            nextMonth()
        }
    }
    
    public func previousPeriod() {
        let cal = Calendar.current
        switch viewMode {
        case .day:
            if let prev = cal.date(byAdding: .day, value: -1, to: selectedDate) {
                selectedDate = prev
                displayedMonth = prev
            }
        case .threeDay:
            if let prev = cal.date(byAdding: .day, value: -3, to: selectedDate) {
                selectedDate = prev
                displayedMonth = prev
            }
        case .week:
            let weekday = cal.component(.weekday, from: selectedDate)
            let monOffset = (weekday == 1) ? -6 : (2 - weekday)
            let currentMonday = cal.date(byAdding: .day, value: monOffset, to: cal.startOfDay(for: selectedDate)) ?? selectedDate
            if let prevMonday = cal.date(byAdding: .day, value: -7, to: currentMonday) {
                selectedDate = prevMonday
                displayedMonth = prevMonday
            }
        case .month:
            previousMonth()
        }
    }
    
    public func goToToday() {
        displayedMonth = Date()
        selectedDate = Date()
    }
    
    public func syncWithGoogle() {
        engine.refresh()
        if isMacCalendarSyncEnabled && eventKitEngine.isAuthorized {
            _ = eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
            mergeAllEvents()
        }
        if let feed = icsEngine.feedURL {
            Task {
                _ = await icsEngine.sync(feedURL: feed)
                await MainActor.run {
                    self.mergeAllEvents()
                }
            }
        }
        if !Self.isTestingEnvironment {
            Task {
                let apiEvents = await apiBridge.fetchAllGoogleCalendarEvents()
                await MainActor.run {
                    if !apiEvents.isEmpty {
                        self.isSignedIn = true
                    }
                    self.mergeAllEvents()
                }
            }
        }
    }
    
    public func signInWithGoogle() {
        // 1. Open Google sign-in directly in Morph's Calendar Engine window and browser fallback
        engine.loadGoogleSignIn()
        engine.openGoogleSignInInBrowser()
        
        // 2. Automatically sync Google API bridge and Chrome accounts without touching Mac Calendar
        Task {
            await syncGoogleCalendarAndApiAsync()
        }
    }
    
    /// Syncs with the native macOS system calendar ONLY if explicitly enabled or requested by the user.
    /// By default (`requestPermissionIfNeeded: false`), this never prompts macOS TCC permission dialogs.
    public func syncWithSystemCalendar(requestPermissionIfNeeded: Bool = false) {
        Task {
            await syncWithSystemCalendarAsync(requestPermissionIfNeeded: requestPermissionIfNeeded)
        }
    }
    
    public func syncWithSystemCalendarAsync(requestPermissionIfNeeded: Bool = false) async {
        if requestPermissionIfNeeded {
            self.isMacCalendarSyncEnabled = true
            let granted = await eventKitEngine.requestAccess()
            if granted {
                _ = eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
                self.isSignedIn = true
                mergeAllEvents()
            }
        } else if isMacCalendarSyncEnabled && eventKitEngine.isAuthorized {
            _ = eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
            mergeAllEvents()
        }
        
        // Sync Google Calendar API events and Chrome accounts
        await syncGoogleCalendarAndApiAsync()
    }
    
    /// User-initiated action to explicitly request access to macOS Apple Calendar
    public func requestMacCalendarAccess() {
        syncWithSystemCalendar(requestPermissionIfNeeded: true)
    }
    
    /// Syncs Google Calendar via API Bridge and Chrome browser session.
    /// This NEVER prompts for macOS Apple Calendar (EventKit) permissions.
    public func syncGoogleCalendarAndApiAsync() async {
        if isMacCalendarSyncEnabled && eventKitEngine.isAuthorized {
            _ = eventKitEngine.fetchEvents(for: selectedDate, matchingEmail: configuredUserEmail)
            mergeAllEvents()
        }
        
        // Ingest Google Calendar API events if OAuth tokens are available
        if !Self.isTestingEnvironment {
            let apiEvents = await apiBridge.fetchAllGoogleCalendarEvents()
            if !apiEvents.isEmpty {
                self.isSignedIn = true
            }
            mergeAllEvents()
        }
        
        // If user is already authenticated in Chrome, detect Chrome accounts
        checkChromeGoogleAccountSync()
    }
    
    /// Checks if user is signed in to Google in Chrome and syncs the account
    public func checkChromeGoogleAccountSync() {
        guard !Self.isTestingEnvironment else { return }
        let path = ("~/Library/Application Support/Google/Chrome/Default/Preferences" as NSString).expandingTildeInPath
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accounts = json["account_info"] as? [[String: Any]] else {
            return
        }
        
        let chromeEmails = accounts.compactMap { $0["email"] as? String }
        if let targetEmail = configuredUserEmail {
            if chromeEmails.contains(where: { $0.lowercased() == targetEmail.lowercased() }) {
                self.isSignedIn = true
            }
        } else if let firstEmail = chromeEmails.first {
            self.configuredUserEmail = firstEmail
            self.isSignedIn = true
        }
    }
    
    public func openGoogleCalendarInBrowser() {
        engine.openGoogleCalendarInBrowser()
    }
    
    public func openGoogleCalendar() {
        engine.openGoogleCalendarInBrowser()
    }
    
    public func openMacCalendarApp() {
        eventKitEngine.openMacCalendarApp()
    }
    
    public func openInternetAccountsSettings() {
        eventKitEngine.openInternetAccountsSettings()
    }
    
    public func addQuickEvent(
        title: String,
        durationMinutes: Int = 30,
        startHour: Int? = nil,
        startMinute: Int = 0,
        isAllDay: Bool = false,
        addMeetLink: Bool = false,
        description: String? = nil,
        location: String? = nil,
        targetCalendarId: String? = nil,
        colorHex: String? = nil,
        calendarName: String? = nil,
        timeZoneIdentifier: String? = nil
    ) {
        let cal = Calendar.current
        let now = Date()
        
        let start: Date
        let end: Date
        
        if isAllDay {
            var startComponents = cal.dateComponents([.year, .month, .day], from: selectedDate)
            startComponents.hour = 0
            startComponents.minute = 0
            startComponents.second = 0
            let dayStart = cal.date(from: startComponents) ?? cal.startOfDay(for: selectedDate)
            start = dayStart
            end = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        } else {
            // Base start time on selectedDate with specified hour or current hour + 1
            var startComponents = cal.dateComponents([.year, .month, .day], from: selectedDate)
            if let hour = startHour {
                startComponents.hour = hour
                startComponents.minute = startMinute
            } else {
                let nowComponents = cal.dateComponents([.hour, .minute], from: now)
                let targetHour = (nowComponents.hour ?? 12) + 1
                startComponents.hour = min(targetHour, 23)
                startComponents.minute = 0
            }
            startComponents.second = 0
            
            start = cal.date(from: startComponents) ?? now.addingTimeInterval(3600)
            end = start.addingTimeInterval(Double(durationMinutes * 60))
        }
        
        let initialMeet = (addMeetLink && !isAllDay) ? "https://meet.google.com/new" : nil
        let eventDesc = description ?? (isAllDay ? "All-Day Event / Deadline via Morph" : "Created via Morph Dynamic Notch")
        let eventLoc = location ?? (addMeetLink && !isAllDay ? "Google Meet" : nil)
        
        // Optimistically create local CalendarEvent
        let localEvent = CalendarEvent(
            id: "local_\(UUID().uuidString)",
            title: title,
            description: eventDesc,
            startTime: start,
            endTime: end,
            isAllDay: isAllDay,
            meetLink: initialMeet,
            location: eventLoc,
            colorHex: colorHex,
            calendarName: calendarName
        )
        if !events.contains(where: { $0.id == localEvent.id }) {
            events.append(localEvent)
            events.sort(by: { $0.startTime < $1.startTime })
        }
        evaluateUpcomingAlerts()
        
        // 1. Direct Google Calendar REST API event creation (updates user's real Google Calendar)
        if !Self.isTestingEnvironment {
            Task {
                if let apiCreated = await apiBridge.createGoogleCalendarEvent(
                    title: title,
                    startTime: start,
                    endTime: end,
                    isAllDay: isAllDay,
                    description: eventDesc,
                    location: eventLoc,
                    addMeetLink: addMeetLink && !isAllDay,
                    calendarId: targetCalendarId,
                    colorHex: colorHex,
                    calendarName: calendarName,
                    timeZoneIdentifier: timeZoneIdentifier
                ) {
                    await MainActor.run {
                        // Replace optimistic local event with real Google Calendar event ID
                        self.events.removeAll(where: { $0.id == localEvent.id })
                        if !self.events.contains(where: { $0.id == apiCreated.id }) {
                            self.events.append(apiCreated)
                            self.events.sort(by: { $0.startTime < $1.startTime })
                        }
                        self.evaluateUpcomingAlerts()
                    }
                }
            }
        }
        
        // 2. Also save to EventKit if authorized and explicitly enabled (and not running in automated tests)
        if !Self.isTestingEnvironment,
           isMacCalendarSyncEnabled,
           eventKitEngine.isAuthorized,
           let created = eventKitEngine.createEvent(
            title: title,
            startDate: start,
            endDate: end,
            description: eventDesc,
            location: eventLoc,
            url: (addMeetLink && !isAllDay) ? URL(string: "https://meet.google.com/new") : nil,
            matchingEmail: configuredUserEmail
           ) {
            self.events.removeAll(where: { $0.id == localEvent.id })
            if !self.events.contains(where: { $0.id == created.id }) {
                self.events.append(created)
                self.events.sort(by: { $0.startTime < $1.startTime })
            }
            self.evaluateUpcomingAlerts()
        }
    }
    
    public func addQuickEvent(
        title: String,
        startTime: Date,
        endTime: Date? = nil,
        durationMinutes: Int = 30,
        isAllDay: Bool = false,
        hasMeetLink: Bool = false,
        description: String? = nil,
        location: String? = nil,
        colorHex: String? = nil,
        targetCalendarId: String? = nil,
        calendarName: String? = nil,
        customMeetLink: String? = nil,
        timeZoneIdentifier: String? = nil
    ) {
        let cal = Calendar.current
        self.selectedDate = startTime
        
        let start: Date
        let end: Date
        
        if isAllDay {
            let startDay = cal.startOfDay(for: startTime)
            let oneDayEnd = cal.date(byAdding: .day, value: 1, to: startDay) ?? startDay.addingTimeInterval(86400)
            start = startDay
            if let specifiedEnd = endTime, specifiedEnd > oneDayEnd {
                let endDayStart = cal.startOfDay(for: specifiedEnd)
                end = cal.date(byAdding: .day, value: 1, to: endDayStart) ?? endDayStart.addingTimeInterval(86400)
            } else {
                end = oneDayEnd
            }
        } else {
            start = startTime
            if let specifiedEnd = endTime, specifiedEnd > startTime {
                end = specifiedEnd
            } else {
                end = startTime.addingTimeInterval(Double(durationMinutes * 60))
            }
        }
        
        let trimmedLink = customMeetLink?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCustomLink = (trimmedLink?.isEmpty == false) ? trimmedLink : nil
        let initialMeet = isAllDay ? nil : (resolvedCustomLink ?? (hasMeetLink ? "https://meet.google.com/new" : nil))
        let eventDesc = description ?? (isAllDay ? "All-Day Event / Task via Morph" : "Created via Morph Dynamic Notch")
        let eventLoc = location ?? (initialMeet != nil ? (initialMeet!.lowercased().contains("zoom") ? "Zoom" : "Google Meet") : nil)
        
        // Optimistically create local CalendarEvent
        let localEvent = CalendarEvent(
            id: "local_\(UUID().uuidString)",
            title: title,
            description: eventDesc,
            startTime: start,
            endTime: end,
            isAllDay: isAllDay,
            meetLink: initialMeet,
            location: eventLoc,
            colorHex: colorHex,
            calendarName: calendarName
        )
        if !events.contains(where: { $0.id == localEvent.id }) {
            events.append(localEvent)
            events.sort(by: { $0.startTime < $1.startTime })
        }
        evaluateUpcomingAlerts()
        
        // 1. Direct Google Calendar REST API event creation (updates user's real Google Calendar)
        if !Self.isTestingEnvironment {
            Task {
                if let apiCreated = await apiBridge.createGoogleCalendarEvent(
                    title: title,
                    startTime: start,
                    endTime: end,
                    isAllDay: isAllDay,
                    description: eventDesc,
                    location: eventLoc,
                    addMeetLink: hasMeetLink && !isAllDay,
                    calendarId: targetCalendarId,
                    colorHex: colorHex,
                    calendarName: calendarName,
                    timeZoneIdentifier: timeZoneIdentifier
                ) {
                    await MainActor.run {
                        self.events.removeAll(where: { $0.id == localEvent.id })
                        if !self.events.contains(where: { $0.id == apiCreated.id }) {
                            self.events.append(apiCreated)
                            self.events.sort(by: { $0.startTime < $1.startTime })
                        }
                        self.evaluateUpcomingAlerts()
                    }
                }
            }
        }
        
        // 2. Also save to EventKit if authorized and explicitly enabled (and not running in automated tests)
        if !Self.isTestingEnvironment,
           isMacCalendarSyncEnabled,
           eventKitEngine.isAuthorized,
           let created = eventKitEngine.createEvent(
            title: title,
            startDate: start,
            endDate: end,
            description: eventDesc,
            location: eventLoc,
            url: (hasMeetLink && !isAllDay) ? URL(string: "https://meet.google.com/new") : nil,
            matchingEmail: configuredUserEmail
           ) {
            self.events.removeAll(where: { $0.id == localEvent.id })
            if !self.events.contains(where: { $0.id == created.id }) {
                self.events.append(created)
                self.events.sort(by: { $0.startTime < $1.startTime })
            }
            self.evaluateUpcomingAlerts()
        }
    }
    
    public func deleteEvent(id: String) {
        // 1. Record ID and its prefixed/unprefixed variants in deletedEventIDs to prevent resurrection
        deletedEventIDs.insert(id)
        let rawId = id.hasPrefix("gcal_") ? String(id.dropFirst(5)) : id
        deletedEventIDs.insert(rawId)
        deletedEventIDs.insert("gcal_\(rawId)")
        
        // 2. Remove immediately from all in-memory arrays
        self.events.removeAll(where: { $0.id == id || $0.id == rawId || $0.id == "gcal_\(rawId)" })
        self.engine.rawEvents.removeAll(where: { $0.id == id || $0.id == rawId || $0.id == "gcal_\(rawId)" })
        self.apiBridge.events.removeAll(where: { $0.id == id || $0.id == rawId || $0.id == "gcal_\(rawId)" })
        self.eventKitEngine.events.removeAll(where: { $0.id == id || $0.id == rawId || $0.id == "gcal_\(rawId)" })
        self.icsEngine.events.removeAll(where: { $0.id == id || $0.id == rawId || $0.id == "gcal_\(rawId)" })
        
        if activeAlertEvent?.id == id || activeAlertEvent?.id == rawId || activeAlertEvent?.id == "gcal_\(rawId)" {
            dismissNotchAlert(for: id)
        }
        evaluateUpcomingAlerts()
        
        // 3. Dispatch deletion to Google Calendar API Bridge
        if !Self.isTestingEnvironment {
            Task {
                await apiBridge.deleteGoogleCalendarEvent(id: id)
            }
        }
        
        // 4. Dispatch deletion to EventKit if authorized and explicitly enabled
        if !Self.isTestingEnvironment && isMacCalendarSyncEnabled && eventKitEngine.isAuthorized {
            eventKitEngine.deleteEvent(id: id, matchingEmail: configuredUserEmail)
            eventKitEngine.deleteEvent(id: rawId, matchingEmail: configuredUserEmail)
        }
    }
    
    public func updateEvent(
        id: String,
        title: String,
        startTime: Date,
        endTime: Date,
        isAllDay: Bool = false,
        hasMeetLink: Bool = false,
        description: String? = nil,
        location: String? = nil,
        colorHex: String? = nil,
        targetCalendarId: String? = nil,
        calendarName: String? = nil,
        customMeetLink: String? = nil,
        timeZoneIdentifier: String? = nil
    ) {
        let rawId = id.hasPrefix("gcal_") ? String(id.dropFirst(5)) : id
        let existing = events.first(where: { $0.id == id || $0.id == rawId || $0.id == "gcal_\(rawId)" })
        let trimmedLink = customMeetLink?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCustomLink = (trimmedLink?.isEmpty == false) ? trimmedLink : nil
        let resolvedMeet = isAllDay ? nil : (resolvedCustomLink ?? (hasMeetLink ? (existing?.meetLink ?? "https://meet.google.com/new") : nil))
        let resolvedDesc = description ?? (isAllDay ? "All-Day Event / Task via Morph" : "Created via Morph Dynamic Notch")
        let resolvedLoc = location ?? (resolvedMeet != nil ? (resolvedMeet!.lowercased().contains("zoom") ? "Zoom" : "Google Meet") : nil)

        let updated = CalendarEvent(
            id: existing?.id ?? id,
            title: title,
            description: resolvedDesc,
            startTime: startTime,
            endTime: endTime,
            isAllDay: isAllDay,
            meetLink: resolvedMeet,
            location: resolvedLoc,
            attendees: existing?.attendees ?? [],
            colorHex: colorHex ?? existing?.colorHex,
            calendarName: calendarName ?? existing?.calendarName,
            hasAlerted: existing?.hasAlerted ?? false
        )

        func replaceIn(_ list: inout [CalendarEvent]) {
            if let idx = list.firstIndex(where: { $0.id == id || $0.id == rawId || $0.id == "gcal_\(rawId)" }) {
                list[idx] = updated
            } else {
                list.append(updated)
            }
            list.sort(by: { $0.startTime < $1.startTime })
        }

        replaceIn(&self.events)
        replaceIn(&self.apiBridge.events)
        replaceIn(&self.engine.rawEvents)
        evaluateUpcomingAlerts()

        if !Self.isTestingEnvironment {
            Task {
                if let remoteUpdated = await apiBridge.updateGoogleCalendarEvent(
                    id: id,
                    title: title,
                    startTime: startTime,
                    endTime: endTime,
                    isAllDay: isAllDay,
                    description: resolvedDesc,
                    location: resolvedLoc,
                    addMeetLink: hasMeetLink && !isAllDay,
                    calendarId: targetCalendarId,
                    colorHex: colorHex,
                    calendarName: calendarName,
                    timeZoneIdentifier: timeZoneIdentifier
                ) {
                    await MainActor.run {
                        self.mergeAllEvents()
                        let _ = remoteUpdated
                    }
                }
            }
        }
    }

    public func deleteEvent(_ event: CalendarEvent) {
        deleteEvent(id: event.id)
    }
}

