import XCTest
@testable import morph

@MainActor
final class FormEndToEndWorkflowTests: XCTestCase {
    private var tracker: ApplicationFormModel!
    private var notchModel: NotchModel!
    private var savedCopiesBackup: Data?
    private var profileAnswersBackup: Data?
    private var draftsBackup: Data?

    override func setUp() async throws {
        try await super.setUp()
        savedCopiesBackup = UserDefaults.standard.data(forKey: "com.morph.form.saved_copies")
        profileAnswersBackup = UserDefaults.standard.data(forKey: "com.morph.form.profile_answers")
        draftsBackup = UserDefaults.standard.data(forKey: ApplicationFormModel.draftsStorageKey)
        UserDefaults.standard.removeObject(forKey: "com.morph.form.saved_copies")
        UserDefaults.standard.removeObject(forKey: "com.morph.form.profile_answers")
        UserDefaults.standard.removeObject(forKey: ApplicationFormModel.draftsStorageKey)

        tracker = ApplicationFormModel(
            detector: MockApplicationFormDetector(),
            dispatcher: MockEmailDispatcher()
        )
        tracker.isFormFeatureEnabled = true
        tracker.isAutoCaptureEnabled = true
        notchModel = NotchModel(formTracker: tracker)
        notchModel.isGlassIslandEnabled = true
        notchModel.isFormContextAwareEnabled = true
    }

    override func tearDown() async throws {
        tracker.stopPolling()
        tracker.autoTracker?.stop()
        if let backup = savedCopiesBackup {
            UserDefaults.standard.set(backup, forKey: "com.morph.form.saved_copies")
        } else {
            UserDefaults.standard.removeObject(forKey: "com.morph.form.saved_copies")
        }
        if let backup = profileAnswersBackup {
            UserDefaults.standard.set(backup, forKey: "com.morph.form.profile_answers")
        } else {
            UserDefaults.standard.removeObject(forKey: "com.morph.form.profile_answers")
        }
        if let backup = draftsBackup {
            UserDefaults.standard.set(backup, forKey: ApplicationFormModel.draftsStorageKey)
        } else {
            UserDefaults.standard.removeObject(forKey: ApplicationFormModel.draftsStorageKey)
        }
        try await super.tearDown()
    }

    func testTabSwitchImmediatelyHidesSmallerMorphAndResumesOnReturn() {
        // Initially resting smaller morph
        let restingWidth = notchModel.hasPhysicalNotch ? notchModel.idleWidth : 176
        XCTAssertFalse(notchModel.isBackgroundFormActive)
        XCTAssertEqual(notchModel.compactHUDMode, .none)
        XCTAssertEqual(notchModel.glassIslandWidth, restingWidth)

        // 1. User opens a Google Form tab
        let formResult = FormDetectionResult(
            isDetected: true,
            title: "Software Engineer Application",
            appName: "Google Chrome",
            url: "https://docs.google.com/forms/d/e/1FAIpQLSeEndToEndTest/viewform",
            browserFamily: .chromium
        )
        tracker.applyDetectionResult(formResult)

        XCTAssertTrue(tracker.isFormDetected)
        XCTAssertTrue(notchModel.isBackgroundFormActive)
        XCTAssertEqual(notchModel.compactHUDMode, .formTrackerActive)
        XCTAssertEqual(tracker.detectedFormTitle, "Software Engineer Application")
        XCTAssertGreaterThan(notchModel.glassIslandWidth, 176)

        // 2. User moves to a different tab (non-form)
        notchModel.glassIslandState = .forms
        notchModel.glassFormMode = .live
        tracker.applyDetectionResult(FormDetectionResult(isDetected: false))

        XCTAssertFalse(tracker.isFormDetected)
        XCTAssertFalse(notchModel.isBackgroundFormActive)
        XCTAssertNotEqual(notchModel.compactHUDMode, .formTrackerActive)
        XCTAssertEqual(notchModel.glassIslandState, .idle)
        XCTAssertEqual(notchModel.glassIslandWidth, restingWidth)
        XCTAssertNotNil(tracker.suspendedSession, "Session should be stashed while on another tab")

        // 3. User switches back to the form tab
        tracker.applyDetectionResult(formResult)

        XCTAssertTrue(tracker.isFormDetected)
        XCTAssertTrue(notchModel.isBackgroundFormActive)
        XCTAssertEqual(notchModel.compactHUDMode, .formTrackerActive)
        XCTAssertGreaterThan(notchModel.glassIslandWidth, 176)
    }

    func testRecognizeQuestionsCaptureSynchronousTypingReviewEditSaveAndSearch() {
        // 1. Detect form (temporarily disable live AX scan during isolated unit test setup)
        tracker.isAutoCaptureEnabled = false
        let formURL = "https://docs.google.com/forms/d/e/1FAIpQLSeWorkflow99/viewform"
        tracker.applyDetectionResult(FormDetectionResult(
            isDetected: true,
            title: "Research Fellowship Form",
            appName: "Firefox",
            url: formURL,
            browserFamily: .gecko
        ))

        // 2. Recognize questions from retrieved schema
        let schema = FormSchema(
            title: "Research Fellowship Form",
            description: "Fall 2026",
            fields: [
                FormInputField(label: "Full Name", value: "", category: .personal, questionType: "shortAnswer", isRequired: true),
                FormInputField(label: "University", value: "", category: .experience, questionType: "shortAnswer", isRequired: true),
                FormInputField(label: "Research Interest", value: "", category: .question, questionType: "paragraph", isRequired: true)
            ]
        )
        tracker.applyRetrievedSchema(schema, sourceURL: formURL, isAuthoritativeHTTP: true)
        tracker.isAutoCaptureEnabled = true
        XCTAssertEqual(tracker.activeSession?.fields.count, 3)

        // 3. Synchronous typing capture into active questions
        guard let fields = tracker.activeSession?.fields, fields.count == 3 else {
            return XCTFail("Expected 3 recognized questions")
        }
        let auto = tracker.autoTracker ?? FormInputAutoTracker(model: tracker)

        auto.confirmFocus(fieldID: fields[0].id)
        for ch in "Alex Rivera" {
            auto.handleKeyStroke(keyCode: 0, flags: [], characters: String(ch))
        }
        XCTAssertEqual(tracker.activeSession?.fields[0].value, "Alex Rivera")

        auto.confirmFocus(fieldID: fields[1].id)
        for ch in "Stanford" {
            auto.handleKeyStroke(keyCode: 0, flags: [], characters: String(ch))
        }
        XCTAssertEqual(tracker.activeSession?.fields[1].value, "Stanford")

        auto.confirmFocus(fieldID: fields[2].id)
        for ch in "Distributed Systems" {
            auto.handleKeyStroke(keyCode: 0, flags: [], characters: String(ch))
        }
        XCTAssertEqual(tracker.activeSession?.fields[2].value, "Distributed Systems")

        // 4. User reviews and edits an answer before saving
        tracker.updateField(id: fields[1].id, value: "Stanford University")
        XCTAssertEqual(tracker.activeSession?.fields[1].value, "Stanford University")

        // 5. User saves the reviewed form
        let saved = tracker.saveFormSnapshot(flashLabel: true)
        XCTAssertNotNil(saved)
        XCTAssertEqual(saved?.orderedQuestions, ["Full Name", "University", "Research Interest"])
        XCTAssertEqual(saved?.orderedAnswerPairs.map(\.question), ["Full Name", "University", "Research Interest"])
        XCTAssertEqual(saved?.answers["University"], "Stanford University")

        // 6. User later searches for the saved form by title, question, or answer
        let byAnswer = tracker.searchSavedFormCopies(query: "Distributed Systems")
        XCTAssertEqual(byAnswer.count, 1)
        XCTAssertEqual(byAnswer.first?.id, saved?.id)
        XCTAssertEqual(byAnswer.first?.matchingSnippet(for: "Distributed Systems"), "Research Interest: Distributed Systems")

        let byQuestion = tracker.searchSavedFormCopies(query: "University")
        XCTAssertEqual(byQuestion.count, 1)
        XCTAssertEqual(byQuestion.first?.answers["University"], "Stanford University")

        // Also verify main Morph prompt bar finds the saved form by answer text
        notchModel.glassPromptText = "Distributed Systems"
        XCTAssertEqual(notchModel.promptPeekInfo?.matchedRecordId, saved?.id)

        notchModel.submitGlassIslandPrompt("Distributed Systems")
        XCTAssertEqual(notchModel.glassIslandState, .forms)
        XCTAssertEqual(notchModel.glassFormMode, .copies)
        XCTAssertTrue(notchModel.isFormCopyDetailOpen)
        XCTAssertEqual(notchModel.selectedFormCopyId, saved?.id)
    }

    func testGenericFormURLDetectionAndExclusion() {
        let validFormURLs = [
            "https://docs.google.com/forms/d/e/1FAIpQLSdgwfIYlraRZxt48hlWfkCSKGONQEmSiz7-I5Jdzc3LCXvDBA/viewform",
            "https://httpbin.org/forms/post",
            "https://example.org/form/onboarding",
            "https://company.com/survey/q3-2026",
            "https://clinic.org/intake",
            "https://startup.io/waitlist",
            "https://event.co/rsvp",
            "https://acme.com/contact-us",
            "https://tally.so/r/mR1234",
            "https://form.typeform.com/to/abc123",
            "https://boards.greenhouse.io/acme/jobs/12345"
        ]
        for url in validFormURLs {
            XCTAssertTrue(DefaultApplicationFormDetector.isFormURL(url), "Expected form URL to match: \(url)")
        }

        let nonFormOrBlacklistedURLs = [
            "https://www.google.com",
            "https://www.google.com/search?q=google+forms",
            "https://github.com/trending",
            "https://www.youtube.com/watch?v=123"
        ]
        for url in nonFormOrBlacklistedURLs {
            let excluded = FormExclusionRegistry.isBlacklistedURL(url)
            let matched = DefaultApplicationFormDetector.isFormURL(url)
            XCTAssertTrue(excluded || !matched, "Expected non-form URL to be excluded or unmatched: \(url)")
        }
    }

    func testAdaptiveProfileLearnsOnlyFromSavedCopiesAndBuildsGooglePrefillURL() {
        // 1. Even if un-saved Supabase receipts or history sessions exist, 0 saved copies => 0 learned copies
        SupabaseService.shared.formReceipts = [
            FormReceiptRecord(
                id: "stale-receipt-1",
                userId: "u1",
                userEmail: "test@example.com",
                formTitle: "Stale Receipt",
                sourceURL: "https://docs.google.com/forms/d/e/stale/viewform",
                sourceAppName: "Polar",
                recipientEmail: "test@example.com",
                totalQuestions: 1,
                answeredCount: 1,
                fieldsJSON: "[{\"label\":\"Full Name\",\"value\":\"Test User\",\"category\":\"Personal\",\"questionType\":\"shortAnswer\",\"isRequired\":true}]",
                formattedSummary: "Test"
            )
        ]
        tracker.savedFormCopies = []
        tracker.rebuildAdaptiveProfile()
        XCTAssertEqual(tracker.adaptiveSourceCount, 0)
        XCTAssertTrue(tracker.adaptiveProfileEntries.isEmpty)

        // 2. Saving a copy teaches Adaptive Profile (1 copy)
        let savedCopy = SavedFormCopyRecord(
            id: "user-copy-1",
            formTitle: "Debate Registration",
            savedAt: Date(),
            answers: [
                "Full Name": "Minh Nguyen",
                "Email Address": "minh@example.com"
            ],
            sourceURL: "https://docs.google.com/forms/d/e/copy1/viewform"
        )
        tracker.savedFormCopies = [savedCopy]
        XCTAssertEqual(tracker.adaptiveSourceCount, 1)
        XCTAssertFalse(tracker.adaptiveProfileEntries.isEmpty)

        // 3. Google Form prefill URL builds entry.X parameters and never uses formResponse
        let fields = [
            FormInputField(label: "Full Name", value: "", category: .personal, questionType: "shortAnswer", isRequired: true, entryKey: "entry.111"),
            FormInputField(label: "Email Address", value: "", category: .contact, questionType: "shortAnswer", isRequired: true, entryKey: "entry.222")
        ]
        let prefill = ApplicationFormModel.buildGoogleFormPrefillURL(
            baseURL: "docs.google.com/forms/d/e/1FAIpQLSdgwfIYlraRZxt48hlWfkCSKGONQEmSiz7-I5Jdzc3LCXvDBA/viewform",
            fields: fields,
            answers: ["Full Name": "Minh Nguyen", "Email Address": "minh@example.com"]
        )
        XCTAssertNotNil(prefill)
        XCTAssertEqual(prefill?.filledLabels, Set(["Full Name", "Email Address"]))
        XCTAssertTrue(prefill?.url.contains("usp=pp_url") ?? false)
        XCTAssertTrue(prefill?.url.contains("entry.111=Minh%20Nguyen") ?? false)
        XCTAssertTrue(prefill?.url.contains("entry.222=minh@example.com") ?? false)
        XCTAssertFalse(prefill?.url.contains("formResponse") ?? true)
    }
}
