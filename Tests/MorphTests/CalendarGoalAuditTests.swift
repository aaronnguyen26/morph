import XCTest
@testable import morph

@MainActor
final class CalendarGoalAuditTests: XCTestCase {

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "com.morph.tests.calendar.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    func testRecurrenceRuleMappingAndRoundTrip() {
        XCTAssertNil(CalendarRecurrenceRule.none.rrule)
        XCTAssertEqual(CalendarRecurrenceRule.daily.rrule, "RRULE:FREQ=DAILY")
        XCTAssertEqual(CalendarRecurrenceRule.weekdays.rrule, "RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR")
        XCTAssertEqual(CalendarRecurrenceRule.weekly.rrule, "RRULE:FREQ=WEEKLY")
        XCTAssertEqual(CalendarRecurrenceRule.monthly.rrule, "RRULE:FREQ=MONTHLY")
        XCTAssertEqual(CalendarRecurrenceRule.yearly.rrule, "RRULE:FREQ=YEARLY")

        for rule in CalendarRecurrenceRule.allCases {
            XCTAssertEqual(CalendarRecurrenceRule.from(recurrence: rule.recurrenceArray), rule)
        }
        XCTAssertEqual(CalendarRecurrenceRule.from(recurrence: nil), .none)
    }

    func testCalendarEventCodableSupportsRecurrenceAndReminderMinutes() throws {
        let now = Date()
        let event = CalendarEvent(
            id: "gcal_test_rec",
            title: "Weekly Sync",
            description: "Team sync",
            startTime: now,
            endTime: now.addingTimeInterval(1800),
            recurrence: CalendarRecurrenceRule.weekly.recurrenceArray,
            reminderMinutes: 15
        )
        XCTAssertTrue(event.isRecurring)
        XCTAssertFalse(event.isTaskItem)

        let data = try JSONEncoder().encode(event)
        let decoded = try JSONDecoder().decode(CalendarEvent.self, from: data)
        XCTAssertEqual(decoded.recurrence, ["RRULE:FREQ=WEEKLY"])
        XCTAssertEqual(decoded.reminderMinutes, 15)
        XCTAssertTrue(decoded.isRecurring)
    }

    func testAddAndUpdateEventWithRecurrenceAndCustomReminder() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let calendar = CalendarModel(userDefaults: defaults)
        let start = Date().addingTimeInterval(3600)

        calendar.addQuickEvent(
            title: "Standup",
            startTime: start,
            durationMinutes: 15,
            recurrence: CalendarRecurrenceRule.weekdays.recurrenceArray,
            reminderMinutes: 5
        )

        guard let created = calendar.events.first(where: { $0.title == "Standup" }) else {
            XCTFail("Expected Standup event to be created")
            return
        }
        XCTAssertEqual(created.recurrence, ["RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR"])
        XCTAssertEqual(created.reminderMinutes, 5)

        calendar.updateEvent(
            id: created.id,
            title: "Standup Updated",
            startTime: start,
            endTime: start.addingTimeInterval(1800),
            recurrence: CalendarRecurrenceRule.daily.recurrenceArray,
            reminderMinutes: 30
        )

        guard let updated = calendar.events.first(where: { $0.id == created.id }) else {
            XCTFail("Expected updated event")
            return
        }
        XCTAssertEqual(updated.title, "Standup Updated")
        XCTAssertEqual(updated.recurrence, ["RRULE:FREQ=DAILY"])
        XCTAssertEqual(updated.reminderMinutes, 30)
    }

    func testTaskCompletionPersistsAcrossRestartsAndSurvivesMerge() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let cal1 = CalendarModel(userDefaults: defaults)
        let due = Date().addingTimeInterval(7200)
        cal1.addQuickEvent(
            title: "Submit Taxes",
            startTime: due,
            isAllDay: true,
            isTask: true
        )

        guard let localTask = cal1.events.first(where: { $0.title == "Submit Taxes" }) else {
            XCTFail("Expected local task to be created")
            return
        }
        XCTAssertTrue(localTask.isTaskItem)
        XCTAssertFalse(localTask.isCompleted)

        cal1.toggleTaskCompletion(localTask)
        XCTAssertTrue(cal1.events.first(where: { $0.id == localTask.id })?.isCompleted == true)

        // Merge should preserve completion state
        cal1.mergeAllEvents()
        XCTAssertTrue(cal1.events.first(where: { $0.id == localTask.id })?.isCompleted == true)

        // Simulate app restart with same UserDefaults
        let cal2 = CalendarModel(userDefaults: defaults)
        let restored = cal2.events.first(where: { $0.id == localTask.id })
        XCTAssertNotNil(restored, "Local task must persist across restarts")
        XCTAssertTrue(restored?.isCompleted == true, "Task completion state must persist across restarts")
    }

    func testAlertsExcludeAllDayAndCompletedAndRespectPerEventReminder() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let calendar = CalendarModel(userDefaults: defaults)
        calendar.notificationLeadMinutes = 10

        let now = Date()
        // 1. All-day event starting in 5m -> must NOT trigger meeting alert
        let allDayEvent = CalendarEvent(
            id: "allday_1",
            title: "Holiday",
            startTime: now.addingTimeInterval(300),
            endTime: now.addingTimeInterval(86400),
            isAllDay: true
        )
        // 2. Completed task starting in 5m -> must NOT trigger meeting alert
        let completedTask = CalendarEvent(
            id: "gtask_done_1",
            title: "Completed Task",
            startTime: now.addingTimeInterval(300),
            endTime: now.addingTimeInterval(1800),
            isAllDay: false,
            isCompleted: true
        )
        // 3. Timed event starting in 20m with custom 30m reminder -> MUST trigger alert
        let customReminderEvent = CalendarEvent(
            id: "gcal_custom_rem",
            title: "Design Sync",
            startTime: now.addingTimeInterval(20 * 60),
            endTime: now.addingTimeInterval(50 * 60),
            isAllDay: false,
            reminderMinutes: 30
        )

        calendar.apiBridge.events = [allDayEvent, completedTask]
        calendar.mergeAllEvents()
        XCTAssertFalse(calendar.showNotchAlert, "All-day and completed items must not trigger upcoming meeting alerts")
        XCTAssertNil(calendar.activeAlertEvent)

        calendar.apiBridge.events = [allDayEvent, completedTask, customReminderEvent]
        calendar.mergeAllEvents()
        XCTAssertTrue(calendar.showNotchAlert, "Per-event 30m reminder must trigger alert 20m before start")
        XCTAssertEqual(calendar.activeAlertEvent?.id, "gcal_custom_rem")

        // Marking the event completed must dismiss the alert
        calendar.toggleTaskCompletion(customReminderEvent)
        XCTAssertFalse(calendar.showNotchAlert)
        XCTAssertNil(calendar.activeAlertEvent)
    }

    func testCleanInitialStateHasNoHardcodedPersonalEmail() {
        let calendar = CalendarModel()
        XCTAssertNil(calendar.configuredUserEmail)
        XCTAssertFalse(calendar.isSignedIn)
    }
}
