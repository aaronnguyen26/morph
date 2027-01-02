import XCTest
import AppKit
import PDFKit
import SwiftUI
@testable import morph

@MainActor
final class FluidThreadTests: XCTestCase {
    func testDefaultBotsAndCustomBotCreationRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-fluid-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = MorphConversationStore(storageDirectoryURL: tempDir)
        XCTAssertEqual(store.bots.map(\.id), ["morph", "researcher", "writer", "coder"])
        XCTAssertEqual(store.activeBot.id, "morph")

        XCTAssertEqual(PlushBudStyle.allCases.count, 9)
        let created = store.createBot(
            name: "Inbox Triage",
            instructions: "Read unread emails every morning and draft short replies.",
            iconName: "envelope.badge",
            accent: .coral,
            budStyle: .peachSprout,
            tools: [.mail, .calendar],
            keepOngoingConversation: true
        )
        XCTAssertEqual(store.bots.count, 5)
        XCTAssertEqual(store.activeBot.id, created.id)
        XCTAssertEqual(created.mentionHandle, "InboxTriage")
        XCTAssertEqual(created.budStyle, .peachSprout)
        XCTAssertEqual(created.tools, [.mail, .calendar])

        let reloaded = MorphConversationStore(storageDirectoryURL: tempDir)
        XCTAssertEqual(reloaded.bots.count, 5)
        XCTAssertEqual(reloaded.bots.last?.name, "Inbox Triage")
        XCTAssertEqual(reloaded.bots.last?.budStyle, .peachSprout)
    }

    func testAtBotMentionQueryFilteringApplyingAndResolution() {
        let store = MorphConversationStore(storageDirectoryURL: nil)

        XCTAssertEqual(store.mentionQuery(in: "@"), "")
        XCTAssertEqual(store.mentionQuery(in: "@res"), "res")
        XCTAssertEqual(store.mentionQuery(in: "hello @wri"), "wri")
        XCTAssertNil(store.mentionQuery(in: "test@example.com"))
        XCTAssertNil(store.mentionQuery(in: "@Researcher compare"))

        XCTAssertEqual(store.botsMatchingMention("").count, 4)
        XCTAssertEqual(store.botsMatchingMention("res").map(\.id), ["researcher"])
        XCTAssertEqual(store.botsMatchingMention("cod").map(\.id), ["coder"])

        let researcher = store.bot(for: "researcher")
        XCTAssertEqual(store.applyingMention(researcher, to: "@res"), "@Researcher ")

        let resolved = store.resolveMentionedBotAndPrompt(from: "@Researcher Compare Q3 pricing notes")
        XCTAssertEqual(resolved.bot.id, "researcher")
        XCTAssertEqual(resolved.cleanPrompt, "Compare Q3 pricing notes")

        let custom = store.createBot(
            name: "Inbox Triage",
            instructions: "Triage unread emails.",
            tools: [.mail],
            keepOngoingConversation: true
        )
        let customResolved = store.resolveMentionedBotAndPrompt(from: "@InboxTriage Summarize urgent emails")
        XCTAssertEqual(customResolved.bot.id, custom.id)
        XCTAssertEqual(customResolved.cleanPrompt, "Summarize urgent emails")

        let fallback = store.resolveMentionedBotAndPrompt(from: "Just a normal prompt")
        XCTAssertEqual(fallback.cleanPrompt, "Just a normal prompt")
    }

    func testMultiBotTasksAndConversationIsolation() {
        let store = MorphConversationStore(storageDirectoryURL: nil)
        let researcher = store.bot(for: "researcher")
        let writer = store.bot(for: "writer")
        let coder = store.bot(for: "coder")

        let researchGoal = store.buildContextualGoal(for: "Compare Q3 pricing notes", bot: researcher)
        XCTAssertTrue(researchGoal.contains("Agent role (Researcher)"))
        store.startNewConversation(botID: researcher.id)
        store.appendUserTurn("Compare Q3 pricing notes", botID: researcher.id)
        store.appendAssistantTurn("Found 3 pricing tiers across enterprise and pro plans.", stepSummary: "Completed 2 steps · 1.2s")

        let writerGoal = store.buildContextualGoal(for: "Write a 3-bullet launch update", bot: writer)
        XCTAssertTrue(writerGoal.contains("Agent role (Writer)"))
        store.startNewConversation(botID: writer.id)
        store.appendUserTurn("Write a 3-bullet launch update", botID: writer.id)
        store.appendAssistantTurn("• Liquid Glass UI shipped\n• Multi-bot @mention live\n• Full test suite green", stepSummary: nil)

        let coderGoal = store.buildContextualGoal(for: "Add unit tests for @bot mentions", bot: coder)
        XCTAssertTrue(coderGoal.contains("Agent role (Coder)"))
        store.startNewConversation(botID: coder.id)
        store.appendUserTurn("Add unit tests for @bot mentions", botID: coder.id)
        store.appendAssistantTurn("Added FluidThreadTests covering mention parsing and multi-bot routing.", stepSummary: "Completed 1 steps · 0.6s")

        XCTAssertEqual(store.conversations.count, 3)
        let grouped = store.groupedConversations(matching: "")
        XCTAssertEqual(grouped.today.count, 3)
    }

    func testAllNinePlushBudAvatarsRenderNonEmptyBitmaps() {
        for style in PlushBudStyle.allCases {
            let hosting = NSHostingView(rootView: PlushBudAvatarView(style: style, size: 32))
            hosting.frame = NSRect(x: 0, y: 0, width: 32, height: 32)
            hosting.layoutSubtreeIfNeeded()
            let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
            XCTAssertNotNil(rep, "Expected bitmap rep for \(style.rawValue)")
            if let rep {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                let png = rep.representation(using: .png, properties: [:])
                XCTAssertNotNil(png, "Expected PNG data for \(style.rawValue)")
                XCTAssertGreaterThan(png?.count ?? 0, 100, "Expected non-empty PNG for \(style.rawValue)")
            }
        }
    }

    func testRealisticUserPromptsAndMultiTurnFollowUpsAcrossBots() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        controller.presentAgentPopup()

        // 1. User asks @Researcher a realistic research prompt
        let rInput = "@Researcher Can you research Apple Liquid Glass guidelines for me?"
        let rResolved = model.conversationStore.resolveMentionedBotAndPrompt(from: rInput)
        XCTAssertEqual(rResolved.bot.id, "researcher")
        XCTAssertEqual(rResolved.cleanPrompt, "Can you research Apple Liquid Glass guidelines for me?")
        model.conversationStore.selectBot(rResolved.bot.id)
        model.conversationStore.appendUserTurn(rResolved.cleanPrompt, botID: rResolved.bot.id)
        model.islandMode = .conversation
        XCTAssertEqual(controller.currentAgentPopupWidth, MorphController.agentPopupConversationWidth)

        model.conversationStore.appendAssistantTurn(
            "Apple Liquid Glass separates floating controls from base content using translucent materials and concentric radii.",
            stepSummary: "Completed 2 steps · 1.1s"
        )
        let rFollowUp = model.conversationStore.buildContextualGoal(
            for: "Can you summarize the top 3 takeaways?",
            bot: rResolved.bot
        )
        XCTAssertTrue(rFollowUp.contains("Agent role (Researcher)"))
        XCTAssertTrue(rFollowUp.contains("Can you research Apple Liquid Glass guidelines for me?"))
        XCTAssertTrue(rFollowUp.contains("Current request: Can you summarize the top 3 takeaways?"))

        // 2. User starts a new chat and asks @Writer to pull up notes & draft
        model.conversationStore.startNewConversation(botID: "writer")
        let wInput = "@Writer Can you pull up my Q3 notes and draft a short update?"
        let wResolved = model.conversationStore.resolveMentionedBotAndPrompt(from: wInput)
        XCTAssertEqual(wResolved.bot.id, "writer")
        XCTAssertEqual(wResolved.cleanPrompt, "Can you pull up my Q3 notes and draft a short update?")
        model.conversationStore.appendUserTurn(wResolved.cleanPrompt, botID: wResolved.bot.id)
        model.conversationStore.appendAssistantTurn("Q3 Update: Design milestones are on track.", stepSummary: nil)

        // 3. User creates a custom bot with one of the 5 new Plush Bud styles and sends a prompt
        let travelBot = model.conversationStore.createBot(
            name: "Travel Buddy",
            instructions: "Find flights and compare schedules concisely.",
            accent: .amber,
            budStyle: .sunnyShades,
            tools: [.browser],
            keepOngoingConversation: true
        )
        model.conversationStore.startNewConversation(botID: travelBot.id)
        let tInput = "@TravelBuddy Can you pull up nonstop flights to Tokyo for me?"
        let tResolved = model.conversationStore.resolveMentionedBotAndPrompt(from: tInput)
        XCTAssertEqual(tResolved.bot.id, travelBot.id)
        XCTAssertEqual(tResolved.bot.budStyle, .sunnyShades)
        XCTAssertEqual(tResolved.cleanPrompt, "Can you pull up nonstop flights to Tokyo for me?")
        model.conversationStore.appendUserTurn(tResolved.cleanPrompt, botID: travelBot.id)

        XCTAssertEqual(model.conversationStore.conversations.count, 3)
        XCTAssertEqual(model.conversationStore.groupedConversations(matching: "Tokyo").today.count, 1)
        XCTAssertEqual(model.conversationStore.groupedConversations(matching: "Liquid Glass").today.count, 1)
    }

    func testIslandModeHeightsAndEscapeUnwinding() {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        controller.presentAgentPopup()
        XCTAssertEqual(model.islandMode, .idle)
        XCTAssertEqual(controller.currentAgentPopupWidth, MorphController.agentPopupWidth)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)

        model.activeMentionQuery = ""
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupBotSwitcherHeight)

        controller.handleEscapeKey()
        XCTAssertNil(model.activeMentionQuery)
        XCTAssertEqual(model.islandMode, .idle)

        model.islandMode = .history
        XCTAssertEqual(controller.currentAgentPopupWidth, MorphController.agentPopupConversationWidth)
        XCTAssertEqual(controller.currentAgentPopupHeight, MorphController.agentPopupSheetHeight)

        controller.handleEscapeKey()
        XCTAssertEqual(model.islandMode, .idle)

        model.conversationStore.appendUserTurn("Hello Morph")
        model.islandMode = .conversation
        XCTAssertEqual(controller.currentAgentPopupWidth, MorphController.agentPopupConversationWidth)
        XCTAssertGreaterThan(controller.currentAgentPopupHeight, MorphController.agentPopupCompactHeight)

        controller.handleEscapeKey()
        XCTAssertEqual(model.islandMode, .idle)
        XCTAssertTrue(controller.isAgentPopupOpen)

        controller.handleEscapeKey()
        XCTAssertFalse(controller.isAgentPopupOpen)
    }

    func testRenderLiveSwiftUIScreenshotsWhenRequested() throws {
        guard let outputDir = ProcessInfo.processInfo.environment["MORPH_SCREENSHOT_DIR"],
              !outputDir.isEmpty else {
            return
        }

        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        func capture(model: NotchModel, width: CGFloat, height: CGFloat, filename: String) throws {
            let view = ZStack {
                Color(red: 0.06, green: 0.07, blue: 0.11)
                AgentPopupView(model: model, agentRunner: model.agentRunner)
            }
            .frame(width: width, height: height)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            hosting.appearance = NSAppearance(named: .darkAqua)
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to create bitmapImageRep for \(filename)")
                return
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(filename)")
                return
            }
            try png.write(to: dirURL.appendingPathComponent(filename))
        }

        let model = NotchModel()
        model.isCommandBarPresented = true
        model.agentRunner.backendState = .ready(
            backendName: "Muse",
            modelDisplayName: "Qwen 3",
            baseURL: "http://127.0.0.1:11434"
        )

        // 1. Idle Pill (no Morph dropdown on left)
        model.islandMode = .idle
        model.activeMentionQuery = nil
        try capture(model: model, width: 460, height: 44, filename: "test_shot_1_idle_pill.png")

        // 2. @ Mention Popover
        model.activeMentionQuery = ""
        try capture(model: model, width: 460, height: 328, filename: "test_shot_2_at_mention.png")
        model.activeMentionQuery = nil

        // 3. Create New Bot Sheet
        model.islandMode = .createBot
        try capture(model: model, width: 680, height: 456, filename: "test_shot_3_create_bot.png")

        // 4. @Researcher task
        model.conversationStore.startNewConversation(botID: "researcher")
        model.conversationStore.appendUserTurn("Compare Q3 pricing notes", botID: "researcher")
        model.conversationStore.appendAssistantTurn(
            "Q3 Pricing Summary:\n• Starter: $12/mo per seat\n• Pro: $29/mo with unlimited bots\n• Enterprise: Custom SLA & SSO",
            stepSummary: "Completed 2 steps · 1.2s"
        )
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_4_researcher.png")

        // 5. @Writer task
        model.conversationStore.startNewConversation(botID: "writer")
        model.conversationStore.appendUserTurn("Draft a 3-bullet launch update", botID: "writer")
        model.conversationStore.appendAssistantTurn(
            "Launch Update:\n• Shipped Liquid Glass Dynamic Island with @bot mentions\n• Added custom agent creation right from the pill\n• All 60+ UI and state tests passing",
            stepSummary: nil
        )
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_5_writer.png")

        // 6. @Coder task
        model.conversationStore.startNewConversation(botID: "coder")
        model.conversationStore.appendUserTurn("Explain how @bot highlighting works", botID: "coder")
        model.conversationStore.appendAssistantTurn(
            "HighlightedMentionField wraps NSTextField and applies semibold weight + bot accent color to @BotName tokens inline, keeping zero extra chip padding.",
            stepSummary: "Completed 1 steps · 0.6s"
        )
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_6_coder.png")

        // 7. Custom @InboxTriage with .peachSprout Plush Bud
        let customBot = model.conversationStore.createBot(
            name: "Inbox Triage",
            instructions: "Group unread emails by urgency.",
            accent: .coral,
            budStyle: .peachSprout,
            tools: [.mail, .calendar],
            keepOngoingConversation: true
        )
        model.conversationStore.startNewConversation(botID: customBot.id)
        model.conversationStore.appendUserTurn("Triage my morning inbox", botID: customBot.id)
        model.conversationStore.appendAssistantTurn(
            "3 urgent emails flagged:\n• Design review moved to 2pm\n• Launch checklist sign-off needed\n• TestFlight build ready",
            stepSummary: "Completed 2 steps · 0.9s"
        )
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_8_custom_sprout.png")

        // 7b. Bottom-right BotSwitcherPopover open from composer (Bots on top, Effort slider below)
        model.conversationStore.setEffortLevel(.high)
        model.isBotSwitcherPresented = true
        try capture(model: model, width: 680, height: 456, filename: "test_shot_9_composer_switcher.png")
        model.isBotSwitcherPresented = false
        model.conversationStore.setEffortLevel(.medium)

        // 8. Conversations History across all bots
        model.islandMode = .history
        try capture(model: model, width: 680, height: 456, filename: "test_shot_7_history.png")

        // 8b. Hub Schedules tab (Concept 5A daily buckets + Concept 4A bottom input)
        let testScheduleStore = MorphScheduleStore.shared
        let s1 = testScheduleStore.scheduleFromNaturalLanguage("At 8:00 a.m., give me a morning brief")!
        let s2 = testScheduleStore.scheduleFromNaturalLanguage("At 2:00 p.m., run repo healthcheck")!
        let s3 = testScheduleStore.scheduleFromNaturalLanguage("At 5:00 p.m., I want you to pull up my calendar and summarize what I have done for today")!
        let schedulesHub = ZStack {
            Color(red: 0.06, green: 0.07, blue: 0.11)
            FluidHistoryView(
                model: model,
                onBack: {},
                onNewChat: {},
                onSelectConversation: { _ in },
                initialTab: .schedules
            )
            .frame(width: 680, height: 456)
            .background(Color(red: 0.078, green: 0.078, blue: 0.090))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        let hubHosting = NSHostingView(rootView: schedulesHub)
        hubHosting.frame = NSRect(x: 0, y: 0, width: 680, height: 456)
        hubHosting.appearance = NSAppearance(named: .darkAqua)
        hubHosting.layoutSubtreeIfNeeded()
        if let rep = hubHosting.bitmapImageRepForCachingDisplay(in: hubHosting.bounds) {
            hubHosting.cacheDisplay(in: hubHosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: dirURL.appendingPathComponent("test_shot_16_hub_schedules.png"))
            }
        }
        _ = testScheduleStore.cancel(id: s1.id)
        _ = testScheduleStore.cancel(id: s2.id)
        _ = testScheduleStore.cancel(id: s3.id)

        // 8c. Hub Bots tab
        let botsHub = ZStack {
            Color(red: 0.06, green: 0.07, blue: 0.11)
            FluidHistoryView(
                model: model,
                onBack: {},
                onNewChat: {},
                onSelectConversation: { _ in },
                onCreateBot: {},
                initialTab: .bots
            )
            .frame(width: 680, height: 456)
            .background(Color(red: 0.078, green: 0.078, blue: 0.090))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        let botsHosting = NSHostingView(rootView: botsHub)
        botsHosting.frame = NSRect(x: 0, y: 0, width: 680, height: 456)
        botsHosting.appearance = NSAppearance(named: .darkAqua)
        botsHosting.layoutSubtreeIfNeeded()
        if let rep = botsHosting.bitmapImageRepForCachingDisplay(in: botsHosting.bounds) {
            botsHosting.cacheDisplay(in: botsHosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: dirURL.appendingPathComponent("test_shot_17_hub_bots.png"))
            }
        }

        // 10. Parallel Sub-Agents Vertical Timeline (Option 1)
        model.conversationStore.startNewConversation()
        model.conversationStore.appendUserTurn("Compare NVDA vs AMD Q1–Q4 and plot a chart")
        model.agentRunner.setActiveWorkersForTesting([
            SubAgentProgress(
                id: "w1",
                role: "Web Researcher",
                goal: "Fetch NVDA & AMD earnings",
                status: .completed,
                attempt: 1,
                stepCount: 3,
                lastStepSummary: "web_search · 4 sources",
                waveIndex: 0
            ),
            SubAgentProgress(
                id: "w2",
                role: "Python Analyst",
                goal: "Plot comparison chart",
                status: .running,
                attempt: 1,
                stepCount: 2,
                lastStepSummary: "run_python · plotting chart",
                waveIndex: 0
            ),
            SubAgentProgress(
                id: "w3",
                role: "Fact Verifier",
                goal: "Verify figures",
                status: .queued,
                attempt: 0,
                stepCount: 0,
                lastStepSummary: "",
                waveIndex: 0
            )
        ])
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_17_subagent_timeline.png")
        model.agentRunner.setActiveWorkersForTesting([])

        // 9. Rich Markdown Weather Response in Conversation Thread
        model.conversationStore.startNewConversation()
        model.conversationStore.appendUserTurn("What is the weather in Los Angeles right now?")
        model.conversationStore.appendAssistantTurn(
            """
            ## Los Angeles — Right Now

            **Current conditions** (observed 5:30 PM):

            - **🌧️ Light rain shower** — 100% cloud cover
            - **Temperature:** 61°F (16°C) — feels like **57°F**
            - **Humidity:** 89%
            - **Wind:** South at **11 mph**
            - **Visibility:** 6 miles
            - **Precipitation so far:** 0.1 inches
            - **Pressure:** 1003 hPa

            **Tonight's outlook:** More rain is expected overnight — moderate/heavy showers around midnight with an ~88% chance of rain and temperatures dropping to the upper 50s°F.

            Source: wttr.in / World Weather Online
            """
        )
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_9_weather_markdown.png")

        model.conversationStore.startNewConversation()
        model.conversationStore.appendUserTurn("Compare Q1–Q4 revenue")
        model.conversationStore.appendAssistantTurn(
            """
            ```chart
            {
              "type": "bar",
              "title": "Quarterly Revenue",
              "xLabel": "Quarter",
              "yLabel": "USD (M)",
              "unit": "$M",
              "data": [
                {"label": "Q1", "value": 4.2},
                {"label": "Q2", "value": 5.8},
                {"label": "Q3", "value": 7.1},
                {"label": "Q4", "value": 9.4}
              ]
            }
            ```

            Revenue grew **124%** from Q1 ($4.2M) to Q4 ($9.4M), with the sharpest acceleration in Q4.
            """
        )
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_10_chart_bar.png")

        model.conversationStore.startNewConversation()
        model.conversationStore.appendUserTurn("Plot LA 7-day high vs low temperatures")
        model.conversationStore.appendAssistantTurn(
            """
            ```chart
            {
              "type": "line",
              "title": "Los Angeles 7-Day Forecast",
              "xLabel": "Day",
              "yLabel": "Temp (°F)",
              "unit": "°F",
              "series": [
                {
                  "name": "High",
                  "points": [
                    {"label": "Mon", "value": 72},
                    {"label": "Tue", "value": 75},
                    {"label": "Wed", "value": 74},
                    {"label": "Thu", "value": 78},
                    {"label": "Fri", "value": 80},
                    {"label": "Sat", "value": 77},
                    {"label": "Sun", "value": 73}
                  ]
                },
                {
                  "name": "Low",
                  "points": [
                    {"label": "Mon", "value": 56},
                    {"label": "Tue", "value": 58},
                    {"label": "Wed", "value": 57},
                    {"label": "Thu", "value": 60},
                    {"label": "Fri", "value": 61},
                    {"label": "Sat", "value": 59},
                    {"label": "Sun", "value": 55}
                  ]
                }
              ]
            }
            ```

            Warmest day is **Friday (80°F / 61°F)** with mild coastal nights throughout the week.
            """
        )
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_11_chart_line_multiseries.png")

        model.conversationStore.startNewConversation()
        model.conversationStore.appendUserTurn("Show weekly active users trend")
        model.conversationStore.appendAssistantTurn(
            """
            ```chart
            {
              "type": "area",
              "title": "Weekly Active Users",
              "xLabel": "Week",
              "yLabel": "Users (k)",
              "unit": "k",
              "data": [
                {"label": "W1", "value": 18.4},
                {"label": "W2", "value": 21.0},
                {"label": "W3", "value": 24.6},
                {"label": "W4", "value": 29.2},
                {"label": "W5", "value": 34.8},
                {"label": "W6", "value": 41.5}
              ]
            }
            ```

            Active users climbed **+125%** over six weeks.
            """
        )
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_12_chart_area.png")

        model.conversationStore.startNewConversation()
        model.conversationStore.appendUserTurn("Break down my monthly expenses by category")
        model.conversationStore.appendAssistantTurn(
            """
            ```chart
            {
              "type": "donut",
              "title": "Monthly Expenses",
              "unit": "$",
              "data": [
                {"label": "Housing", "value": 2100},
                {"label": "Food", "value": 680},
                {"label": "Transport", "value": 340},
                {"label": "Utilities", "value": 220},
                {"label": "Other", "value": 410}
              ]
            }
            ```

            Housing accounts for **56%** of your $3,750 monthly total.
            """
        )
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_13_chart_donut.png")

        let radarURL = dirURL.appendingPathComponent("test_inline_weather_radar.png")
        let radarWidth = 520
        let radarHeight = 220
        if let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: radarWidth,
            pixelsHigh: radarHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphicsContext
            let bounds = NSRect(x: 0, y: 0, width: radarWidth, height: radarHeight)
            let gradient = NSGradient(
                starting: NSColor(calibratedRed: 0.08, green: 0.16, blue: 0.30, alpha: 1.0),
                ending: NSColor(calibratedRed: 0.12, green: 0.38, blue: 0.56, alpha: 1.0)
            )
            gradient?.draw(in: bounds, angle: 35)

            NSColor(calibratedRed: 0.25, green: 0.85, blue: 0.65, alpha: 0.45).setFill()
            NSBezierPath(ovalIn: NSRect(x: 150, y: 40, width: 140, height: 140)).fill()
            NSColor(calibratedRed: 0.95, green: 0.72, blue: 0.25, alpha: 0.55).setFill()
            NSBezierPath(ovalIn: NSRect(x: 240, y: 65, width: 95, height: 95)).fill()

            let cardRect = NSRect(x: 20, y: 20, width: 210, height: 54)
            NSColor(calibratedWhite: 0.06, alpha: 0.68).setFill()
            NSBezierPath(roundedRect: cardRect, xRadius: 10, yRadius: 10).fill()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            NSString(string: "LAX Radar · Light Rain").draw(at: NSPoint(x: 34, y: 38), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

            if let pngData = bitmap.representation(using: .png, properties: [:]) {
                try pngData.write(to: radarURL)
            }
        }

        model.conversationStore.startNewConversation()
        model.conversationStore.appendUserTurn("Show me the local weather radar")
        model.conversationStore.appendAssistantTurn(
            """
            Here is the current regional radar snapshot:

            ![Generated weather radar](\(radarURL.absoluteString))
            """
        )
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_14_inline_image.png")

        model.conversationStore.startNewConversation()
        let pdfAttachment = MorphChatAttachment(
            fileName: "summary_report.pdf",
            filePath: "/tmp/summary_report.pdf",
            fileSizeBytes: 148_480,
            kind: .pdf
        )
        let csvAttachment = MorphChatAttachment(
            fileName: "q1_metrics.csv",
            filePath: "/tmp/q1_metrics.csv",
            fileSizeBytes: 18_432,
            kind: .text
        )
        model.conversationStore.appendUserTurn(
            "Summarize key Q1 takeaways from these two files",
            attachments: [pdfAttachment, csvAttachment]
        )
        model.conversationStore.appendAssistantTurn(
            """
            **Q1 Summary**

            - **Revenue:** Up **24%** YoY in `summary_report.pdf`
            - **Top Driver:** Enterprise seat expansion (+31% QoQ) in `q1_metrics.csv`
            - **Net Retention:** 118% across all cohorts
            """,
            stepSummary: "Read 2 attachments · 0.9s"
        )
        model.islandMode = .conversation
        try capture(model: model, width: 680, height: 456, filename: "test_shot_15_attachments_conversation.png")
    }

    func testMarkdownFormattingParsesAllBlockTypesAndStripsPlainTextCleanly() throws {
        let sample = """
        ## Los Angeles — Right Now

        **Current conditions** (observed 5:30 PM):

        - **🌧️ Light rain shower** — 100% cloud cover
          - Sub-detail with *emphasis*
        1. First step
        2) Second step

        > Advisory: Bring an umbrella.

        ---

        | Metric | Value |
        | --- | --- |
        | Temp | **61°F** |

        ```
        curl wttr.in/LAX
        ```

        [Weather](https://wttr.in)
        """

        let blocks = MarkdownFormatting.parseBlocks(sample)
        XCTAssertEqual(blocks, [
            .heading(level: 2, text: "Los Angeles — Right Now"),
            .paragraph("**Current conditions** (observed 5:30 PM):"),
            .bullet(indent: 0, text: "**🌧️ Light rain shower** — 100% cloud cover"),
            .bullet(indent: 1, text: "Sub-detail with *emphasis*"),
            .numbered(indent: 0, prefix: "1.", text: "First step"),
            .numbered(indent: 0, prefix: "2)", text: "Second step"),
            .blockquote("Advisory: Bring an umbrella."),
            .divider,
            .table(headers: ["Metric", "Value"], rows: [["Temp", "**61°F**"]]),
            .code("curl wttr.in/LAX"),
            .paragraph("[Weather](https://wttr.in)")
        ])

        let plain = MarkdownFormatting.plainText(from: sample)
        XCTAssertFalse(plain.contains("**"))
        XCTAssertFalse(plain.contains("##"))
        XCTAssertFalse(plain.contains("---"))
        XCTAssertFalse(plain.contains("https://wttr.in"))
        XCTAssertTrue(plain.contains("Los Angeles — Right Now"))
        XCTAssertTrue(plain.contains("Current conditions (observed 5:30 PM):"))
        XCTAssertTrue(plain.contains("Weather"))
    }

    func testChartAndImageMarkdownParsingAndPlainTextStripping() throws {
        let markdown = """
        ```chart
        {
          "type": "bar",
          "title": "Revenue",
          "data": [{"label": "Q1", "value": 10}, {"label": "Q2", "value": 15}]
        }
        ```

        ```chart
        {
          "type": "line",
          "title": "Temps",
          "series": [
            {"name": "High", "points": [{"label": "Mon", "value": 72}]},
            {"name": "Low", "points": [{"label": "Mon", "value": 56}]}
          ]
        }
        ```

        ```chart
        {
          "type": "area",
          "title": "Active Users",
          "data": [{"label": "W1", "value": 100}]
        }
        ```

        ```chart
        {
          "type": "pie",
          "title": "Market Share",
          "data": [{"label": "A", "value": 60}, {"label": "B", "value": 40}]
        }
        ```

        ```chart
        {
          "type": "donut",
          "title": "Expenses",
          "data": [{"label": "Rent", "value": 2000}]
        }
        ```

        ```chart
        {not valid json
        ```

        ![Sample chart](file:///tmp/sample.png)
        """

        let blocks = MarkdownFormatting.parseBlocks(markdown)
        XCTAssertEqual(blocks, [
            .chart(MarkdownFormatting.ChartSpec(
                type: .bar,
                title: "Revenue",
                data: [
                    MarkdownFormatting.ChartPoint(label: "Q1", value: 10),
                    MarkdownFormatting.ChartPoint(label: "Q2", value: 15)
                ]
            )),
            .chart(MarkdownFormatting.ChartSpec(
                type: .line,
                title: "Temps",
                series: [
                    MarkdownFormatting.ChartSeries(name: "High", points: [MarkdownFormatting.ChartPoint(label: "Mon", value: 72)]),
                    MarkdownFormatting.ChartSeries(name: "Low", points: [MarkdownFormatting.ChartPoint(label: "Mon", value: 56)])
                ]
            )),
            .chart(MarkdownFormatting.ChartSpec(
                type: .area,
                title: "Active Users",
                data: [MarkdownFormatting.ChartPoint(label: "W1", value: 100)]
            )),
            .chart(MarkdownFormatting.ChartSpec(
                type: .pie,
                title: "Market Share",
                data: [
                    MarkdownFormatting.ChartPoint(label: "A", value: 60),
                    MarkdownFormatting.ChartPoint(label: "B", value: 40)
                ]
            )),
            .chart(MarkdownFormatting.ChartSpec(
                type: .donut,
                title: "Expenses",
                data: [MarkdownFormatting.ChartPoint(label: "Rent", value: 2000)]
            )),
            .code("{not valid json"),
            .image(alt: "Sample chart", source: "file:///tmp/sample.png")
        ])

        let chartAndImage = """
        ```chart
        {
          "type": "line",
          "title": "LA 7-Day Temps",
          "series": [
            {"name": "High", "points": [{"label": "Mon", "value": 72}]}
          ]
        }
        ```

        ![Weather map](https://example.com/map.png)
        """
        let plain = MarkdownFormatting.plainText(from: chartAndImage)
        XCTAssertFalse(plain.contains("\"type\""))
        XCTAssertFalse(plain.contains("\"points\""))
        XCTAssertFalse(plain.contains("{"))
        XCTAssertFalse(plain.contains("!"))
        XCTAssertTrue(plain.contains("LA 7-Day Temps"))
        XCTAssertTrue(plain.contains("Weather map"))
    }

    func testConversationLastSnippetAndNotificationStripMarkdown() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-snippet-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = MorphConversationStore(storageDirectoryURL: tempDir)
        store.appendUserTurn("Weather in LA")
        store.appendAssistantTurn("## Los Angeles — Right Now\n\n- **Temperature:** 61°F")

        let snippet = store.activeConversation?.lastSnippet ?? ""
        XCTAssertFalse(snippet.contains("##"))
        XCTAssertFalse(snippet.contains("**"))
        XCTAssertTrue(snippet.contains("Los Angeles — Right Now"))
        XCTAssertTrue(snippet.contains("Temperature: 61°F"))

        let notifBody = MorphNotificationManager.formattedBody("## Los Angeles\n- **Temp:** 61°F", fallback: "Fallback")
        XCTAssertFalse(notifBody.contains("##"))
        XCTAssertFalse(notifBody.contains("**"))
        XCTAssertTrue(notifBody.contains("Los Angeles"))
        XCTAssertTrue(notifBody.contains("Temp: 61°F"))
    }

    func testAutoEmbedsGeneratedAndReferencedImagesInConversationAnswer() throws {
        let tempNode = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-node-embed-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempNode, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempNode) }

        let oldSnapshot = tempNode.appendingPathComponent("browser_snapshot.png")
        try Data("old".utf8).write(to: oldSnapshot)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-3600)],
            ofItemAtPath: oldSnapshot.path
        )

        let runStart = Date()
        let q1 = tempNode.appendingPathComponent("nvda_q1_2026.png")
        let q2 = tempNode.appendingPathComponent("nvda_q2_2026.png")
        let q3 = tempNode.appendingPathComponent("nvda_q3_2026.png")
        for url in [q1, q2, q3] {
            try Data("png".utf8).write(to: url)
        }

        let rawAnswer = """
        Verified: all three charts exist in ~/.morph/node/:
        - nvda_q1_2026.png (100,760 bytes)
        - nvda_q2_2026.png (90,499 bytes)
        - nvda_q3_2026.png (103,552 bytes)
        """

        let enriched = AgentRunner.ensuringEmbeddedImages(
            in: rawAnswer,
            runStartTime: runStart,
            nodeDirectory: tempNode
        )
        XCTAssertTrue(enriched.contains("![nvda_q1_2026.png](\(q1.absoluteString))"))
        XCTAssertTrue(enriched.contains("![nvda_q2_2026.png](\(q2.absoluteString))"))
        XCTAssertTrue(enriched.contains("![nvda_q3_2026.png](\(q3.absoluteString))"))
        XCTAssertFalse(enriched.contains("browser_snapshot.png"))

        // Idempotent when called again
        let secondPass = AgentRunner.ensuringEmbeddedImages(
            in: enriched,
            runStartTime: runStart,
            nodeDirectory: tempNode
        )
        XCTAssertEqual(secondPass, enriched)

        // Also embeds newly created PNGs even when model omits filenames
        let silentAnswer = "Generated your chart."
        let silentEnriched = AgentRunner.ensuringEmbeddedImages(
            in: silentAnswer,
            runStartTime: runStart,
            nodeDirectory: tempNode
        )
        XCTAssertTrue(silentEnriched.contains("![nvda_q1_2026.png](file://"))
        XCTAssertTrue(silentEnriched.contains("nvda_q1_2026.png)"))

        // Bullet-wrapped image markdown parses directly as .image
        let bulletImageBlocks = MarkdownFormatting.parseBlocks("- ![NVDA Q1](nvda_q1_2026.png)")
        XCTAssertEqual(bulletImageBlocks, [.image(alt: "NVDA Q1", source: "nvda_q1_2026.png")])
    }

    func testDocumentAndImageAttachmentPipelineAndPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-attachments-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let csvURL = tempDir.appendingPathComponent("q1_metrics.csv")
        let csvContent = """
        quarter,revenue_m,growth_pct
        Q1,42.5,24
        Q2,48.1,26
        """
        try csvContent.write(to: csvURL, atomically: true, encoding: .utf8)

        let loadedCSV = MorphAttachmentProcessor.loadAttachment(from: csvURL)
        XCTAssertEqual(loadedCSV.kind, .text)
        XCTAssertEqual(loadedCSV.fileName, "q1_metrics.csv")
        XCTAssertTrue(loadedCSV.extractedText?.contains("Q1,42.5,24") == true)

        let pdfURL = tempDir.appendingPathComponent("summary_report.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let cgContext = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            XCTFail("Failed to create PDF CGContext")
            return
        }
        cgContext.beginPDFPage(nil)
        let nsGraphicsContext = NSGraphicsContext(cgContext: cgContext, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsGraphicsContext
        let pdfText = NSAttributedString(
            string: "Quarterly summary: Revenue up 24%.",
            attributes: [.font: NSFont.systemFont(ofSize: 16)]
        )
        pdfText.draw(at: NSPoint(x: 72, y: 700))
        NSGraphicsContext.restoreGraphicsState()
        cgContext.endPDFPage()
        cgContext.closePDF()
        try (pdfData as Data).write(to: pdfURL)

        let loadedPDF = MorphAttachmentProcessor.loadAttachment(from: pdfURL)
        XCTAssertEqual(loadedPDF.kind, .pdf)
        XCTAssertEqual(loadedPDF.fileName, "summary_report.pdf")
        XCTAssertTrue(loadedPDF.extractedText?.contains("Quarterly summary") == true)

        let pngURL = tempDir.appendingPathComponent("chart.png")
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 32,
            pixelsHigh: 32,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let pngContext = NSGraphicsContext(bitmapImageRep: bitmap) else {
            XCTFail("Failed to create PNG bitmap")
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = pngContext
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 32, height: 32).fill()
        NSGraphicsContext.restoreGraphicsState()
        guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG")
            return
        }
        try pngData.write(to: pngURL)

        let loadedImage = MorphAttachmentProcessor.loadAttachment(from: pngURL)
        defer {
            if loadedImage.url != pngURL {
                try? FileManager.default.removeItem(at: loadedImage.url)
            }
        }
        XCTAssertEqual(loadedImage.kind, .image)
        XCTAssertEqual(loadedImage.fileName, "chart.png")

        let promptContext = MorphAttachmentProcessor.formatAttachmentsPromptContext([loadedCSV, loadedPDF, loadedImage])
        XCTAssertTrue(promptContext.contains("[Attached File: q1_metrics.csv"))
        XCTAssertTrue(promptContext.contains("Q1,42.5,24"))
        XCTAssertTrue(promptContext.contains("[Attached File: summary_report.pdf"))
        XCTAssertTrue(promptContext.contains("Quarterly summary"))
        XCTAssertTrue(promptContext.contains("[Attached Image: chart.png"))
        XCTAssertTrue(promptContext.contains("file://"))

        let storeDir = tempDir.appendingPathComponent("store", isDirectory: true)
        let store = MorphConversationStore(storageDirectoryURL: storeDir)
        let chatAttachments = [loadedCSV.chatAttachment, loadedPDF.chatAttachment, loadedImage.chatAttachment]
        store.appendUserTurn("Summarize these", attachments: chatAttachments)

        let reloaded = MorphConversationStore(storageDirectoryURL: storeDir)
        let reloadedTurn = reloaded.conversations.first?.turns.first
        XCTAssertEqual(reloadedTurn?.text, "Summarize these")
        XCTAssertEqual(reloadedTurn?.attachments.count, 3)
        XCTAssertEqual(reloadedTurn?.attachments.map(\.fileName), ["q1_metrics.csv", "summary_report.pdf", "chart.png"])
        XCTAssertEqual(reloadedTurn?.attachments.map(\.kind), [.text, .pdf, .image])

        let legacyTurnJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "role": "user",
          "text": "Legacy turn without attachments key",
          "timestamp": 0
        }
        """
        let decodedLegacyTurn = try JSONDecoder().decode(MorphChatTurn.self, from: Data(legacyTurnJSON.utf8))
        XCTAssertEqual(decodedLegacyTurn.text, "Legacy turn without attachments key")
        XCTAssertEqual(decodedLegacyTurn.attachments, [])
    }

    func testVoiceInputControllerTranscriptMergingAndSafeStop() {
        XCTAssertEqual(
            MorphVoiceInputController.mergedTranscript(prefix: "", spoken: "check the weather"),
            "check the weather"
        )
        XCTAssertEqual(
            MorphVoiceInputController.mergedTranscript(prefix: "Hey Morph", spoken: "plot NVDA Q1"),
            "Hey Morph plot NVDA Q1"
        )
        XCTAssertEqual(
            MorphVoiceInputController.mergedTranscript(prefix: "Hey Morph ", spoken: "   "),
            "Hey Morph"
        )

        let controller = MorphVoiceInputController()
        XCTAssertFalse(controller.isRecording)
        XCTAssertFalse(controller.authorizationDenied)
        XCTAssertNil(controller.statusError)

        controller.stopRecording()
        controller.stopRecording()
        XCTAssertFalse(controller.isRecording)
        XCTAssertFalse(controller.authorizationDenied)
        XCTAssertNil(controller.statusError)
    }

    func testVisualPreviewWindowOpensLargerChartAndImageAndClosesCleanly() throws {
        let controller = MorphVisualPreviewController.shared
        let spec = MarkdownFormatting.ChartSpec(
            type: .bar,
            title: "NVDA Quarterly Revenue",
            xLabel: "Quarter",
            yLabel: "USD (B)",
            unit: "$B",
            data: [
                .init(label: "Q1", value: 26.0),
                .init(label: "Q2", value: 30.0)
            ],
            series: nil
        )
        controller.showChart(spec)
        XCTAssertNotNil(controller.window)
        XCTAssertTrue(controller.window?.isVisible ?? false)
        XCTAssertGreaterThanOrEqual(controller.window?.frame.width ?? 0, 780)
        XCTAssertGreaterThanOrEqual(controller.window?.frame.height ?? 0, 520)

        controller.showImage(alt: "NVDA Q1 Chart", source: "nvda_q1_2026.png")
        XCTAssertTrue(controller.window?.isVisible ?? false)

        controller.close()
        XCTAssertFalse(controller.window?.isVisible ?? true)
    }

    func testConversationTitleDerivationMigrationAndDeletion() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-conv-rework-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        XCTAssertEqual(
            MorphConversationStore.deriveTitle(from: "@morph compare NVDA and Google"),
            "Compare NVDA and Google"
        )
        XCTAssertEqual(MorphConversationStore.deriveTitle(from: "@morph"), "New Chat")

        let store = MorphConversationStore(storageDirectoryURL: tempDir)
        let first = store.appendUserTurn("@morph")
        XCTAssertEqual(first.title, "New Chat")
        store.appendAssistantTurn("## Los Angeles — Right Now\nLight rain shower")
        XCTAssertEqual(store.conversations.first?.title, "Los Angeles — Right Now…")

        store.startNewConversation()
        let second = store.appendUserTurn("how should i approach AI internships in 2027")
        XCTAssertEqual(second.title, "How should i approach AI…")

        store.deleteConversation(first.id)
        XCTAssertEqual(store.conversations.count, 1)
        XCTAssertEqual(store.activeConversationID, second.id)

        let reloaded = MorphConversationStore(storageDirectoryURL: tempDir)
        XCTAssertEqual(reloaded.conversations.count, 1)
        XCTAssertEqual(reloaded.conversations.first?.id, second.id)

        reloaded.clearAllConversations()
        XCTAssertTrue(reloaded.conversations.isEmpty)
        XCTAssertNil(reloaded.activeConversationID)

        let reloadedEmpty = MorphConversationStore(storageDirectoryURL: tempDir)
        XCTAssertTrue(reloadedEmpty.conversations.isEmpty)
    }

    func testEffortLevelPropertiesPersistenceAndBounds() throws {
        XCTAssertEqual(MorphEffortLevel.from(stepIndex: -5), .low)
        XCTAssertEqual(MorphEffortLevel.from(stepIndex: 0), .low)
        XCTAssertEqual(MorphEffortLevel.from(stepIndex: 1), .medium)
        XCTAssertEqual(MorphEffortLevel.from(stepIndex: 2), .high)
        XCTAssertEqual(MorphEffortLevel.from(stepIndex: 3), .max)
        XCTAssertEqual(MorphEffortLevel.from(stepIndex: 99), .max)

        XCTAssertFalse(MorphEffortLevel.low.enablesThinking)
        XCTAssertFalse(MorphEffortLevel.medium.enablesThinking)
        XCTAssertTrue(MorphEffortLevel.high.enablesThinking)
        XCTAssertTrue(MorphEffortLevel.max.enablesThinking)

        XCTAssertEqual(MorphEffortLevel.low.recommendedMaxSteps, 6)
        XCTAssertEqual(MorphEffortLevel.medium.recommendedMaxSteps, 12)
        XCTAssertEqual(MorphEffortLevel.high.recommendedMaxSteps, 20)
        XCTAssertEqual(MorphEffortLevel.max.recommendedMaxSteps, 32)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-effort-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = MorphConversationStore(storageDirectoryURL: tempDir)
        let original = store.effortLevel
        defer { store.setEffortLevel(original) }

        store.setEffortLevel(.high)
        XCTAssertEqual(store.effortLevel, .high)

        let reloaded = MorphConversationStore(storageDirectoryURL: tempDir)
        XCTAssertEqual(reloaded.effortLevel, .high)
    }

    func testScheduleStoreHelpersToggleAndRelativeLabels() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-sched-ui-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store = MorphScheduleStore(storageURL: tempURL)
        XCTAssertFalse(store.hasActiveSchedules)

        let item = store.schedule(
            title: "Daily Brief",
            kind: .task,
            goalOrMessage: "Summarize weather",
            delaySeconds: 1800,
            intervalSeconds: 86400
        )
        XCTAssertTrue(store.hasActiveSchedules)

        store.setEnabled(false, id: item.id)
        XCTAssertFalse(store.hasActiveSchedules)

        store.setEnabled(true, id: item.id)
        XCTAssertTrue(store.hasActiveSchedules)

        let now = Date()
        XCTAssertEqual(MorphScheduleStore.relativeNextRunLabel(for: now.addingTimeInterval(-10), now: now), "Due now")
        XCTAssertEqual(MorphScheduleStore.relativeNextRunLabel(for: now.addingTimeInterval(300), now: now), "in 5m")
        XCTAssertEqual(MorphScheduleStore.relativeNextRunLabel(for: now.addingTimeInterval(7200), now: now), "in 2h")
        XCTAssertEqual(MorphScheduleStore.relativeNextRunLabel(for: now.addingTimeInterval(172800), now: now), "in 2d")

        XCTAssertNil(MorphScheduleStore.intervalLabel(for: nil))
        XCTAssertEqual(MorphScheduleStore.intervalLabel(for: 900), "Every 15m")
        XCTAssertEqual(MorphScheduleStore.intervalLabel(for: 14400), "Every 4h")
        XCTAssertEqual(MorphScheduleStore.intervalLabel(for: 86400), "Daily")
    }

    func testDynamicIslandResetCreatesNewConversationWithoutMutatingPrevious() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-island-isolation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let model = NotchModel()
        model.conversationStore = MorphConversationStore(storageDirectoryURL: tempDir)
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        let first = model.conversationStore.resolveMentionedBotAndPrompt(from: "@Researcher Compare Q3 pricing notes")
        model.conversationStore.selectBot(first.bot.id)
        let researcherConv = model.conversationStore.appendUserTurn(first.cleanPrompt, botID: first.bot.id)
        model.islandMode = .conversation

        XCTAssertEqual(model.conversationStore.conversations.count, 1)
        XCTAssertEqual(researcherConv.botID, "researcher")

        controller.resetToCompactDynamicIsland()
        XCTAssertEqual(model.islandMode, .idle)
        XCTAssertNil(model.conversationStore.activeConversationID)

        let second = model.conversationStore.resolveMentionedBotAndPrompt(from: "@Coder Write unit tests")
        model.conversationStore.selectBot(second.bot.id)
        let coderConv = model.conversationStore.appendUserTurn(second.cleanPrompt, botID: second.bot.id)
        model.islandMode = .conversation

        XCTAssertEqual(model.conversationStore.conversations.count, 2)
        XCTAssertNotEqual(coderConv.id, researcherConv.id)
        XCTAssertEqual(coderConv.botID, "coder")
        XCTAssertEqual(coderConv.turns.map(\.text), ["Write unit tests"])

        let preservedResearcher = try XCTUnwrap(
            model.conversationStore.conversations.first(where: { $0.id == researcherConv.id })
        )
        XCTAssertEqual(preservedResearcher.botID, "researcher")
        XCTAssertEqual(preservedResearcher.turns.map(\.text), ["Compare Q3 pricing notes"])
    }

    func testNaturalLanguageScheduleParsingSmartTitleAndBuckets() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-nl-sched-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store = MorphScheduleStore(storageURL: tempURL)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let baseNow = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 7, minute: 0))!

        let calItem = try XCTUnwrap(
            store.scheduleFromNaturalLanguage(
                "At 5:00 p.m., I want you to pull up my calendar and summarize what I have done for today",
                now: baseNow,
                calendar: calendar
            )
        )
        XCTAssertEqual(calItem.title, "Calendar Summary")
        XCTAssertEqual(calItem.kind, .task)
        XCTAssertEqual(calendar.component(.hour, from: calItem.nextRunAt), 17)
        XCTAssertEqual(MorphScheduleStore.dailyBucket(for: calItem.nextRunAt, calendar: calendar), .evening)
        XCTAssertEqual(MorphScheduleStore.clockTimeLabel(for: calItem.nextRunAt), "5:00 PM")

        let okSixItem = try XCTUnwrap(
            store.scheduleFromNaturalLanguage(
                "OK, give me a morning update at 6am",
                now: baseNow,
                calendar: calendar
            )
        )
        XCTAssertEqual(okSixItem.title, "Morning Update")
        XCTAssertEqual(MorphScheduleStore.clockTimeLabel(for: okSixItem.nextRunAt), "6:00 AM")

        let contextFallback = try XCTUnwrap(
            store.scheduleFromNaturalLanguage(
                "OK give me that at 6",
                recentConversationTitles: ["Q3 Pricing Research"],
                now: baseNow,
                calendar: calendar
            )
        )
        XCTAssertEqual(contextFallback.title, "Q3 Pricing Research")

        let morningItem = try XCTUnwrap(
            store.scheduleFromNaturalLanguage(
                "Every morning at 8:00 a.m. give me a morning brief",
                now: baseNow,
                calendar: calendar
            )
        )
        XCTAssertEqual(morningItem.title, "Morning Brief")
        XCTAssertEqual(morningItem.intervalSeconds, 86400)
        XCTAssertEqual(MorphScheduleStore.dailyBucket(for: morningItem.nextRunAt, calendar: calendar), .morning)

        let afternoonItem = try XCTUnwrap(
            store.scheduleFromNaturalLanguage(
                "Remind me at 2:30 p.m. to submit expense report",
                now: baseNow,
                calendar: calendar
            )
        )
        XCTAssertEqual(afternoonItem.title, "Expense Report")
        XCTAssertEqual(afternoonItem.kind, .reminder)
        XCTAssertEqual(MorphScheduleStore.dailyBucket(for: afternoonItem.nextRunAt, calendar: calendar), .afternoon)

        let attachedItem = try XCTUnwrap(
            store.scheduleFromNaturalLanguage(
                "At 5:00 p.m., summarize my calendar",
                goalOverride: "At 5:00 p.m., summarize my calendar\n\n[Attached File: notes.md]",
                now: baseNow,
                calendar: calendar
            )
        )
        XCTAssertEqual(attachedItem.title, "Calendar Summary")
        XCTAssertTrue(attachedItem.goalOrMessage.contains("[Attached File: notes.md]"))

        XCTAssertEqual(MorphScheduleStore.recommendedEffortLevel(for: "Summarize my calendar"), .low)
        XCTAssertEqual(MorphScheduleStore.recommendedEffortLevel(for: "Analyze and debug the auth worker logs"), .medium)
    }

    func testBackgroundConversationKeepsRunningAcrossNewChatSettingsAndOnlyEscStopsActive() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-bg-runner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let model = NotchModel()
        model.conversationStore = MorphConversationStore(storageDirectoryURL: tempDir)
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        // 1. Start Conversation A and submit a running task
        let convA = model.conversationStore.appendUserTurn("Research Q3 pricing", botID: "researcher")
        model.bindActiveRunner(to: convA.id)
        let runnerA = model.agentRunner
        model.islandMode = .conversation
        _ = runnerA.submit(goal: "Research Q3 pricing")
        XCTAssertTrue(runnerA.isRunning)

        // 2. Create a new chat (Conversation B) — runnerA must keep running
        let convB = model.conversationStore.startNewConversation(botID: "coder")
        model.switchToConversationRunner(for: convB.id)
        let runnerB = model.agentRunner
        XCTAssertTrue(runnerB !== runnerA)
        XCTAssertTrue(runnerA.isRunning)

        // 3. Open Settings and press ESC to exit Settings — runnerA must keep running
        model.islandMode = .settings
        controller.handleEscapeKey()
        XCTAssertEqual(model.islandMode, .conversation)
        XCTAssertTrue(runnerA.isRunning)

        // 4. Return to Dynamic Island — runnerA must STILL keep running
        controller.resetToCompactDynamicIsland()
        XCTAssertEqual(model.islandMode, .idle)
        XCTAssertTrue(runnerA.isRunning)

        // 5. Start a prompt on Conversation B while Conversation A runs in background
        model.conversationStore.selectConversation(convB.id)
        model.switchToConversationRunner(for: convB.id)
        model.islandMode = .conversation
        _ = model.agentRunner.submit(goal: "Write unit tests")
        XCTAssertTrue(runnerB.isRunning)
        XCTAssertTrue(runnerA.isRunning)

        // 6. Switch back to Conversation A and press ESC — stops ONLY runnerA, runnerB keeps running
        model.conversationStore.selectConversation(convA.id)
        model.switchToConversationRunner(for: convA.id)
        XCTAssertTrue(model.agentRunner === runnerA)
        controller.handleEscapeKey()
        XCTAssertFalse(runnerA.isRunning)
        XCTAssertTrue(runnerB.isRunning)

        runnerB.cancel()
    }

    func testWindowTrafficLightFullScreenAndResizableCustomSize() throws {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer { controller.teardown() }

        controller.presentAgentPopup()
        XCTAssertTrue(controller.panel.styleMask.contains(.resizable))

        _ = model.conversationStore.appendUserTurn("Test full screen and resize")
        model.islandMode = .conversation
        let defaultWidth = controller.currentAgentPopupWidth
        let defaultHeight = controller.currentAgentPopupHeight

        // Custom stretch resize
        model.customExpandedSize = NSSize(width: 920, height: 640)
        XCTAssertEqual(controller.currentAgentPopupWidth, 920)
        XCTAssertEqual(controller.currentAgentPopupHeight, 640)

        // Minimum clamp when shrinking smaller
        model.customExpandedSize = NSSize(width: 200, height: 100)
        XCTAssertEqual(controller.currentAgentPopupWidth, MorphController.agentPopupWidth)
        XCTAssertEqual(controller.currentAgentPopupHeight, 280)

        model.customExpandedSize = nil
        XCTAssertEqual(controller.currentAgentPopupWidth, defaultWidth)
        XCTAssertEqual(controller.currentAgentPopupHeight, defaultHeight)

        // Green button: toggle full screen on and off
        controller.toggleFullScreen()
        XCTAssertTrue(model.isFullScreenExpanded)
        if let screen = controller.targetScreen() {
            XCTAssertEqual(controller.currentAgentPopupWidth, screen.visibleFrame.width)
            XCTAssertEqual(controller.currentAgentPopupHeight, screen.visibleFrame.height)
        }

        // ESC exits full screen first without closing
        controller.handleEscapeKey()
        XCTAssertFalse(model.isFullScreenExpanded)
        XCTAssertTrue(controller.isAgentPopupOpen)
    }

    func testVisualPreviewHidesMorphUIAndRestoresOnClose() throws {
        let model = NotchModel()
        let controller = MorphController(model: model)
        defer {
            MorphVisualPreviewController.shared.close()
            controller.teardown()
        }

        controller.presentAgentPopup()
        XCTAssertTrue(controller.isAgentPopupOpen)

        let spec = MarkdownFormatting.ChartSpec(
            type: .line,
            title: "NVDA Closing Price",
            xLabel: "Month",
            yLabel: "USD",
            unit: "$",
            data: [.init(label: "Jan", value: 180), .init(label: "Feb", value: 195)],
            series: nil
        )
        MorphVisualPreviewController.shared.showChart(spec)
        XCTAssertTrue(MorphVisualPreviewController.shared.isPresented)
        XCTAssertFalse(controller.isAgentPopupOpen)

        MorphVisualPreviewController.shared.close()
        XCTAssertFalse(MorphVisualPreviewController.shared.isPresented)
        XCTAssertTrue(controller.isAgentPopupOpen)
    }

    func testBaseSpotlightAnchorPreventsPostResizeJump() throws {
        let screenFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let visibleFrame = NSRect(x: 0, y: 25, width: 1440, height: 850)
        let resizedFrame = NSRect(x: 200, y: 210, width: 920, height: 640)

        let baseAnchor = MorphController.baseSpotlightAnchor(fromPanelFrame: resizedFrame)
        let widthDelta = resizedFrame.width - MorphController.agentPopupWidth
        let adjustedAnchor = SpotlightAnchor(x: baseAnchor.x - widthDelta / 2, top: baseAnchor.top)

        let resolved = MorphController.resolvedSpotlightFrame(
            anchor: adjustedAnchor,
            visible: visibleFrame,
            screenFrame: screenFrame,
            width: resizedFrame.width,
            height: resizedFrame.height
        )

        XCTAssertEqual(resolved.frame.origin.x, resizedFrame.origin.x, accuracy: 0.5)
        XCTAssertEqual(resolved.frame.origin.y, resizedFrame.origin.y, accuracy: 0.5)
        XCTAssertEqual(resolved.frame.width, resizedFrame.width, accuracy: 0.5)
        XCTAssertEqual(resolved.frame.height, resizedFrame.height, accuracy: 0.5)
    }

    func testUpdateAndDeleteCustomBotPreservesBuiltIns() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph-bot-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = MorphConversationStore(storageDirectoryURL: tempDir)
        let custom = store.createBot(
            name: "Travel",
            subtitle: "Flights and hotels",
            instructions: "Compare flight options",
            tools: [],
            keepOngoingConversation: true
        )
        XCTAssertEqual(store.selectedBotID, custom.id)

        store.updateBot(
            id: custom.id,
            name: "Travel Planner",
            subtitle: "Flights, hotels, and itineraries",
            instructions: "Present prices in a table"
        )
        let updated = try XCTUnwrap(store.bots.first(where: { $0.id == custom.id }))
        XCTAssertEqual(updated.name, "Travel Planner")
        XCTAssertEqual(updated.subtitle, "Flights, hotels, and itineraries")
        XCTAssertEqual(updated.instructions, "Present prices in a table")

        // Built-in bot cannot be deleted
        let initialCount = store.bots.count
        store.deleteBot(id: "morph")
        XCTAssertEqual(store.bots.count, initialCount)

        // Custom bot deletes cleanly and resets selectedBotID
        store.deleteBot(id: custom.id)
        XCTAssertFalse(store.bots.contains(where: { $0.id == custom.id }))
        XCTAssertEqual(store.selectedBotID, "morph")
    }
}
