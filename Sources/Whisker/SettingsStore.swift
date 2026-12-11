import Combine
import Foundation
import WhiskerCore

/// The pointer values a device had before Whisker changed them, so they can be put back.
struct OriginalPointer: Codable, Equatable {
    /// `HIDPointerResolution` in 16.16 fixed point.
    var resolution: Int64?
    /// `HIDMouseAcceleration` in 16.16 fixed point.
    var acceleration: Int64?
}

/// Small file Whisker uses to notice it didn't quit cleanly last time.
struct RunState: Codable, Equatable {
    var cleanExit = true
    var originalPointers: [String: OriginalPointer] = [:]
    /// Wheel values Whisker changed and has not yet put back, by device.
    var originalWheels: [String: WheelRecord] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cleanExit = try c.decodeIfPresent(Bool.self, forKey: .cleanExit) ?? true
        originalPointers = try c.decodeIfPresent([String: OriginalPointer].self, forKey: .originalPointers) ?? [:]
        originalWheels = try c.decodeIfPresent([String: WheelRecord].self, forKey: .originalWheels) ?? [:]
    }
}

/// Owns `settings.json`: loads it at launch (repairing what it can), saves changes shortly after they're
/// made, and imports and exports copies.
@MainActor
final class SettingsStore: ObservableObject {
    static let saveDelay: TimeInterval = 0.3

    @Published var settings: WhiskerSettings {
        didSet { if settings != oldValue { scheduleSave() } }
    }
    /// Problems fixed while loading, shown once in the settings window.
    @Published private(set) var loadIssues: [ValidationIssue] = []
    /// Set when the file belongs to a newer Whisker, or exists but can't be read or set aside; nothing is
    /// written so it isn't damaged.
    @Published private(set) var readOnlyReason: String?

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent("settings.json") }
    var stateURL: URL { directory.appendingPathComponent("state.json") }
    /// Written while a pointer speed change waits to be kept, removed once it is kept or reverted.
    var pointerTrialURL: URL { directory.appendingPathComponent("pointer-trial.json") }

    private var pendingSave: DispatchWorkItem?

    nonisolated static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Whisker", isDirectory: true)
    }

    init(directory: URL = SettingsStore.defaultDirectory) {
        self.directory = directory
        settings = .default
        load()
    }

    func load() {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch where Self.isMissingFile(error) {
            Log.settings.info("No settings file yet; using defaults")
            readOnlyReason = nil
            settings = .default
            return
        } catch {
            readOnlyReason = "settings.json couldn’t be read (\(error.localizedDescription)). Whisker is using default settings and won’t save changes until the file can be read."
            Log.settings.error("Settings file couldn’t be read; not saving changes: \(error.localizedDescription, privacy: .public)")
            settings = .default
            return
        }
        do {
            let (loaded, issues) = try SettingsCodec.decodeRepairing(data)
            readOnlyReason = nil
            settings = loaded
            loadIssues = issues
            for issue in issues {
                Log.settings.warning("Repaired settings: \(Log.redactingDeviceSerials(issue.description), privacy: .public)")
            }
        } catch SettingsCodec.Failure.newerSchema(let version) {
            readOnlyReason = SettingsCodec.Failure.newerSchema(version).errorDescription
            Log.settings.error("Settings file is from a newer version (schema \(version)); not saving changes")
            settings = .default
        } catch {
            let backup = directory.appendingPathComponent("settings.unreadable-\(Self.timestamp()).json")
            do {
                try FileManager.default.moveItem(at: fileURL, to: backup)
            } catch let moveError {
                readOnlyReason = "settings.json is damaged and couldn’t be set aside (\(moveError.localizedDescription)). Whisker is using default settings and won’t save changes over it."
                Log.settings.error("Settings file unreadable and couldn’t be moved; not saving changes: \(moveError.localizedDescription, privacy: .public)")
                settings = .default
                return
            }
            readOnlyReason = nil
            Log.settings.error("Settings file unreadable, moved to \(backup.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            loadIssues = [ValidationIssue("settings.json", "The file couldn’t be read and was set aside as \(backup.lastPathComponent). Whisker started with default settings.")]
            settings = .default
        }
    }

    func dismissLoadIssues() {
        loadIssues = []
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard readOnlyReason == nil else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try SettingsCodec.encode(settings).write(to: fileURL, options: .atomic)
        } catch {
            Log.settings.error("Couldn’t save settings: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Replaces the settings with a file the user picked. The file must be valid as it is.
    func importSettings(from url: URL) throws {
        let data = try Data(contentsOf: url)
        let imported = try SettingsCodec.decodeValidated(data)
        readOnlyReason = nil
        settings = imported
        saveNow()
        Log.settings.info("Imported settings from \(url.lastPathComponent, privacy: .public)")
    }

    func exportSettings(to url: URL) throws {
        try SettingsCodec.encode(settings).write(to: url, options: .atomic)
    }

    func resetToDefaults() {
        readOnlyReason = nil
        settings = .default
    }

    // MARK: Run state

    func loadRunState() -> RunState {
        guard let data = try? Data(contentsOf: stateURL), let state = try? JSONDecoder().decode(RunState.self, from: data) else {
            return RunState()
        }
        return state
    }

    func saveRunState(_ state: RunState) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        } catch {
            Log.app.error("Couldn’t save run state: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Unconfirmed pointer change

    func loadPointerTrial() -> PointerTrialJournalEntry {
        let data: Data
        do {
            data = try Data(contentsOf: pointerTrialURL)
        } catch where Self.isMissingFile(error) {
            return .empty
        } catch {
            return .unreadable
        }
        guard let record = try? JSONDecoder().decode(PointerTrialRecord.self, from: data),
              record.version == PointerTrialRecord.currentVersion
        else { return .unreadable }
        return .record(record)
    }

    /// Complete on disk when it returns: written to a temporary file, then moved over the old one.
    func savePointerTrial(_ record: PointerTrialRecord) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: pointerTrialURL, options: .atomic)
    }

    func clearPointerTrial() throws {
        guard FileManager.default.fileExists(atPath: pointerTrialURL.path) else { return }
        try FileManager.default.removeItem(at: pointerTrialURL)
    }

    nonisolated static func isMissingFile(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoSuchFileError { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOENT) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? Error { return isMissingFile(underlying) }
        return false
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}
