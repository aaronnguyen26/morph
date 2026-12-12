import XCTest
import SwiftUI
@testable import morph

@MainActor
final class CalendarMultiAccountTests: XCTestCase {
    
    func testAddMultipleGmailAccountsUpToFourWithDistinctColors() {
        let calendar = CalendarModel()
        
        let a1 = calendar.addAccount(email: "work@gmail.com", displayName: "Work")
        let a2 = calendar.addAccount(email: "personal@gmail.com", displayName: "Personal")
        let a3 = calendar.addAccount(email: "school@gmail.com", displayName: "School")
        let a4 = calendar.addAccount(email: "sideproject@gmail.com", displayName: "Side")
        
        XCTAssertNotNil(a1)
        XCTAssertNotNil(a2)
        XCTAssertNotNil(a3)
        XCTAssertNotNil(a4)
        XCTAssertEqual(calendar.accounts.count, 4)
        XCTAssertTrue(calendar.isSignedIn)
        
        // All 4 accounts are visible by default
        XCTAssertTrue(calendar.accounts.allSatisfy { $0.isVisible })
        
        // Each account receives a distinct palette color
        let colors = Set(calendar.accounts.map { $0.colorHex })
        XCTAssertEqual(colors.count, 4)
    }
    
    func testUnifiedCalendarDisplaysEventsFromAllFourAccountsSimultaneously() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "work@gmail.com", displayName: "Work")
        calendar.addAccount(email: "personal@gmail.com", displayName: "Personal")
        calendar.addAccount(email: "school@gmail.com", displayName: "School")
        calendar.addAccount(email: "side@gmail.com", displayName: "Side")
        
        let now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date()) ?? Date()
        let e1 = CalendarEvent(
            id: "gcal_work_1",
            title: "Morning Standup",
            startTime: now.addingTimeInterval(3600),
            endTime: now.addingTimeInterval(5400),
            calendarName: "Work",
            accountEmail: "work@gmail.com"
        )
        let e2 = CalendarEvent(
            id: "gcal_personal_1",
            title: "Lunch with Alex",
            startTime: now.addingTimeInterval(5400),
            endTime: now.addingTimeInterval(7200),
            calendarName: "Personal",
            accountEmail: "personal@gmail.com"
        )
        let e3 = CalendarEvent(
            id: "gcal_school_2",
            title: "Algorithms Lecture",
            startTime: now.addingTimeInterval(7200),
            endTime: now.addingTimeInterval(10800),
            calendarName: "School",
            accountEmail: "school@gmail.com"
        )
        let e4 = CalendarEvent(
            id: "gcal_side_3",
            title: "Design Review",
            startTime: now.addingTimeInterval(10800),
            endTime: now.addingTimeInterval(12600),
            calendarName: "Side",
            accountEmail: "side@gmail.com"
        )
        
        calendar.apiBridge.events = [e1, e2, e3, e4]
        calendar.mergeAllEvents()
        
        XCTAssertEqual(calendar.events.count, 4, "Unified calendar must show events from all 4 Gmail accounts in the same list")
        XCTAssertEqual(calendar.eventsForDate(now).count, 4)
    }
    
    func testTogglingAccountVisibilityFiltersUnifiedEventsWithoutSwitchingAccounts() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "a@gmail.com", displayName: "A")
        calendar.addAccount(email: "b@gmail.com", displayName: "B")
        calendar.addAccount(email: "c@gmail.com", displayName: "C")
        calendar.addAccount(email: "d@gmail.com", displayName: "D")
        
        let now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date()) ?? Date()
        calendar.apiBridge.events = [
            CalendarEvent(id: "gcal_a", title: "Event A", startTime: now.addingTimeInterval(600), endTime: now.addingTimeInterval(1200), accountEmail: "a@gmail.com"),
            CalendarEvent(id: "gcal_b", title: "Event B", startTime: now.addingTimeInterval(1200), endTime: now.addingTimeInterval(1800), accountEmail: "b@gmail.com"),
            CalendarEvent(id: "gcal_c", title: "Event C", startTime: now.addingTimeInterval(1800), endTime: now.addingTimeInterval(2400), accountEmail: "c@gmail.com"),
            CalendarEvent(id: "gcal_d", title: "Event D", startTime: now.addingTimeInterval(2400), endTime: now.addingTimeInterval(3000), accountEmail: "d@gmail.com")
        ]
        calendar.mergeAllEvents()
        XCTAssertEqual(calendar.events.count, 4)
        
        // Toggle B off -> A, C, D remain visible
        calendar.toggleAccountVisibility(email: "b@gmail.com")
        XCTAssertEqual(calendar.events.map(\.title), ["Event A", "Event C", "Event D"])
        
        // Toggle C off -> A, D remain visible
        calendar.toggleAccountVisibility(email: "c@gmail.com")
        XCTAssertEqual(calendar.events.map(\.title), ["Event A", "Event D"])
        
        // Toggle B back on -> A, B, D visible
        calendar.toggleAccountVisibility(email: "b@gmail.com")
        XCTAssertEqual(calendar.events.map(\.title), ["Event A", "Event B", "Event D"])
        
        // Hide all accounts -> 0 events visible
        for acct in calendar.accounts {
            calendar.setAccountVisibility(email: acct.email, isVisible: false)
        }
        XCTAssertTrue(calendar.events.isEmpty)
        
        // Turn A back on -> only Event A visible
        calendar.setAccountVisibility(email: "a@gmail.com", isVisible: true)
        XCTAssertEqual(calendar.events.map(\.title), ["Event A"])
    }
    
    func testAvailableCalendarLabelsRespectsVisibleAccountsAndAttribution() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "work@gmail.com", displayName: "Work", colorHex: "#4285f4")
        calendar.addAccount(email: "personal@gmail.com", displayName: "Personal", colorHex: "#34a853")
        
        calendar.apiBridge.availableCalendars = [
            GoogleCalendarInfo(id: "work@gmail.com", summary: "Work Primary", isPrimary: true, accessRole: "owner", colorHex: "#4285f4", accountEmail: "work@gmail.com"),
            GoogleCalendarInfo(id: "personal@gmail.com", summary: "Personal", isPrimary: true, accessRole: "owner", colorHex: "#34a853", accountEmail: "personal@gmail.com")
        ]
        
        XCTAssertEqual(calendar.availableCalendarLabels.count, 2)
        
        // Hide personal -> availableCalendarLabels filters to Work Primary
        calendar.setAccountVisibility(email: "personal@gmail.com", isVisible: false)
        XCTAssertEqual(calendar.availableCalendarLabels.count, 1)
        XCTAssertEqual(calendar.availableCalendarLabels.first?.accountEmail, "work@gmail.com")
    }
    
    func testAddQuickEventRoutesToTargetAccountCalendar() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "work@gmail.com", displayName: "Work")
        calendar.addAccount(email: "personal@gmail.com", displayName: "Personal")
        
        calendar.apiBridge.availableCalendars = [
            GoogleCalendarInfo(id: "work_cal_id", summary: "Work", isPrimary: true, accessRole: "owner", colorHex: "#4285f4", accountEmail: "work@gmail.com"),
            GoogleCalendarInfo(id: "personal_cal_id", summary: "Personal", isPrimary: true, accessRole: "owner", colorHex: "#34a853", accountEmail: "personal@gmail.com")
        ]
        
        calendar.addQuickEvent(
            title: "Dentist Appointment",
            startTime: Date().addingTimeInterval(3600),
            durationMinutes: 60,
            colorHex: "#34a853",
            targetCalendarId: "personal_cal_id",
            calendarName: "Personal"
        )
        
        let created = calendar.events.first(where: { $0.title == "Dentist Appointment" })
        XCTAssertNotNil(created)
        XCTAssertEqual(created?.accountEmail, "personal@gmail.com")
        XCTAssertEqual(created?.calendarId, "personal_cal_id")
    }
    
    func testRemoveAccountUpdatesStateAndFiltersEvents() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "one@gmail.com", displayName: "One")
        calendar.addAccount(email: "two@gmail.com", displayName: "Two")
        
        XCTAssertEqual(calendar.accounts.count, 2)
        calendar.removeAccount(email: "one@gmail.com")
        XCTAssertEqual(calendar.accounts.count, 1)
        XCTAssertEqual(calendar.accounts.first?.email, "two@gmail.com")
        XCTAssertTrue(calendar.isSignedIn)
        
        calendar.removeAccount(email: "two@gmail.com")
        XCTAssertTrue(calendar.accounts.isEmpty)
        XCTAssertFalse(calendar.isSignedIn)
    }
    
    func testDeletingSharedEventOnAccountADoesNotDeleteAccountBCopy() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "a@gmail.com", displayName: "A")
        calendar.addAccount(email: "b@gmail.com", displayName: "B")
        
        let now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date()) ?? Date()
        let evtA = CalendarEvent(
            id: "gcal_shared_sync",
            title: "Weekly Sync",
            startTime: now.addingTimeInterval(3600),
            endTime: now.addingTimeInterval(5400),
            accountEmail: "a@gmail.com"
        )
        let evtB = CalendarEvent(
            id: "gcal_shared_sync",
            title: "Weekly Sync",
            startTime: now.addingTimeInterval(3600),
            endTime: now.addingTimeInterval(5400),
            accountEmail: "b@gmail.com"
        )
        calendar.apiBridge.events = [evtA, evtB]
        calendar.mergeAllEvents()
        XCTAssertEqual(calendar.events.count, 1)
        XCTAssertEqual(calendar.events.first?.accountEmail, "a@gmail.com")
        
        // Delete Account A's copy -> Account B's copy must remain intact and surface on re-merge
        calendar.deleteEvent(evtA)
        calendar.mergeAllEvents()
        XCTAssertEqual(calendar.events.count, 1)
        XCTAssertEqual(calendar.events.first?.accountEmail, "b@gmail.com")
    }
    
    func testMultiAccountUIInstantiationWithFourAccounts() {
        let model = NotchModel()
        model.calendar.addAccount(email: "a@gmail.com", displayName: "Work")
        model.calendar.addAccount(email: "b@gmail.com", displayName: "Personal")
        model.calendar.addAccount(email: "c@gmail.com", displayName: "School")
        model.calendar.addAccount(email: "d@gmail.com", displayName: "Side")
        model.calendar.toggleAccountVisibility(email: "c@gmail.com")
        
        let legacyView = CalendarView(calendar: model.calendar)
        let islandView = MorphIslandView(model: model)
        let switcherView = CalendarAccountSwitcherView(calendar: model.calendar, onDismiss: {})
        XCTAssertNotNil(legacyView.body)
        XCTAssertNotNil(islandView.body)
        XCTAssertNotNil(switcherView.body)
    }
    
    func testSwitchingOffAccountAHidesEngineAndAPIEventsWithoutLeakingIntoAccountB() {
        let calendar = CalendarModel()
        calendar.configureUser(email: "a@gmail.com")
        calendar.addAccount(email: "b@gmail.com", displayName: "B")
        
        let now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date()) ?? Date()
        // Simulate API events for A and B, plus untagged WebView event from A
        calendar.apiBridge.events = [
            CalendarEvent(id: "gcal_a1", title: "phil 100c", startTime: now, endTime: now.addingTimeInterval(1800), accountEmail: "a@gmail.com"),
            CalendarEvent(id: "gcal_b1", title: "B Only Meeting", startTime: now.addingTimeInterval(3600), endTime: now.addingTimeInterval(5400), accountEmail: "b@gmail.com")
        ]
        calendar.engine.rawEvents = [
            CalendarEvent(id: "web_a1", title: "phil 100c", startTime: now, endTime: now.addingTimeInterval(1800), accountEmail: nil)
        ]
        calendar.mergeAllEvents()
        XCTAssertEqual(calendar.events.map(\.title), ["phil 100c", "B Only Meeting"])
        
        // Switch Account A OFF -> phil 100c must be completely hidden (both API and WebView), only B remains
        calendar.setAccountVisibility(email: "a@gmail.com", isVisible: false)
        XCTAssertEqual(calendar.events.map(\.title), ["B Only Meeting"])
        
        // Switch Account B OFF too -> nothing visible
        calendar.setAccountVisibility(email: "b@gmail.com", isVisible: false)
        XCTAssertTrue(calendar.events.isEmpty)
        
        // Switch Account A back ON -> phil 100c returns
        calendar.setAccountVisibility(email: "a@gmail.com", isVisible: true)
        XCTAssertEqual(calendar.events.map(\.title), ["phil 100c"])
    }
    
    func testCalendarInlineSignInStateAndIslandGeometryMatchesYTMusicPattern() {
        let model = NotchModel()
        model.setGlassIslandState(.calendar)
        
        XCTAssertFalse(model.calendar.isInlineSignInActive)
        XCTAssertFalse(model.calendar.isAddingAccountOAuth)
        XCTAssertEqual(model.glassIslandWidth, 460)
        XCTAssertEqual(model.glassIslandHeight, model.notchExpandedTopInset + 264)
        
        model.calendar.openInlineSignIn()
        XCTAssertFalse(model.calendar.isInlineSignInActive)
        XCTAssertTrue(model.calendar.isAddingAccountOAuth)
        XCTAssertFalse(model.calendar.isAccountSwitcherOpen)
        XCTAssertEqual(model.glassIslandWidth, 460)
        XCTAssertEqual(model.glassIslandHeight, model.notchExpandedTopInset + 264)
        
        model.calendar.cancelInlineSignIn()
        XCTAssertFalse(model.calendar.isInlineSignInActive)
        XCTAssertFalse(model.calendar.isAddingAccountOAuth)
        XCTAssertEqual(model.glassIslandWidth, 460)
        XCTAssertEqual(model.glassIslandHeight, model.notchExpandedTopInset + 264)
    }
    
    func testGoogleTasksFromMultipleAccountsUnifiedAndFilteredPerAccount() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "work@gmail.com", displayName: "Work")
        calendar.addAccount(email: "personal@gmail.com", displayName: "Personal")
        
        let today = Calendar.current.startOfDay(for: Date())
        let task1 = CalendarEvent(
            id: "gtask_work_1",
            title: "Submit Q4 deck",
            startTime: today,
            endTime: today.addingTimeInterval(3600),
            isAllDay: true,
            calendarName: "My Tasks",
            accountEmail: "work@gmail.com",
            calendarId: "tasklist_work"
        )
        let task2 = CalendarEvent(
            id: "gtask_personal_1",
            title: "Buy groceries",
            startTime: today,
            endTime: today.addingTimeInterval(3600),
            isAllDay: true,
            calendarName: "Personal Tasks",
            accountEmail: "personal@gmail.com",
            calendarId: "tasklist_personal"
        )
        
        calendar.apiBridge.events = [task1, task2]
        calendar.mergeAllEvents()
        XCTAssertEqual(calendar.events.count, 2)
        
        // Toggle Work OFF -> only Personal task remains
        calendar.setAccountVisibility(email: "work@gmail.com", isVisible: false)
        XCTAssertEqual(calendar.events.map(\.id), ["gtask_personal_1"])
        
        // Toggle Personal OFF -> both tasks hidden
        calendar.setAccountVisibility(email: "personal@gmail.com", isVisible: false)
        XCTAssertTrue(calendar.events.isEmpty)
        
        // Toggle Work back ON -> Work task returns
        calendar.setAccountVisibility(email: "work@gmail.com", isVisible: true)
        XCTAssertEqual(calendar.events.map(\.id), ["gtask_work_1"])
    }
    
    func testAvailableCalendarLabelsEmptyWhenAllAccountsOff() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "work@gmail.com", displayName: "Work")
        calendar.addAccount(email: "personal@gmail.com", displayName: "Personal")
        
        calendar.apiBridge.availableCalendars = [
            GoogleCalendarInfo(id: "work@gmail.com", summary: "Work", isPrimary: true, accessRole: "owner", colorHex: "#4285f4", accountEmail: "work@gmail.com"),
            GoogleCalendarInfo(id: "personal@gmail.com", summary: "Personal", isPrimary: true, accessRole: "owner", colorHex: "#34a853", accountEmail: "personal@gmail.com")
        ]
        XCTAssertEqual(calendar.availableCalendarLabels.count, 2)
        
        calendar.setAccountVisibility(email: "work@gmail.com", isVisible: false)
        calendar.setAccountVisibility(email: "personal@gmail.com", isVisible: false)
        XCTAssertTrue(calendar.availableCalendarLabels.isEmpty)
    }
    
    func testUntaggedExternalEventsDoNotLeakWhenAllAccountsOff() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "work@gmail.com", displayName: "Work")
        calendar.addAccount(email: "personal@gmail.com", displayName: "Personal")
        
        let now = Date()
        calendar.apiBridge.events = [
            CalendarEvent(id: "gcal_untagged", title: "Untagged API Event", startTime: now, endTime: now.addingTimeInterval(1800), accountEmail: nil),
            CalendarEvent(id: "gcal_unknown", title: "Unknown Account Event", startTime: now.addingTimeInterval(1800), endTime: now.addingTimeInterval(3600), accountEmail: "other@gmail.com"),
            CalendarEvent(id: "gcal_work", title: "Work Event", startTime: now.addingTimeInterval(3600), endTime: now.addingTimeInterval(5400), accountEmail: "work@gmail.com")
        ]
        calendar.icsEngine.events = [
            CalendarEvent(id: "ics_untagged", title: "Untagged ICS Event", startTime: now.addingTimeInterval(5400), endTime: now.addingTimeInterval(7200), accountEmail: nil)
        ]
        
        // Turn all accounts OFF
        calendar.setAccountVisibility(email: "work@gmail.com", isVisible: false)
        calendar.setAccountVisibility(email: "personal@gmail.com", isVisible: false)
        XCTAssertTrue(calendar.events.isEmpty, "Untagged and unknown-account external events must not leak when all accounts are OFF")
        
        // Purely local event should still be preserved if created locally
        calendar.events.append(CalendarEvent(id: "local_1", title: "Local Scratchpad Event", startTime: now, endTime: now.addingTimeInterval(1800), accountEmail: nil))
        calendar.mergeAllEvents()
        XCTAssertEqual(calendar.events.map(\.id), ["local_1"])
    }
    
    func testMediaControllerBrowserSignInStateAndCancel() {
        let model = NotchModel()
        model.setGlassIslandState(.music)
        
        XCTAssertFalse(model.media.isInlineSignInActive)
        XCTAssertFalse(model.media.isWaitingForBrowserSignIn)
        XCTAssertEqual(model.glassIslandWidth, 460)
        XCTAssertEqual(model.glassIslandHeight, model.notchExpandedTopInset + 340)
        
        model.media.openSignIn()
        XCTAssertFalse(model.media.isInlineSignInActive)
        XCTAssertTrue(model.media.isWaitingForBrowserSignIn)
        XCTAssertEqual(model.glassIslandWidth, 460)
        XCTAssertEqual(model.glassIslandHeight, model.notchExpandedTopInset + 340)
        
        model.media.cancelBrowserSignIn()
        XCTAssertFalse(model.media.isInlineSignInActive)
        XCTAssertFalse(model.media.isWaitingForBrowserSignIn)
    }

    func testCalendarAccountAvatarURLPersistenceAndSwitcherViewRendering() throws {
        let avatarURL = "https://lh3.googleusercontent.com/a/example-avatar=s96-c"
        let accountWithAvatar = CalendarAccount(
            email: "avatar.user@gmail.com",
            displayName: "Avatar User",
            avatarURL: "  \(avatarURL)  "
        )
        XCTAssertEqual(accountWithAvatar.avatarURL, avatarURL)

        let encoded = try JSONEncoder().encode(accountWithAvatar)
        let decoded = try JSONDecoder().decode(CalendarAccount.self, from: encoded)
        XCTAssertEqual(decoded.avatarURL, avatarURL)
        XCTAssertEqual(decoded.displayName, "Avatar User")

        // Backward-compatible decoding when avatarURL is absent from legacy JSON
        let legacyJSON = """
        {
            "id": "legacy@gmail.com",
            "email": "legacy@gmail.com",
            "displayName": "Legacy",
            "colorHex": "#4285f4",
            "isVisible": true,
            "isAuthenticated": true
        }
        """
        let legacyAccount = try JSONDecoder().decode(CalendarAccount.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacyAccount.avatarURL)
        XCTAssertEqual(legacyAccount.email, "legacy@gmail.com")

        // Verify CalendarModel.addAccount stores and updates avatarURL and renders in CalendarAccountSwitcherView
        let calendar = CalendarModel()
        let added = calendar.addAccount(
            email: "avatar.user@gmail.com",
            displayName: "Avatar User",
            avatarURL: avatarURL,
            isAuthenticated: true
        )
        XCTAssertEqual(added?.avatarURL, avatarURL)
        calendar.addAccount(email: "fallback@gmail.com", displayName: "Fallback User", avatarURL: "   ")
        XCTAssertNil(calendar.accounts.first(where: { $0.email == "fallback@gmail.com" })?.avatarURL)

        let switcherView = CalendarAccountSwitcherView(calendar: calendar, onDismiss: {})
        XCTAssertNotNil(switcherView.body)

        let hosting = NSHostingView(rootView: switcherView)
        hosting.frame = NSRect(x: 0, y: 0, width: 310, height: 320)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)
    }

    func testCrossAccountDeduplicationForSharedGoogleEventAndTaskIDs() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "work@gmail.com", displayName: "Work")
        calendar.addAccount(email: "personal@gmail.com", displayName: "Personal")

        let now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date()) ?? Date()
        let sharedEventWork = CalendarEvent(
            id: "gcal_shared_event_1",
            title: "Shared Meeting",
            startTime: now.addingTimeInterval(3600),
            endTime: now.addingTimeInterval(5400),
            calendarName: "Work",
            accountEmail: "work@gmail.com"
        )
        let sharedEventPersonal = CalendarEvent(
            id: "gcal_shared_event_1",
            title: "Shared Meeting",
            startTime: now.addingTimeInterval(3600),
            endTime: now.addingTimeInterval(5400),
            calendarName: "Personal",
            accountEmail: "personal@gmail.com"
        )
        let sharedTaskWork = CalendarEvent(
            id: "gtask_shared_task_1",
            title: "Shared Task",
            startTime: now,
            endTime: now.addingTimeInterval(1800),
            isAllDay: true,
            calendarName: "Work Tasks",
            accountEmail: "work@gmail.com"
        )
        let sharedTaskPersonal = CalendarEvent(
            id: "gtask_shared_task_1",
            title: "Shared Task",
            startTime: now,
            endTime: now.addingTimeInterval(1800),
            isAllDay: true,
            calendarName: "Personal Tasks",
            accountEmail: "personal@gmail.com"
        )

        calendar.apiBridge.events = [sharedEventWork, sharedEventPersonal, sharedTaskWork, sharedTaskPersonal]
        calendar.mergeAllEvents()

        XCTAssertEqual(calendar.events.count, 2, "Duplicate gcal_<id> and gtask_<id> across visible accounts should be deduplicated")
        XCTAssertEqual(calendar.events.filter { $0.id == "gcal_shared_event_1" }.count, 1)
        XCTAssertEqual(calendar.events.filter { $0.id == "gtask_shared_task_1" }.count, 1)

        // Hiding work@gmail.com should still surface personal@gmail.com's copy
        calendar.setAccountVisibility(email: "work@gmail.com", isVisible: false)
        XCTAssertEqual(calendar.events.count, 2)
        XCTAssertTrue(calendar.events.allSatisfy { $0.accountEmail == "personal@gmail.com" })
    }

    func testToggleTaskCompletionUpdatesEventsAndAPIBridge() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "work@gmail.com", displayName: "Work")

        let today = Calendar.current.startOfDay(for: Date())
        let task = CalendarEvent(
            id: "gtask_toggle_1",
            title: "Review PR",
            startTime: today,
            endTime: today.addingTimeInterval(1800),
            isAllDay: true,
            calendarName: "My Tasks",
            accountEmail: "work@gmail.com",
            calendarId: "tasklist_work",
            isCompleted: false
        )
        calendar.apiBridge.events = [task]
        calendar.mergeAllEvents()

        XCTAssertEqual(calendar.events.first?.isCompleted, false)
        XCTAssertEqual(calendar.apiBridge.events.first?.isCompleted, false)

        calendar.toggleTaskCompletion(task)
        XCTAssertEqual(calendar.events.first?.isCompleted, true)
        XCTAssertEqual(calendar.apiBridge.events.first?.isCompleted, true)

        if let updatedTask = calendar.events.first {
            calendar.toggleTaskCompletion(updatedTask)
        }
        XCTAssertEqual(calendar.events.first?.isCompleted, false)
        XCTAssertEqual(calendar.apiBridge.events.first?.isCompleted, false)
    }

    func testAvailableCalendarLabelsAndTaskListsFilterByAccount() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "work@gmail.com", displayName: "Work", colorHex: "#4285f4")
        calendar.addAccount(email: "personal@gmail.com", displayName: "Personal", colorHex: "#34a853")

        calendar.apiBridge.availableCalendars = [
            GoogleCalendarInfo(id: "work_primary", summary: "Work Primary", isPrimary: true, accessRole: "owner", colorHex: "#4285f4", accountEmail: "work@gmail.com"),
            GoogleCalendarInfo(id: "work_team", summary: "Team Sync", isPrimary: false, accessRole: "writer", colorHex: "#7986cb", accountEmail: "work@gmail.com"),
            GoogleCalendarInfo(id: "personal_primary", summary: "Personal", isPrimary: true, accessRole: "owner", colorHex: "#34a853", accountEmail: "personal@gmail.com")
        ]
        calendar.apiBridge.availableTaskLists = [
            GoogleTaskListInfo(id: "tl_work_1", title: "Work Tasks", accountEmail: "work@gmail.com"),
            GoogleTaskListInfo(id: "tl_personal_1", title: "Home Chores", accountEmail: "personal@gmail.com"),
            GoogleTaskListInfo(id: "tl_personal_2", title: "Groceries", accountEmail: "personal@gmail.com")
        ]

        let workLabels = calendar.availableCalendarLabels(for: "work@gmail.com")
        XCTAssertEqual(workLabels.map(\.id), ["work_primary", "work_team"])
        XCTAssertTrue(workLabels.allSatisfy { $0.accountEmail == "work@gmail.com" })

        let personalLabels = calendar.availableCalendarLabels(for: "personal@gmail.com")
        XCTAssertEqual(personalLabels.map(\.id), ["personal_primary"])

        let workLists = calendar.availableTaskLists(for: "work@gmail.com")
        XCTAssertEqual(workLists.map(\.id), ["tl_work_1"])

        let personalLists = calendar.availableTaskLists(for: "personal@gmail.com")
        XCTAssertEqual(personalLists.map(\.id), ["tl_personal_1", "tl_personal_2"])

        // nil returns all visible accounts' task lists
        XCTAssertEqual(calendar.availableTaskLists(for: nil).count, 3)
        calendar.setAccountVisibility(email: "work@gmail.com", isVisible: false)
        XCTAssertEqual(calendar.availableTaskLists(for: nil).map(\.id), ["tl_personal_1", "tl_personal_2"])
    }

    func testAddQuickEventWithAttendeesAndTargetAccountEmail() {
        let calendar = CalendarModel()
        calendar.addAccount(email: "work@gmail.com", displayName: "Work")
        calendar.addAccount(email: "personal@gmail.com", displayName: "Personal")

        calendar.apiBridge.availableCalendars = [
            GoogleCalendarInfo(id: "work_cal", summary: "Work", isPrimary: true, accessRole: "owner", colorHex: "#4285f4", accountEmail: "work@gmail.com"),
            GoogleCalendarInfo(id: "personal_cal", summary: "Personal", isPrimary: true, accessRole: "owner", colorHex: "#34a853", accountEmail: "personal@gmail.com")
        ]

        let start = Date().addingTimeInterval(3600)
        calendar.addQuickEvent(
            title: "Design Sync",
            startTime: start,
            durationMinutes: 45,
            colorHex: "#34a853",
            targetCalendarId: "personal_cal",
            calendarName: "Personal",
            attendees: ["alice@example.com", "bob@example.com"],
            isTask: false,
            targetAccountEmail: "personal@gmail.com"
        )

        let created = calendar.events.first(where: { $0.title == "Design Sync" })
        XCTAssertNotNil(created)
        XCTAssertEqual(created?.accountEmail, "personal@gmail.com")
        XCTAssertEqual(created?.calendarId, "personal_cal")
        XCTAssertEqual(created?.attendees, ["alice@example.com", "bob@example.com"])
    }
}
