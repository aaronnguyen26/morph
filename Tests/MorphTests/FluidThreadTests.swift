import XCTest
import AppKit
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

        // 8. Conversations History across all bots
        model.islandMode = .history
        try capture(model: model, width: 680, height: 456, filename: "test_shot_7_history.png")
    }
}
