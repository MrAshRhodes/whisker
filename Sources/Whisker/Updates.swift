import AppKit
import WhiskerCore
import os

let updateLog = Logger(subsystem: WhiskerInfo.bundleIdentifier, category: "updates")

/// A scheduled check found an update while Whisker wasn't being looked at, so Sparkle's alert hasn't been seen yet.
/// A menu bar app has no Dock icon to bounce, so this is what the menus show until the alert gets attention.
struct PendingUpdate: Equatable {
    /// The version people see, such as "0.3.0".
    var version: String

    var menuTitle: String { "Update Available: Whisker \(version)…" }
}

/// The updater operations Whisker relies on. Sparkle in the app; a fake in tests.
@MainActor
protocol UpdateEngine: AnyObject {
    var automaticallyChecksForUpdates: Bool { get set }
    var updateCheckInterval: TimeInterval { get set }
    var canCheckForUpdates: Bool { get }
    var lastUpdateCheckDate: Date? { get }
    /// Called when `canCheckForUpdates` or `lastUpdateCheckDate` may have changed.
    var onChange: (() -> Void)? { get set }
    /// Called with the update a scheduled check found, and with nil once its alert has been seen or the session ended.
    var onPendingUpdateChange: ((PendingUpdate?) -> Void)? { get set }
    func start() throws
    func checkForUpdates()
}

/// Owns "Check for Updates…" and the automatic-check schedule.
///
/// - Automatic checks start off. The updater isn't even started at launch unless the user picked a schedule,
///   so nothing is requested until they choose one or check by hand.
/// - A copy installed by Homebrew never builds an updater; it points to `brew upgrade` instead.
/// - A build without an update signing key (built from source, ad-hoc) explains that it can't update itself.
/// - An update a scheduled check finds is held back and shown as `pendingUpdate`; choosing that menu item brings
///   Sparkle's alert forward. Sparkle would otherwise show it behind other apps, where nobody sees it.
@MainActor
final class UpdateController: NSObject, ObservableObject, NSMenuItemValidation {
    enum Availability: Equatable {
        case ready
        /// `hint` is set when Homebrew's records disagree with the running version.
        case homebrew(hint: String?)
        case unavailable(String)
    }

    struct Notice: Equatable {
        var title: String
        var message: String
        var copyableCommand: String?
        var link: URL?
    }

    static let releasesURL = WhiskerInfo.repositoryURL.appendingPathComponent("releases/latest")
    static let guideURL = URL(string: "https://mrashrhodes.github.io/whisker/guide.html#updates")!

    /// The app's updater. Created at launch so a schedule the user chose keeps running.
    static let shared = UpdateController.makeDefault()

    let availability: Availability
    @Published private(set) var frequency: UpdateCheckFrequency = .never
    @Published private(set) var canCheckNow = true
    @Published private(set) var lastCheck: Date?
    @Published private(set) var pendingUpdate: PendingUpdate?
    /// Called after `pendingUpdate` changes. A `$pendingUpdate` sink would run before the new value is set.
    var onPendingUpdateChange: (() -> Void)?

    private let engine: UpdateEngine?
    private let presentNotice: @MainActor (Notice) -> Void
    private(set) var isStarted = false

    /// `makeEngine` runs only for a direct install with a valid feed and key.
    init(
        source: UpdateInstallSource,
        configuration: Result<UpdateConfiguration, UpdateConfiguration.Problem>,
        runningVersion: String? = AppInfo.version,
        makeEngine: () -> UpdateEngine,
        presentNotice: @escaping @MainActor (Notice) -> Void = UpdateController.presentAlert
    ) {
        self.presentNotice = presentNotice
        switch (source, configuration) {
        case (.homebrew, _):
            availability = .homebrew(hint: source.staleRecordHint(runningVersion: runningVersion))
            engine = nil
        case (.direct, .failure(let problem)):
            availability = .unavailable(problem.explanation)
            engine = nil
        case (.direct, .success):
            availability = .ready
            engine = makeEngine()
        }
        super.init()

        guard let engine else {
            updateLog.info("Updater not started: \(String(describing: self.availability), privacy: .public)")
            return
        }
        engine.onChange = { [weak self] in self?.refresh() }
        engine.onPendingUpdateChange = { [weak self] in self?.setPendingUpdate($0) }
        frequency = UpdateCheckFrequency(
            automaticChecks: engine.automaticallyChecksForUpdates,
            interval: engine.updateCheckInterval
        )
        // Only a schedule the user chose needs the updater running at launch.
        if frequency != .never { _ = startIfNeeded(reportingErrors: false) }
        refresh()
    }

    /// The app's own updater: Sparkle, unless Homebrew manages this copy or the build has no update key.
    static func makeDefault() -> UpdateController {
        UpdateController(
            source: UpdateInstallSource.detect(bundleURL: Bundle.main.bundleURL),
            configuration: UpdateConfiguration.resolve(from: Bundle.main.infoDictionary),
            makeEngine: { SparkleUpdateEngine() }
        )
    }

    // MARK: - Actions

    @objc func checkForUpdates(_ sender: Any?) {
        switch availability {
        case .ready:
            guard let engine, startIfNeeded(reportingErrors: true) else { return }
            // A pending update's alert already exists, and Sparkle brings it forward whether or not
            // `canCheckForUpdates` has caught up with it.
            guard engine.canCheckForUpdates || pendingUpdate != nil else {
                refresh()
                return
            }
            engine.checkForUpdates()
            refresh()
        case .homebrew(let hint):
            presentNotice(Self.homebrewNotice(hint: hint))
        case .unavailable(let reason):
            presentNotice(Notice(
                title: "This Copy of Whisker Can’t Update Itself",
                message: reason + "\n\nDownload the latest version from the releases page.",
                link: Self.releasesURL
            ))
        }
    }

    /// Turns automatic checks on at the chosen interval, or off. Writes only when the user changes it.
    func setFrequency(_ newValue: UpdateCheckFrequency) {
        guard availability == .ready, let engine, newValue != frequency else { return }
        guard startIfNeeded(reportingErrors: true) else { return }
        if let interval = newValue.interval {
            // Interval first, so the cycle Sparkle schedules when checks turn on already uses it.
            engine.updateCheckInterval = interval
            engine.automaticallyChecksForUpdates = true
        } else {
            engine.automaticallyChecksForUpdates = false
        }
        frequency = newValue
        updateLog.info("Automatic update checks: \(newValue.rawValue, privacy: .public)")
        refresh()
    }

    func refresh() {
        guard let engine else {
            canCheckNow = true
            return
        }
        // Before the updater starts, a manual check is always possible: it starts the updater first.
        let canCheck = isStarted ? engine.canCheckForUpdates : true
        if canCheckNow != canCheck { canCheckNow = canCheck }
        let last = engine.lastUpdateCheckDate
        if lastCheck != last { lastCheck = last }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdates(_:)) { return canCheckNow || pendingUpdate != nil }
        return true
    }

    // MARK: - Private

    private func setPendingUpdate(_ update: PendingUpdate?) {
        guard pendingUpdate != update else { return }
        pendingUpdate = update
        refresh()
        onPendingUpdateChange?()
    }

    private func startIfNeeded(reportingErrors: Bool) -> Bool {
        guard let engine else { return false }
        if isStarted { return true }
        do {
            try engine.start()
            isStarted = true
            return true
        } catch {
            updateLog.error("Updater failed to start: \(error.localizedDescription, privacy: .public)")
            if reportingErrors {
                presentNotice(Notice(
                    title: "Couldn’t Check for Updates",
                    message: error.localizedDescription,
                    link: Self.releasesURL
                ))
            }
            return false
        }
    }

    static func homebrewNotice(hint: String? = nil) -> Notice {
        var message = "This copy of Whisker was installed with Homebrew, so Homebrew keeps it up to date. "
            + "Quit Whisker, then run this in Terminal:\n\n"
            + UpdateInstallSource.homebrewUpdateCommand
            + "\n\nReopen Whisker afterward. The tap may briefly lag a new release."
        if let hint { message += "\n\n" + hint }
        return Notice(
            title: "Homebrew Keeps Whisker Up to Date",
            message: message,
            copyableCommand: UpdateInstallSource.homebrewUpdateCommand
        )
    }

    @discardableResult
    static func copy(_ command: String, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(command, forType: .string)
    }

    static func presentAlert(_ notice: Notice) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = notice.title
        alert.informativeText = notice.message
        if notice.copyableCommand != nil {
            alert.addButton(withTitle: "Copy Command")
        } else if notice.link != nil {
            alert.addButton(withTitle: "Open Releases Page")
        }
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let command = notice.copyableCommand {
            copy(command)
        } else if let link = notice.link {
            NSWorkspace.shared.open(link)
        }
    }
}
