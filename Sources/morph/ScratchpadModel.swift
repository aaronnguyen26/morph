import Cocoa
import SwiftUI
import Combine

public struct ScratchpadNote: Identifiable, Codable, Equatable {
    public let id: UUID
    public var title: String
    public var content: String
    public let createdAt: Date
    public var updatedAt: Date
    
    public init(
        id: UUID = UUID(),
        title: String? = nil,
        content: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.title = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
            : Self.deriveTitle(from: content)
    }
    
    public var preview: String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Empty Note" }
        return trimmed.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? trimmed
    }
    
    public static func deriveTitle(from content: String) -> String {
        let firstLine = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        if firstLine.isEmpty {
            return "Untitled Note"
        }
        return String(firstLine.prefix(48))
    }
}

@MainActor
public final class ScratchpadModel: ObservableObject {
    @Published public var text: String = "" {
        didSet {
            if !text.isEmpty && canUndoClear {
                canUndoClear = false
                cachedClearedText = nil
                undoTimer?.cancel()
                undoTimer = nil
            }
            updateCounts()
            guard !isRestoring else { return }
            if !isSwitchingNote {
                syncActiveNoteWithText()
            }
            persistText()
        }
    }
    
    @Published public var notes: [ScratchpadNote] = []
    @Published public var activeNoteID: UUID? = nil
    @Published public var wordCount: Int = 0
    @Published public var charCount: Int = 0
    @Published public var canUndoClear: Bool = false
    @Published public var showCopiedAlert: Bool = false
    
    private var cachedClearedText: String? = nil
    private var undoTimer: AnyCancellable?
    private var copiedAlertWorkItem: DispatchWorkItem?
    private var diskPersistWorkItem: DispatchWorkItem?
    private let diskPersistQueue = DispatchQueue(label: "com.morph.scratchpad.persist", qos: .utility)
    private var isRestoring: Bool = false
    private var isSwitchingNote: Bool = false
    
    private let userDefaults: UserDefaults
    private let customStorageDirectory: URL?
    private let kStorageKey = "MorphScratchpadContent"
    private let kNotesStorageKey = "MorphScratchpadNotes"
    
    public init(userDefaults: UserDefaults = .standard, storageDirectory: URL? = nil) {
        self.userDefaults = userDefaults
        self.customStorageDirectory = storageDirectory
        isRestoring = true
        loadPersistedNotes()
        loadPersistedText()
        if notes.isEmpty && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let migrated = ScratchpadNote(content: text)
            notes = [migrated]
            activeNoteID = migrated.id
        } else if activeNoteID == nil, !text.isEmpty, let match = notes.first(where: { $0.content == text }) {
            activeNoteID = match.id
        }
        isRestoring = false
        updateCounts()
    }
    
    public func copyAll() {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        MorphHaptics.generic()
        
        showCopiedAlert = true
        copiedAlertWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.showCopiedAlert = false
        }
        copiedAlertWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: workItem)
    }
    
    public func insertBulletItem() {
        if text.isEmpty || text.hasSuffix("\n") {
            text += "• "
        } else {
            text += "\n• "
        }
        MorphHaptics.alignment()
    }
    
    public func insertTimestamp() {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let stamp = "[\(formatter.string(from: Date()))] "
        if text.isEmpty || text.hasSuffix("\n") || text.hasSuffix(" ") {
            text += stamp
        } else {
            text += " " + stamp
        }
        MorphHaptics.alignment()
    }
    
    public func clear() {
        guard !text.isEmpty else { return }
        cachedClearedText = text
        canUndoClear = true
        text = ""
        
        undoTimer?.cancel()
        undoTimer = Timer.publish(every: 8.0, tolerance: 2.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.canUndoClear = false
                    self?.cachedClearedText = nil
                    self?.undoTimer?.cancel()
                    self?.undoTimer = nil
                }
            }
    }
    
    public func undoClear() {
        guard canUndoClear, let cached = cachedClearedText else { return }
        canUndoClear = false
        cachedClearedText = nil
        undoTimer?.cancel()
        undoTimer = nil
        text = cached
    }
    
    // MARK: - Multi-Note Management (Create, Select/Edit, Update, Delete)
    
    /// Starts a blank note without deleting previously saved notes.
    public func startNewNote() {
        canUndoClear = false
        cachedClearedText = nil
        undoTimer?.cancel()
        undoTimer = nil
        activeNoteID = nil
        isSwitchingNote = true
        text = ""
        isSwitchingNote = false
    }
    
    /// Explicitly creates and saves a new note, making it the active note.
    @discardableResult
    public func saveNewNote(title: String? = nil, content: String? = nil) -> ScratchpadNote {
        let noteContent = content ?? text
        let note = ScratchpadNote(title: title, content: noteContent)
        notes.insert(note, at: 0)
        activeNoteID = note.id
        isSwitchingNote = true
        text = note.content
        isSwitchingNote = false
        persistNotes()
        persistText()
        return note
    }
    
    /// Selects an existing saved note so the user can view and edit/update it.
    public func selectNote(id: UUID) {
        guard let note = notes.first(where: { $0.id == id }) else { return }
        canUndoClear = false
        cachedClearedText = nil
        undoTimer?.cancel()
        undoTimer = nil
        activeNoteID = note.id
        isSwitchingNote = true
        text = note.content
        isSwitchingNote = false
        persistText()
    }
    
    /// Updates an existing note's content and optional title.
    public func updateNote(id: UUID, content: String, title: String? = nil) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[index].content = content
        if let title = title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            notes[index].title = trimmed.isEmpty ? ScratchpadNote.deriveTitle(from: content) : trimmed
        } else {
            notes[index].title = ScratchpadNote.deriveTitle(from: content)
        }
        notes[index].updatedAt = Date()
        if activeNoteID == id {
            isSwitchingNote = true
            text = content
            isSwitchingNote = false
        }
        persistNotes()
        persistText()
    }
    
    /// Deletes a saved note by ID. If it was the active note, clears the editor.
    public func deleteNote(id: UUID) {
        notes.removeAll { $0.id == id }
        if activeNoteID == id {
            activeNoteID = nil
            isSwitchingNote = true
            text = ""
            isSwitchingNote = false
        }
        persistNotes()
        persistText()
    }
    
    private func syncActiveNoteWithText() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let currentID = activeNoteID, let idx = notes.firstIndex(where: { $0.id == currentID }) {
            notes[idx].content = text
            notes[idx].title = ScratchpadNote.deriveTitle(from: text)
            notes[idx].updatedAt = Date()
            persistNotes()
        } else if !trimmed.isEmpty {
            let newNote = ScratchpadNote(content: text)
            notes.insert(newNote, at: 0)
            activeNoteID = newNote.id
            persistNotes()
        }
    }
    
    private func updateCounts() {
        charCount = text.count
        let words = text.split { $0.isWhitespace || $0.isNewline }
        wordCount = words.count
    }
    
    private func resolvedStorageDirectory() -> URL? {
        if let customStorageDirectory {
            return customStorageDirectory
        }
        return FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Morph", isDirectory: true)
    }
    
    private func persistNotes() {
        if let encoded = try? JSONEncoder().encode(notes) {
            userDefaults.set(encoded, forKey: kNotesStorageKey)
        }
    }
    
    private func loadPersistedNotes() {
        if let data = userDefaults.data(forKey: kNotesStorageKey),
           let decoded = try? JSONDecoder().decode([ScratchpadNote].self, from: data) {
            self.notes = decoded
            return
        }
        guard let morphDir = resolvedStorageDirectory() else { return }
        let notesURL = morphDir.appendingPathComponent("scratchpad_notes.json")
        if let data = try? Data(contentsOf: notesURL),
           let decoded = try? JSONDecoder().decode([ScratchpadNote].self, from: data) {
            self.notes = decoded
        }
    }
    
    private func persistText() {
        userDefaults.set(text, forKey: kStorageKey)
        
        let currentText = self.text
        let currentNotes = self.notes
        let targetDir = resolvedStorageDirectory()
        diskPersistWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            guard let morphDir = targetDir else { return }
            let fileManager = FileManager.default
            do {
                if !fileManager.fileExists(atPath: morphDir.path) {
                    try fileManager.createDirectory(at: morphDir, withIntermediateDirectories: true)
                }
                let fileURL = morphDir.appendingPathComponent("scratchpad.json")
                let dict: [String: Any] = ["content": currentText, "timestamp": Date().timeIntervalSince1970]
                let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted])
                try data.write(to: fileURL, options: .atomic)
                
                let notesURL = morphDir.appendingPathComponent("scratchpad_notes.json")
                let notesData = try JSONEncoder().encode(currentNotes)
                try notesData.write(to: notesURL, options: .atomic)
            } catch {
                // Ignore backup failure
            }
        }
        diskPersistWorkItem = workItem
        diskPersistQueue.asyncAfter(deadline: .now() + 0.25, execute: workItem)
    }
    
    private func loadPersistedText() {
        if let saved = userDefaults.string(forKey: kStorageKey) {
            self.text = saved
            return
        }
        
        guard let morphDir = resolvedStorageDirectory() else { return }
        let fileURL = morphDir.appendingPathComponent("scratchpad.json")
        if let data = try? Data(contentsOf: fileURL),
           let content = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let textContent = content["content"] as? String {
            self.text = textContent
        }
    }
}
