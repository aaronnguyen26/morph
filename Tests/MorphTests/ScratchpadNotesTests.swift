import XCTest
@testable import morph

@MainActor
final class ScratchpadNotesTests: XCTestCase {
    
    private var suiteName: String!
    private var testDefaults: UserDefaults!
    private var tempDir: URL!
    
    override func setUp() {
        super.setUp()
        suiteName = "ScratchpadNotesTests.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)!
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("morph_scratchpad_tests_\(UUID().uuidString)", isDirectory: true)
    }
    
    override func tearDown() {
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        testDefaults = nil
        suiteName = nil
        tempDir = nil
        super.tearDown()
    }
    
    private func makeModel() -> ScratchpadModel {
        ScratchpadModel(userDefaults: testDefaults, storageDirectory: tempDir)
    }
    
    func testCreateSelectUpdateAndDeleteMultipleNotes() {
        let pad = makeModel()
        XCTAssertTrue(pad.notes.isEmpty)
        
        // Typing into text auto-creates a note
        pad.text = "First idea\nDetails here"
        XCTAssertEqual(pad.notes.count, 1)
        let firstID = pad.activeNoteID
        XCTAssertNotNil(firstID)
        XCTAssertEqual(pad.notes.first?.title, "First idea")
        
        // Start a new blank note without losing the first
        pad.startNewNote()
        XCTAssertNil(pad.activeNoteID)
        XCTAssertEqual(pad.text, "")
        XCTAssertEqual(pad.notes.count, 1)
        
        // Save a second note explicitly
        let secondNote = pad.saveNewNote(title: "Grocery List", content: "• Apples\n• Coffee")
        XCTAssertEqual(pad.notes.count, 2)
        XCTAssertEqual(pad.activeNoteID, secondNote.id)
        XCTAssertEqual(pad.text, "• Apples\n• Coffee")
        
        // Switch back to the first note and edit it
        if let firstID {
            pad.selectNote(id: firstID)
            XCTAssertEqual(pad.activeNoteID, firstID)
            XCTAssertEqual(pad.text, "First idea\nDetails here")
            
            pad.updateNote(id: firstID, content: "First idea updated", title: "Updated Title")
            XCTAssertEqual(pad.text, "First idea updated")
            XCTAssertEqual(pad.notes.first(where: { $0.id == firstID })?.title, "Updated Title")
        }
        
        // Delete the second note while first is active
        pad.deleteNote(id: secondNote.id)
        XCTAssertEqual(pad.notes.count, 1)
        XCTAssertEqual(pad.activeNoteID, firstID)
        
        // Delete the active note
        if let firstID {
            pad.deleteNote(id: firstID)
            XCTAssertTrue(pad.notes.isEmpty)
            XCTAssertNil(pad.activeNoteID)
            XCTAssertEqual(pad.text, "")
        }
    }
    
    func testNotesPersistAcrossInstances() {
        let pad = makeModel()
        let noteA = pad.saveNewNote(title: "Idea A", content: "Content A")
        let noteB = pad.saveNewNote(title: "Idea B", content: "Content B")
        XCTAssertEqual(pad.notes.count, 2)
        
        let reloaded = makeModel()
        XCTAssertEqual(reloaded.notes.count, 2)
        XCTAssertTrue(reloaded.notes.contains(where: { $0.id == noteA.id && $0.content == "Content A" }))
        XCTAssertTrue(reloaded.notes.contains(where: { $0.id == noteB.id && $0.content == "Content B" }))
    }
    
    func testClearAndUndoClearPreservesBackwardsCompatibility() {
        let pad = makeModel()
        pad.text = "Temporary note"
        pad.clear()
        XCTAssertEqual(pad.text, "")
        XCTAssertTrue(pad.canUndoClear)
        
        pad.undoClear()
        XCTAssertEqual(pad.text, "Temporary note")
        XCTAssertFalse(pad.canUndoClear)
    }
}
