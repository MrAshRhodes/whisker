import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WhiskerCore

struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(SettingsPane.allCases, selection: Binding(
                get: { Optional(model.selectedPane) },
                set: { if let pane = $0 { model.selectedPane = pane } }
            )) { pane in
                Label(pane.title, systemImage: pane.symbolName).tag(pane)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 180, max: 220)
        } detail: {
            detail
                .frame(minWidth: 480, minHeight: 420)
                .navigationTitle(model.selectedPane.title)
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.selectedPane {
        case .general: GeneralPane(store: model.store, permission: model.permission, loginItem: model.loginItem)
        case .buttons: ButtonsPane(store: model.store)
        case .scrolling: ScrollingPane(store: model.store)
        case .pointer: PointerPane(store: model.store, devices: model.devices, pointer: model.pointer, orientation: model.orientation)
        case .applications: ApplicationsPane(store: model.store, pointer: model.pointer)
        case .devices: DevicesPane(store: model.store, devices: model.devices)
        case .updates: Form { Section { UpdatesSection() } }.formStyle(.grouped)
        case .about: AboutPane()
        }
    }
}

// MARK: - General

struct GeneralPane: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var store: SettingsStore
    @ObservedObject var permission: AccessibilityPermission
    @ObservedObject var loginItem: LoginItemController
    @StateObject private var messages = MessageState()

    var body: some View {
        Form {
            if let reason = store.readOnlyReason {
                Section { Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            if !store.loadIssues.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Some settings were fixed when Whisker started:", systemImage: "wrench.and.screwdriver")
                        ForEach(Array(store.loadIssues.prefix(6).enumerated()), id: \.offset) { _, issue in
                            Text("• \(issue.message)").font(.footnote).foregroundStyle(.secondary)
                        }
                        Button("Dismiss") { store.dismissLoadIssues() }
                    }
                }
            }
            Section {
                Toggle("Enable Whisker", isOn: Binding(get: { store.settings.general.enabled }, set: { model.setEnabled($0) }))
                Toggle("Show Whisker in the menu bar", isOn: $store.settings.general.showMenuBarIcon)
                if !store.settings.general.showMenuBarIcon {
                    Text("Open Whisker again from Finder or Spotlight to get back to these settings.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Open at login", isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) }))
                if loginItem.needsApproval {
                    HStack {
                        Text("Allow Whisker in Login Items to finish turning this on.").font(.footnote)
                        Button("Open Login Items") { loginItem.openLoginItemsSettings() }
                    }
                }
                if let error = loginItem.lastError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
            Section("Permission") {
                HStack {
                    Image(systemName: permission.isTrusted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(permission.isTrusted ? .green : .orange)
                    Text(permission.isTrusted ? "Whisker has Accessibility access." : "Whisker needs Accessibility access to change what your mouse does.")
                    Spacer()
                    if !permission.isTrusted {
                        Button("Open Accessibility Settings") { permission.openSystemSettings() }
                    }
                }
            }
            Section("Safety") {
                Toggle("Allow remapping the primary button", isOn: $store.settings.general.allowPrimaryButtonRemap)
                Text("When off, the primary button always clicks unless you hold a modifier key, so a mapping can never leave you without a working click.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Experimental") {
                Toggle("Enable Click Lock", isOn: $store.settings.general.experimentalClickLock)
                Text("Lets a button hold the primary button down for you until you press again. It has not yet been verified on hardware. If the button ever seems stuck, press and release the primary button yourself, or choose Release Click Lock in the menu bar.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Settings File") {
                HStack {
                    Button("Import…") { importSettings() }
                    Button("Export…") { exportSettings() }
                    Spacer()
                    Button("Reset to Defaults…", role: .destructive) { resetSettings() }
                }
                if let message = messages.text {
                    Text(message).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            permission.refresh()
            loginItem.refresh()
        }
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.importSettings(from: url)
            messages.text = "Imported \(url.lastPathComponent)."
        } catch {
            messages.text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func exportSettings() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Whisker Settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.exportSettings(to: url)
            messages.text = "Exported to \(url.lastPathComponent)."
        } catch {
            messages.text = error.localizedDescription
        }
    }

    private func resetSettings() {
        let alert = NSAlert()
        alert.messageText = "Reset all Whisker settings?"
        alert.informativeText = "Every mapping, profile and device setting goes back to how it was when you first installed Whisker."
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.resetToDefaults()
        messages.text = "Settings reset."
    }
}

final class MessageState: ObservableObject {
    @Published var text: String?
}

// MARK: - Profile header

/// Picks which profile the Buttons and Scrolling panes edit.
struct ProfileHeader: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var store: SettingsStore

    var body: some View {
        let profile = store.settings.profile(id: model.selectedProfileID) ?? store.settings.defaultProfile
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Editing", selection: Binding(
                    get: { profile.id },
                    set: { model.selectedProfileID = $0 }
                )) {
                    ForEach(store.settings.profiles) { profile in
                        Text(profile.isDefault ? "Default (all apps and mice)" : profile.name).tag(profile.id)
                    }
                }
                NewAppProfileMenu(store: store)
                    .fixedSize()
            }
            Text(scope(of: profile)).font(.footnote).foregroundStyle(.secondary)
            if !profile.match.apps.contains(ProfileMatch.any), profile.inherits == Profile.defaultID {
                Text("This app profile starts from Default. A mouse's own profile is not layered underneath it while the app is in front.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func scope(of profile: Profile) -> String {
        if profile.isDefault { return "Applies to all apps and mice unless a more specific profile overrides it." }
        let apps = profile.match.apps.contains(ProfileMatch.any)
            ? "all apps" : profile.match.apps.map { model.appName(forBundleID: $0) }.joined(separator: ", ")
        let mice = profile.match.devices.contains(ProfileMatch.any)
            ? "all mice" : profile.match.devices.map { store.settings.devices[$0]?.name ?? $0 }.joined(separator: ", ")
        let parent = profile.inherits.flatMap { store.settings.profile(id: $0)?.name }
        return "Applies to \(apps), using \(mice). \(parent.map { "Unchanged settings come from \($0)." } ?? "Does not inherit another profile.")"
    }
}

struct NewAppProfileMenu: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var store: SettingsStore
    var opensButtons = false

    var body: some View {
        Menu("New App Profile") {
            Section("Running Apps") {
                ForEach(runningApps, id: \.bundleIdentifier) { app in
                    Button(app.localizedName ?? app.bundleIdentifier ?? "App") {
                        if let id = app.bundleIdentifier { add(bundleID: id, name: app.localizedName) }
                    }
                }
                if runningApps.isEmpty {
                    Text("No new running apps")
                }
            }
            Button("Choose App…") { chooseApp() }
        }
    }

    private var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier else { return false }
            return store.settings.appProfile(bundleID: id) == nil
        }
        .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let id = Bundle(url: url)?.bundleIdentifier else {
            let alert = NSAlert()
            alert.messageText = "This app cannot have a profile"
            alert.informativeText = "The selected app has no bundle identifier, so Whisker cannot match it."
            alert.runModal()
            return
        }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        add(bundleID: id, name: name)
    }

    private func add(bundleID: String, name: String?) {
        model.addAppProfile(bundleID: bundleID, name: name)
        if opensButtons { model.selectedPane = .buttons }
    }
}

// MARK: - Scrolling

struct ScrollingPane: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var store: SettingsStore

    private static let modifierChoices: [(String, ModifierSet)] = [
        ("Off", []), ("Shift ⇧", .shift), ("Option ⌥", .option), ("Control ⌃", .control), ("Command ⌘", .command),
    ]

    var body: some View {
        let profile = model.profileBinding(model.selectedProfileID)
        let resolved = store.settings.resolvedProfile(id: profile.wrappedValue.id).scroll
        Form {
            Section {
                ProfileHeader(store: store)
            }
            if profile.wrappedValue.scroll == nil, !profile.wrappedValue.isDefault {
                Section {
                    HStack {
                        Text("This profile uses the scrolling settings it inherits.")
                        Spacer()
                        Button("Customise") { profile.wrappedValue.scroll = resolved }
                    }
                }
            } else {
                let scroll = Binding(
                    get: { profile.wrappedValue.scroll ?? .system },
                    set: { profile.wrappedValue.scroll = $0 }
                )
                Section("Wheel") {
                    Toggle("Set how far each notch scrolls", isOn: Binding(
                        get: { scroll.wrappedValue.linesPerNotch != nil },
                        set: { scroll.wrappedValue.linesPerNotch = $0 ? 3 : nil }
                    ))
                    if let lines = scroll.wrappedValue.linesPerNotch {
                        Stepper("\(lines) \(lines == 1 ? "line" : "lines") per notch", value: Binding(
                            get: { lines },
                            set: { scroll.wrappedValue.linesPerNotch = $0 }
                        ), in: ScrollMath.linesRange)
                        LabeledContent("Speed up quick spins") {
                            Slider(value: scroll.acceleration, in: ScrollMath.accelerationRange) {
                                EmptyView()
                            } minimumValueLabel: { Text("Off") } maximumValueLabel: { Text("Most") }
                            .accessibilityLabel("Speed up quick spins")
                        }
                    } else {
                        Text("macOS decides how far the wheel scrolls (System Settings › Mouse).")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Picker("Scroll sideways while holding", selection: Binding(
                        get: { scroll.wrappedValue.horizontalModifier },
                        set: { scroll.wrappedValue.horizontalModifier = $0 }
                    )) {
                        ForEach(Self.modifierChoices, id: \.1.rawValue) { Text($0.0).tag($0.1) }
                    }
                }
                speedSection(scroll)
                smoothSection(scroll)
                if !profile.wrappedValue.isDefault {
                    Section {
                        Button("Use Inherited Settings") { profile.wrappedValue.scroll = nil }
                    }
                }
            }
            NativeWheelSection(store: store, devices: model.devices, wheel: model.wheel)
            Section {
                Text("Reverse the wheel direction for a single mouse in Devices. Trackpads are never changed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Smooth scrolling

    @ViewBuilder private func smoothSection(_ scroll: Binding<ScrollSettings>) -> some View {
        Section("Smooth Notched Scrolling") {
            Toggle("Smooth notched scrolling", isOn: scroll.smoothScrolling)
            if scroll.wrappedValue.smoothScrolling {
                LabeledContent("Duration") {
                    Slider(value: Binding(
                        get: { Double(scroll.wrappedValue.smoothDuration) },
                        set: { scroll.wrappedValue.smoothDuration = Int($0.rounded()) }
                    ), in: Double(ScrollMath.smoothDurationRange.lowerBound)...Double(ScrollMath.smoothDurationRange.upperBound), step: 10) {
                        EmptyView()
                    } minimumValueLabel: { Text("Short") } maximumValueLabel: { Text("Long") }
                    .accessibilityLabel("Smoothing duration")
                    .accessibilityValue("\(scroll.wrappedValue.smoothDuration) milliseconds")
                }
                Text("\(scroll.wrappedValue.smoothDuration) ms. Reduce Motion in System Settings switches smoothing off.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text("Spreads the distance a wheel notch already scrolls over a short time. It adds no distance and no coasting. Trackpads, smooth-scrolling mice, touch mice and mice Whisker can't identify with certainty are left alone. Not yet verified in real apps.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: Speed while holding keys

    private static let speedPresets: [Double] = [0.25, 0.5, 2, 3, 4, 5, 8]

    /// The presets, plus the saved speed when it isn't one of them, so the picker always has a selection.
    private static func speedChoices(including current: Double) -> [Double] {
        speedPresets.contains(current) ? speedPresets : (speedPresets + [current]).sorted()
    }

    private static func speedTitle(_ speed: Double) -> String {
        "×" + speed.formatted()
    }

    private static func axesTitle(_ axes: ScalingAxes) -> String {
        switch axes {
        case .both: "Both directions"
        case .vertical: "Up and down only"
        case .horizontal: "Left and right only"
        }
    }

    /// Half speed on a key the sideways setting isn't using.
    private static func startingScaling(avoiding sideways: ModifierSet) -> ModifierScaling {
        let key = [ModifierSet.option, .control, .shift, .command].first { $0 != sideways.withoutFunction } ?? .option
        return ModifierScaling(modifiers: key, multiplier: 0.5)
    }

    @ViewBuilder private func speedSection(_ scroll: Binding<ScrollSettings>) -> some View {
        let scaling = scroll.wrappedValue.modifierScaling
        Section("Speed While Holding Keys") {
            Toggle("Scroll faster or slower while holding keys", isOn: Binding(
                get: { scroll.wrappedValue.modifierScaling != nil },
                set: { scroll.wrappedValue.modifierScaling = $0 ? Self.startingScaling(avoiding: scroll.wrappedValue.horizontalModifier) : nil }
            ))
            if let scaling {
                ModifierToggles(modifiers: Binding(
                    get: { scaling.modifiers },
                    set: { scroll.wrappedValue.modifierScaling?.modifiers = $0 }
                ))
                Picker("Speed", selection: Binding(
                    get: { scaling.multiplier },
                    set: { scroll.wrappedValue.modifierScaling?.multiplier = $0 }
                )) {
                    ForEach(Self.speedChoices(including: scaling.multiplier), id: \.self) { Text(Self.speedTitle($0)).tag($0) }
                }
                Picker("Applies to", selection: Binding(
                    get: { scaling.axes },
                    set: { scroll.wrappedValue.modifierScaling?.axes = $0 }
                )) {
                    ForEach(ScalingAxes.allCases, id: \.self) { Text(Self.axesTitle($0)).tag($0) }
                }
                if let problem = scaling.problem(horizontalModifier: scroll.wrappedValue.horizontalModifier) {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            Text("Hold the keys while turning the wheel. ×0.5 scrolls half as far and ×2 twice as far. Wheel mappings on the same keys take priority, and trackpads and smooth scrolling are left alone.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Pointer

struct PointerPane: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var store: SettingsStore
    @ObservedObject var devices: DeviceMonitor
    @ObservedObject var pointer: PointerController
    @ObservedObject var orientation: OrientationController

    var body: some View {
        Form {
            if let preview = orientation.preview {
                Section {
                    PendingOrientationBanner(store: store, orientation: orientation, preview: preview)
                        .id(preview.deadline)
                }
            }
            if let pending = pointer.pending {
                Section {
                    PendingSpeedBanner(store: store, pointer: pointer, pending: pending)
                        .id(pending.deadline)
                }
            }
            if let notice = pointer.notice {
                Section {
                    HStack(alignment: .firstTextBaseline) {
                        Label(notice.message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Dismiss") { pointer.dismissNotice() }
                    }
                }
            }
            let mice = devices.devices.filter { !$0.isExcluded }
            if mice.isEmpty {
                Section { Text("No mouse is connected.").foregroundStyle(.secondary) }
            }
            ForEach(mice) { device in
                Section(device.name) {
                    PointerDeviceControls(store: store, devices: devices, pointer: pointer, device: device)
                }
                Section {
                    OrientationControls(store: store, pointer: pointer, orientation: orientation, device: device)
                } header: {
                    Text("Orientation — \(device.name)")
                }
            }
            Section {
                Text("Speed here is a software multiplier on what the mouse reports. It isn’t the mouse’s own DPI, which only its maker’s software can change. Pointer settings apply while Whisker is running and go back to the system’s when it quits, or while an app you’ve bypassed is in front. Trackpads keep their own settings.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onDisappear {
            pointer.endSpeedEdit()
            // Nobody is left to keep a preview or finish a calibration.
            orientation.interrupt()
        }
    }
}

/// Keep or Revert for an orientation being tried live, which goes back by itself otherwise.
struct PendingOrientationBanner: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var orientation: OrientationController
    let preview: PointerOrientationPreview

    var body: some View {
        let name = store.settings.devices[preview.deviceID]?.name ?? ""
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Label("Keep this orientation?", systemImage: "exclamationmark.triangle").font(.headline)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = max(0, Int(preview.deadline.timeIntervalSince(context.date).rounded(.up)))
                    Text("\(name.isEmpty ? "This mouse" : name) is now turned \(OrientationControls.angleText(preview.proposed)). \(seconds > 0 ? "In \(seconds) \(seconds == 1 ? "second" : "seconds") it" : "It") goes back to \(OrientationControls.angleText(preview.previous)) unless you keep it.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Revert") { orientation.revert() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityHint("Goes back to the previous orientation now.")
                Button("Keep") { orientation.confirm() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityHint("Keeps the new orientation.")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// One mouse's orientation correction: a typed angle, quarter turns, Reset and the guided calibration.
struct OrientationControls: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var pointer: PointerController
    @ObservedObject var orientation: OrientationController
    let device: ConnectedDevice

    static let quarterTurns: [Double] = [0, 90, 180, 270]

    /// "not turned", "90° clockwise" or "45° anticlockwise".
    static func angleText(_ degrees: Double) -> String {
        let angle = PointerOrientationMath.normalisedDegrees(degrees) ?? 0
        if angle == 0 { return "not turned" }
        if angle == -180 { return "180°" }
        let magnitude = abs(angle).formatted(.number.precision(.fractionLength(0...1)))
        return "\(magnitude)° \(angle > 0 ? "clockwise" : "anticlockwise")"
    }

    var body: some View {
        let angle = orientation.displayedAngle(on: device.id)
        // A speed change waiting to be kept has the keyboard's Return and Escape; one thing at a time.
        let blocked = pointer.pending != nil || !store.settings.general.enabled
        let previewingOther = orientation.preview.map { $0.deviceID != device.id } ?? false
        LabeledContent("Angle") {
            HStack {
                TextField("Angle", value: Binding(
                    get: { angle },
                    set: { orientation.propose($0, on: device.id, name: device.name) }
                ), format: .number.precision(.fractionLength(0...1)))
                .multilineTextAlignment(.trailing)
                .frame(width: 64)
                .accessibilityLabel("Orientation angle in degrees, clockwise")
                .accessibilityValue(Self.angleText(angle))
                Text("°")
                Stepper("Angle", value: Binding(
                    get: { angle },
                    set: { orientation.propose($0, on: device.id, name: device.name) }
                ), step: 1)
                .labelsHidden()
                .accessibilityLabel("Adjust orientation by one degree")
            }
        }
        .disabled(blocked || previewingOther)
        LabeledContent("Quarter turns") {
            HStack {
                ForEach(Self.quarterTurns, id: \.self) { turn in
                    let normalised = PointerOrientationMath.normalisedDegrees(turn) ?? 0
                    Button("\(Int(turn))°") { orientation.propose(turn, on: device.id, name: device.name) }
                        .disabled(angle == normalised)
                        .accessibilityLabel(turn == 0 ? "No turn" : "Turn \(Int(turn)) degrees clockwise")
                }
                Button("Reset") { orientation.propose(0, on: device.id, name: device.name) }
                    .disabled(orientation.confirmedAngle(on: device.id) == 0 && angle == 0)
                    .accessibilityHint("Goes back to ordinary movement at once, without confirmation.")
            }
        }
        .disabled(blocked || previewingOther)
        calibrationRows(blocked: blocked)
        Text("Use this when the trackball sits sideways or upside down, so rolling it away from you moves the pointer up. It turns the pointer’s movement and drags for this device only, never the wheel, ring or buttons. A new angle is tried first and goes back by itself after \(Int(PointerMath.confirmationTimeout)) seconds unless you keep it. When Whisker can’t tell which device moved (for example two moving at once), movement passes through unturned.")
            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func calibrationRows(blocked: Bool) -> some View {
        switch orientation.calibration {
        case .recording(let id, let strokes) where id == device.id:
            VStack(alignment: .leading, spacing: 6) {
                Text("Roll the ball straight away from you in one comfortable stroke, then pause. Do this \(OrientationController.suggestedStrokes) times, using only this device.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Strokes recorded: \(strokes)")
                    .monospacedDigit()
                    .accessibilityLabel("\(strokes) \(strokes == 1 ? "stroke" : "strokes") recorded")
                HStack {
                    Spacer()
                    Button("Cancel") { orientation.cancelCalibration() }
                    Button("Done") { orientation.finishCalibration(name: device.name) }
                        .disabled(strokes < 3)
                        .accessibilityHint("Proposes an angle from the strokes and tries it.")
                }
            }
        case .result(let id, let assessment) where id == device.id:
            VStack(alignment: .leading, spacing: 6) {
                if let proposed = assessment.correctionDegrees {
                    Text("Proposed: \(Self.angleText(proposed)) (agreement \(Int((assessment.confidence * 100).rounded()))%). Try moving the pointer, then accept it or record again.")
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(Self.rejectionText(assessment.rejection))
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { orientation.cancelCalibration() }
                    Button("Retry") { orientation.retryCalibration() }
                        .accessibilityHint("Records the strokes again.")
                    if assessment.correctionDegrees != nil {
                        let previewing = orientation.preview?.deviceID == device.id
                        Button(previewing ? "Accept" : "Preview Again") { orientation.acceptCalibration(name: device.name) }
                            .accessibilityHint(previewing ? "Keeps the proposed orientation." : "Tries the proposed orientation again.")
                    }
                }
            }
        default:
            Button("Calibrate…") { orientation.startCalibration(on: device.id) }
                .disabled(blocked || orientation.preview != nil || orientation.calibration != .idle)
                .accessibilityHint("Records a few forward strokes and proposes an angle.")
        }
    }

    static func rejectionText(_ rejection: PointerCalibration.Rejection?) -> String {
        switch rejection {
        case .tooFewStrokes: return "At least three strokes are needed. Record again."
        case .insufficientMovement: return "A stroke was too short. Roll a little further each time and record again."
        case .inconsistentDirections: return "The strokes pointed different ways. Roll straight away from you each time and record again."
        case .invalidMovement, nil: return "The movement couldn’t be used. Record again."
        }
    }
}

/// Keep, Revert or Use System Settings for a big speed increase, which goes back by itself otherwise.
struct PendingSpeedBanner: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var pointer: PointerController
    let pending: PointerController.PendingChange

    var body: some View {
        let name = store.settings.devices[pending.deviceID]?.name ?? ""
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Label("Keep this pointer speed?", systemImage: "exclamationmark.triangle").font(.headline)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = max(0, Int(pending.deadline.timeIntervalSince(context.date).rounded(.up)))
                    Text("\(name.isEmpty ? "This mouse" : name) is now at \(Self.speedText(pending.proposed)). \(seconds > 0 ? "In \(seconds) \(seconds == 1 ? "second" : "seconds") it" : "It") goes back to \(Self.speedText(pending.previous)) unless you keep it.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Use System Settings") { pointer.useSystemSettings(on: pending.deviceID) }
                Button("Revert") { pointer.revertPending() }.keyboardShortcut(.cancelAction)
                Button("Keep") { pointer.confirmPending() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private static func speedText(_ selection: PointerSelection) -> String {
        selection.pointer.map { PointerMath.speedLabel($0.speed) } ?? "the system’s speed"
    }
}

/// What is being typed while a preset is renamed or a new one is named. SwiftUI's `@State` isn't available in
/// this build setup, so a small object holds it.
final class PresetEditState: ObservableObject {
    @Published var renamingID: String?
    @Published var isSaving = false
    @Published var text = ""

    func startRenaming(_ preset: PointerPreset) {
        isSaving = false
        renamingID = preset.id
        text = preset.name
    }

    func startSaving() {
        renamingID = nil
        isSaving = true
        text = ""
    }

    func finish() {
        renamingID = nil
        isSaving = false
        text = ""
    }
}

/// One mouse's speed, acceleration and saved speed presets.
struct PointerDeviceControls: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var store: SettingsStore
    @ObservedObject var devices: DeviceMonitor
    @ObservedObject var pointer: PointerController
    let device: ConnectedDevice
    @StateObject private var edit = PresetEditState()

    private var displayedSettings: DeviceSettings {
        var saved = store.settings.device(device.id)
        saved.pointerSelection = pointer.selection(on: device.id)
        return saved
    }

    var body: some View {
        let binding = model.deviceBinding(device.id, name: device.name)
        let saved = displayedSettings
        // While a change waits to be kept, nothing else may change the speed.
        let waiting = pointer.pending != nil || model.orientation.preview != nil
        if let factor = pointer.slowPointerFactors[device.id], let baseline = saved.pointer {
            LabeledContent("Temporary slowdown") {
                Text("\(PointerMath.speedLabel(SlowPointer.applying(factor, to: baseline).speed)) (baseline \(PointerMath.speedLabel(baseline.speed)))")
            }
            Button("Cancel Pointer Slowdown") { model.cancelSlowPointer() }
                .accessibilityHint("Restores the latest baseline. Let go of the held button before starting again.")
        } else if let reason = pointer.slowPointerUnavailable(on: device.id) {
            Text("Slow pointer while held is unavailable: \(reason)")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Toggle("Custom pointer speed", isOn: Binding(
            get: { saved.pointer != nil },
            set: { on in
                if on { binding.wrappedValue.pointer = PointerSettings() } else { pointer.useSystemSettings(on: device.id) }
            }
        ))
        .disabled(waiting && saved.pointer == nil)
        if let current = saved.pointer {
            LabeledContent("Speed") {
                HStack {
                    Slider(value: Binding(
                        get: { current.speed },
                        set: { pointer.setSpeed($0, on: device.id) }
                    ), in: PointerMath.speedRange) {
                        EmptyView()
                    } minimumValueLabel: { Text("Slow") } maximumValueLabel: { Text("Fast") } onEditingChanged: { editing in
                        if editing { pointer.beginSpeedEdit(on: device.id) } else { pointer.endSpeedEdit() }
                    }
                    .accessibilityLabel("Pointer speed")
                    .accessibilityValue(PointerMath.speedLabel(current.speed))
                    Text(PointerMath.speedLabel(current.speed)).monospacedDigit().frame(minWidth: 44, alignment: .trailing)
                }
            }
            .disabled(waiting)
            LabeledContent("Current") { Text(saved.pointerSpeedLabel ?? "Custom").foregroundStyle(.secondary) }
            Toggle("Linear (no acceleration)", isOn: Binding(
                get: { current.linear },
                set: { binding.wrappedValue.pointer?.linear = $0 }
            ))
            .disabled(waiting)
            if !current.linear {
                LabeledContent("Acceleration") {
                    Slider(value: Binding(
                        get: { current.acceleration },
                        set: { binding.wrappedValue.pointer?.acceleration = $0 }
                    ), in: PointerMath.accelerationRange) {
                        EmptyView()
                    } minimumValueLabel: { Text("Less") } maximumValueLabel: { Text("More") }
                    .accessibilityLabel("Pointer acceleration")
                    .accessibilityValue(current.acceleration.formatted(.number.precision(.fractionLength(0...2))))
                }
                .disabled(waiting)
            }
            if pointer.unsupported.contains(device.id) {
                Text("macOS didn’t accept a pointer change for this mouse.").font(.footnote).foregroundStyle(.orange)
            }
        }
        if pointer.restoreFailures.contains(device.id) {
            Text("Whisker couldn’t put this mouse’s own pointer settings back, so its speed and acceleration may still be in use. It keeps trying, and tries again when it next starts.")
                .font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(saved.pointerPresets) { preset in
            presetRow(preset, saved: saved)
        }
        if saved.pointer != nil { saveRow(saved) }
        if let reason = dormantReason(saved) {
            Text(reason).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Presets

    @ViewBuilder private func presetRow(_ preset: PointerPreset, saved: DeviceSettings) -> some View {
        let active = saved.activePointerPreset?.id == preset.id
        let refusal = pointer.refusal(forPreset: preset.id, on: device.id)
        HStack {
            Image(systemName: "checkmark")
                .opacity(active ? 1 : 0)
                .accessibilityHidden(true)
            if edit.renamingID == preset.id {
                TextField("Preset name", text: $edit.text)
                    .onSubmit { commitRename(preset) }
                Button("Save") { commitRename(preset) }
                    .disabled(PointerPreset.cleanedName(edit.text).isEmpty)
                Button("Cancel") { edit.finish() }
            } else {
                Text(preset.label)
                Spacer()
                if active {
                    Text("In use").foregroundStyle(.secondary)
                } else {
                    Button("Use") { pointer.selectPreset(preset.id, on: device.id) }
                        .disabled(refusal != nil)
                        .help(refusal?.message(device: device.name) ?? "Switch \(device.name) to \(preset.label)")
                        .accessibilityLabel("Use \(preset.name)")
                }
                Button { edit.startRenaming(preset) } label: { Image(systemName: "pencil") }
                    .buttonStyle(.borderless)
                    .help("Rename this preset")
                    .accessibilityLabel("Rename \(preset.name)")
                Button { delete(preset) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Delete this preset")
                    .accessibilityLabel("Delete \(preset.name)")
            }
        }
    }

    @ViewBuilder private func saveRow(_ saved: DeviceSettings) -> some View {
        if edit.isSaving {
            HStack {
                TextField("Preset name", text: $edit.text)
                    .onSubmit { commitSave() }
                Button("Save") { commitSave() }
                Button("Cancel") { edit.finish() }
            }
        } else if saved.pointerPresets.count < PointerPreset.maxPerDevice {
            Button("Save Current Speed as Preset…") { edit.startSaving() }
                .disabled(pointer.isBusy)
        } else {
            Text("A mouse can have \(PointerPreset.maxPerDevice) presets. Delete one to save another.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// Why switching presets does nothing for now, when that is down to settings rather than the mouse.
    private func dormantReason(_ saved: DeviceSettings) -> String? {
        guard let first = saved.pointerPresets.first,
              let refusal = store.settings.pointerPresetRefusal(deviceID: device.id, presetID: first.id, connected: devices.devices),
              [PointerPresetRefusal.whiskerOff, .deviceOff, .customSpeedOff].contains(refusal)
        else { return nil }
        return refusal.message(device: device.name)
    }

    private func commitSave() {
        var settings = store.settings
        guard settings.devices[device.id]?.savePointerPreset(named: edit.text) != nil else { return }
        store.settings = settings
        edit.finish()
    }

    private func commitRename(_ preset: PointerPreset) {
        var settings = store.settings
        guard settings.devices[device.id]?.renamePointerPreset(id: preset.id, to: edit.text) == true else { return }
        store.settings = settings
        edit.finish()
    }

    private func delete(_ preset: PointerPreset) {
        let uses = store.settings.mappingCount(usingPointerPreset: preset.id, on: device.id)
        if uses > 0 {
            let alert = NSAlert()
            alert.messageText = "Delete “\(preset.name)”?"
            alert.informativeText = uses == 1
                ? "A button mapping switches to this preset. It is removed too."
                : "\(uses) button mappings switch to this preset. They are removed too."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.hasDestructiveAction = true
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        store.settings.deletePointerPreset(id: preset.id, on: device.id)
        if edit.renamingID == preset.id { edit.finish() }
    }
}

// MARK: - Applications

struct ApplicationsPane: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var store: SettingsStore
    @ObservedObject var pointer: PointerController

    private var appProfiles: [Profile] {
        store.settings.profiles.filter { !$0.isDefault && !$0.match.apps.contains(ProfileMatch.any) }
    }

    var body: some View {
        Form {
            Section {
                Text("Give an app its own buttons and scrolling. New app profiles inherit Default, not a mouse's own profile. Unchanged settings still come from the inherited profile.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("App Profiles") {
                if appProfiles.isEmpty {
                    Text("No app profiles yet. Choose New App Profile below, then change just the buttons or scrolling that app needs.")
                        .foregroundStyle(.secondary)
                }
                ForEach(appProfiles) { profile in
                    HStack {
                        AppIcon(bundleID: profile.match.apps.first)
                        VStack(alignment: .leading) {
                            Text(profile.name)
                            Text(subtitle(profile)).font(.caption).foregroundStyle(.secondary)
                            Toggle("Bypass Whisker in this application", isOn: bypassBinding(profile))
                                .toggleStyle(.checkbox).font(.caption)
                        }
                        Spacer()
                        Button("Edit Buttons") {
                            model.selectedProfileID = profile.id
                            model.selectedPane = .buttons
                        }
                        .accessibilityLabel("Edit buttons for \(profile.name)")
                        Button("Edit Scrolling") {
                            model.selectedProfileID = profile.id
                            model.selectedPane = .scrolling
                        }
                        .accessibilityLabel("Edit scrolling for \(profile.name)")
                        Button(role: .destructive) {
                            confirmDelete(profile)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Delete this profile")
                        .accessibilityLabel("Delete the \(profile.name) profile")
                    }
                }
                NewAppProfileMenu(store: store, opensButtons: true)
                    .fixedSize()
            }
            Section("Application Bypass") {
                Text("While one of these apps is in front, Whisker leaves your buttons, wheel, scrolling and pointer speed alone, and puts them back when you switch to another app. Your profiles and the Enabled switch don’t change, and this works with or without Input Monitoring.")
                    .font(.footnote).foregroundStyle(.secondary)
                if bypassedApps.isEmpty {
                    Text("No apps are bypassed.").foregroundStyle(.secondary)
                }
                ForEach(bypassedApps, id: \.self) { id in
                    HStack {
                        AppIcon(bundleID: id)
                        VStack(alignment: .leading) {
                            Text(model.appName(forBundleID: id))
                            Text(id).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            model.setBypass(id, false)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Stop bypassing this app")
                        .accessibilityLabel("Stop bypassing \(model.appName(forBundleID: id))")
                    }
                }
                HStack {
                    Menu("Bypass Running App") {
                        ForEach(bypassCandidates, id: \.bundleIdentifier) { app in
                            Button(app.localizedName ?? app.bundleIdentifier ?? "App") {
                                if let id = app.bundleIdentifier { model.setBypass(id, true) }
                            }
                        }
                        if bypassCandidates.isEmpty {
                            Text("No other running apps")
                        }
                    }
                    .fixedSize()
                    Button("Choose App to Bypass…") { chooseBypassedApp() }
                }
                if !pointer.restoreFailures.isEmpty {
                    Label("Whisker couldn’t put the pointer settings back for some mice, so its speed and acceleration may still be in use. It keeps trying, and tries again when it next starts.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
                Text("Whisker can see which app is in front, not what a game does with its input. This isn’t raw-input mode, it doesn’t change Game Mode, and it can’t promise anti-cheat compatibility. A launcher and the game it starts can be separate apps, and which one is in front hasn’t been verified for particular games. Opening a Whisker window brings Whisker to the front, which ends the bypass until you switch back.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var bypassedApps: [String] {
        store.settings.general.bypassApps
            .sorted { model.appName(forBundleID: $0).localizedStandardCompare(model.appName(forBundleID: $1)) == .orderedAscending }
    }

    private var bypassCandidates: [NSRunningApplication] {
        let listed = Set(store.settings.general.bypassApps)
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && !listed.contains($0.bundleIdentifier!) && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }

    /// True when every app the profile covers is on the bypass list.
    private func isBypassed(_ profile: Profile) -> Bool {
        let apps = profile.match.apps
        return !apps.isEmpty && apps.allSatisfy { store.settings.general.bypassApps.contains($0) }
    }

    private func bypassBinding(_ profile: Profile) -> Binding<Bool> {
        Binding(
            get: { isBypassed(profile) },
            set: { [model] on in
                for app in profile.match.apps { model.setBypass(app, on) }
            }
        )
    }

    private func chooseBypassedApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let id = Bundle(url: url)?.bundleIdentifier else {
            Self.explain("This app can’t be bypassed", "The selected app has no bundle identifier, so Whisker can’t tell when it is in front.")
            return
        }
        guard id != Bundle.main.bundleIdentifier else {
            Self.explain("Whisker can’t bypass itself", "To stop Whisker changing your mouse, turn off Enabled in the menu bar menu, or Enable Whisker in General.")
            return
        }
        model.setBypass(id, true)
    }

    private static func explain(_ message: String, _ details: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = details
        alert.runModal()
    }

    private func subtitle(_ profile: Profile) -> String {
        let count = profile.mappings.count
        let parent = profile.inherits.flatMap { store.settings.profile(id: $0)?.name } ?? "nothing"
        let devices = profile.match.devices.contains(ProfileMatch.any) ? "" : " · one mouse"
        let bypassed = isBypassed(profile) ? " · bypassed" : ""
        return "\(profile.match.apps.joined(separator: ", ")) · \(count) \(count == 1 ? "mapping" : "mappings") · inherits \(parent)\(devices)\(bypassed)"
    }

    private func confirmDelete(_ profile: Profile) {
        let alert = NSAlert()
        alert.messageText = "Delete the \(profile.name) profile?"
        alert.informativeText = "Its button mappings, gestures, chords and scrolling overrides will be removed. Other profiles and application bypass settings will be kept."
        alert.addButton(withTitle: "Delete Profile")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.deleteProfile(profile.id)
    }
}

struct AppIcon: View {
    var bundleID: String?

    var body: some View {
        let image: NSImage = {
            if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return NSWorkspace.shared.icon(forFile: url.path)
            }
            return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
        }()
        Image(nsImage: image).resizable().frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }
}

// MARK: - Devices

struct DevicesPane: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var store: SettingsStore
    @ObservedObject var devices: DeviceMonitor
    @StateObject private var timingSheet = InputTimingSheetState()
    @StateObject private var discoverySheet = InputTimingSheetState()

    private var remembered: [(id: String, settings: DeviceSettings)] {
        let connected = Set(devices.devices.map(\.id))
        return store.settings.devices.filter { !connected.contains($0.key) }.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
    }

    var body: some View {
        let connected = devices.connectedDetails
        Form {
            Section("Connected") {
                if connected.isEmpty {
                    Text("No mouse is connected.").foregroundStyle(.secondary)
                }
                ForEach(connected) { details in
                    if let kind = details.excludedKind {
                        VStack(alignment: .leading, spacing: 6) {
                            LabeledContent(details.name) { Text(kind.listLabel).foregroundStyle(.secondary) }
                            DeviceDetailsDisclosure(details: details, onOpen: { devices.refreshControls() })
                        }
                    } else {
                        deviceRow(
                            details, name: details.name, onOpen: { devices.refreshControls() },
                            onTiming: { timingSheet.present(deviceID: details.id, name: details.name) },
                            onDiscovery: { discoverySheet.present(deviceID: details.id, name: details.name) }
                        )
                    }
                }
            }
            if !remembered.isEmpty {
                Section("Not Connected") {
                    ForEach(remembered, id: \.id) { entry in
                        deviceRow(
                            devices.rememberedDetails(id: entry.id, name: entry.settings.name),
                            name: entry.settings.name.isEmpty ? entry.id : entry.settings.name,
                            forget: { confirmForget(id: entry.id, name: entry.settings.name.isEmpty ? entry.id : entry.settings.name) }
                        )
                    }
                }
            }
            Section("Telling Mice Apart") {
                LabeledContent("Input Monitoring") { Text(devices.identification.title) }
                Text(devices.identification.explanation)
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                switch devices.identification {
                case .listening: EmptyView()
                case .notAllowed: Button("Allow Input Monitoring…") { devices.requestIdentification() }
                case .couldNotListen: Button("Try Again") { devices.requestIdentification() }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $timingSheet.isPresented, onDismiss: { model.inputTiming.sheetClosed() }) {
            InputTimingSheet(
                timing: model.inputTiming, deviceID: timingSheet.deviceID, deviceName: timingSheet.deviceName,
                onClose: { timingSheet.isPresented = false }
            )
        }
        .sheet(isPresented: $discoverySheet.isPresented, onDismiss: { model.extraButtonDiscovery.stop() }) {
            ExtraButtonDiscoverySheet(
                discovery: model.extraButtonDiscovery,
                settings: model.deviceBinding(discoverySheet.deviceID, name: discoverySheet.deviceName),
                deviceID: discoverySheet.deviceID, deviceName: discoverySheet.deviceName,
                requestPermission: { devices.requestIdentification() },
                onClose: { discoverySheet.isPresented = false }
            )
        }
    }

    /// `name` is what a new profile or first saved setting for the mouse is called; the row shows `details.name`.
    /// `onTiming` is only given for a connected mouse Whisker doesn't leave alone: it opens the opt-in Input Timing sheet.
    @ViewBuilder private func deviceRow(
        _ details: DeviceDetails, name: String, onOpen: @escaping () -> Void = {}, onTiming: (() -> Void)? = nil,
        onDiscovery: (() -> Void)? = nil, forget: (() -> Void)? = nil
    ) -> some View {
        let id = details.id
        let binding = model.deviceBinding(id, name: name)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(isOn: binding.enabled) {
                    VStack(alignment: .leading) {
                        Text(details.name)
                        Text(details.summaryText).font(.caption.monospaced()).foregroundStyle(.secondary)
                        if let battery = details.battery.inlineText(time: DeviceDetailsRows.time) {
                            Text(battery).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                let hasProfile = store.settings.deviceProfile(deviceID: id) != nil
                Button(hasProfile ? "Edit Buttons" : "Make Profile") {
                    if let existing = store.settings.deviceProfile(deviceID: id) {
                        model.selectedProfileID = existing.id
                    } else {
                        let profile = Profile.forDevice(id: id, name: name)
                        store.settings.profiles.append(profile)
                        model.selectedProfileID = profile.id
                    }
                    model.selectedPane = .buttons
                }
                .accessibilityLabel(hasProfile ? "Edit buttons for \(details.name)" : "Make a profile for \(details.name)")
                if let onTiming {
                    Button("Input Timing…", action: onTiming)
                        .help("Counts how often this mouse's reports reach Whisker over a short sample. A diagnostic, not a speed test.")
                        .accessibilityLabel("Input timing for \(details.name)")
                }
                if let forget {
                    Button(action: forget) { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Forget this mouse")
                        .accessibilityLabel("Forget \(details.name)")
                }
            }
            if binding.wrappedValue.enabled {
                if let onDiscovery {
                    Button("Extra Button Discovery…", action: onDiscovery)
                        .help("Lists the extra controls this mouse describes to macOS. A diagnostic only: it doesn't remap them.")
                        .accessibilityLabel("Extra button discovery for \(details.name)")
                }
                Toggle("Reverse vertical scrolling", isOn: binding.wheel.invertVertical)
                Toggle("Reverse horizontal scrolling", isOn: binding.wheel.invertHorizontal)
                ButtonSwapControls(store: store, devices: devices, id: id, name: name)
                ClickFilterControls(id: id, name: name, settings: binding.wrappedValue.clickDebounce)
            }
            DeviceDetailsDisclosure(details: details, onOpen: onOpen)
        }
    }

    /// Forgetting removes everything saved for the mouse, and the mappings that switch to its speed presets, so it
    /// asks first. The mouse's own profile is kept.
    private func confirmForget(id: String, name: String) {
        let presetMappings = store.settings.profiles.reduce(0) { count, profile in
            count + profile.mappings.filter { mapping in
                if case .pointerPreset(let target, _) = mapping.action { return target == id }
                return false
            }.count
        }
        let alert = NSAlert()
        alert.messageText = "Forget “\(name)”?"
        var details = "Everything Whisker saved for this mouse is removed, including its pointer speed, speed presets, orientation and scrolling settings."
        if store.settings.deviceProfile(deviceID: id) != nil { details += " Its profile is kept." }
        if presetMappings == 1 {
            details += " A button mapping that switches to one of its speed presets is removed too."
        } else if presetMappings > 1 {
            details += " \(presetMappings) button mappings that switch to its speed presets are removed too."
        }
        alert.informativeText = details
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.settings.forgetDevice(id: id)
    }
}

/// Advanced, off by default: drops a very short repeat click on the chosen buttons of one mouse.
struct ClickFilterControls: View {
    @EnvironmentObject var model: AppModel
    let id: String
    let name: String
    let settings: ClickDebounceSettings?

    private static let buttons: [(number: Int, title: String)] = [(0, "Left"), (1, "Right"), (2, "Middle")]

    private var buttons: [Int] { settings?.buttons ?? [] }
    private var interval: Double { settings?.interval ?? ClickDebounceSettings.defaultInterval }

    var body: some View {
        DisclosureGroup("Duplicate clicks (advanced)") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Ignores a click that follows another within a very short time. A fast, deliberate double-click can be ignored too, because timing alone can't tell them apart. This is separate from the double-click speed in System Settings, and it hasn't been verified on real faulty hardware.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(Self.buttons, id: \.number) { button in
                    Toggle("Filter the \(button.title.lowercased()) button", isOn: Binding(
                        get: { buttons.contains(button.number) },
                        set: { on in update(on ? (buttons + [button.number]) : buttons.filter { $0 != button.number }, interval) }
                    ))
                }
                if !buttons.isEmpty {
                    LabeledContent("Ignore repeats within") {
                        Stepper(
                            "\(Int((interval * 1000).rounded())) ms",
                            value: Binding(get: { interval }, set: { update(buttons, $0) }),
                            in: ClickDebounceSettings.intervalRange, step: 0.01
                        )
                    }
                    if buttons.contains(0) {
                        Text("The left button without a modifier key is only filtered while “Allow remapping the primary button” is on in General.")
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let deadline = model.clickFilterTrials[id] {
                        HStack {
                            Text("On trial: switches itself off \(deadline, style: .relative) from now unless you keep it.")
                                .font(.footnote).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Keep") { model.confirmClickFilter(device: id) }
                        }
                    }
                    Button("Turn Off Filter") { model.revertClickFilter(device: id) }
                        .accessibilityHint("Stops ignoring repeated clicks from \(name)")
                    ClickFilterTestControls(id: id, name: name, titles: Dictionary(uniqueKeysWithValues: Self.buttons.map { ($0.number, $0.title) }))
                }
            }
            .padding(.top, 4)
        }
    }

    private func update(_ buttons: [Int], _ interval: Double) {
        model.setClickFilter(device: id, name: name, buttons: buttons, interval: interval)
    }
}

/// The local test: counts what the filter does with this mouse's presses so its effect can be checked by hand.
/// Counts only, in memory, for as long as the test is on.
struct ClickFilterTestControls: View {
    @EnvironmentObject var model: AppModel
    let id: String
    let name: String
    let titles: [Int: String]

    private var test: ClickFilterTally? { model.clickFilterTest?.device == id ? model.clickFilterTest : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Count accepted and filtered clicks", isOn: Binding(
                get: { test != nil },
                set: { on in on ? model.startClickFilterTest(device: id) : model.stopClickFilterTest() }
            ))
            .accessibilityHint("Counts how many presses of \(name)'s filtered buttons get through and how many are ignored")
            Text("Only counts are kept, in memory and never saved or logged. They start again from zero when the filter settings change, and the test stops when the mouse disconnects, the Mac sleeps or you leave this page.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let test {
                Text("Click here to try it")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                ForEach(test.buttons.keys.sorted(), id: \.self) { button in
                    let counts = test[button] ?? ClickFilterTally.Counts()
                    LabeledContent("\(titles[button] ?? "Button \(button + 1)") button") {
                        Text("\(counts.accepted) accepted, \(counts.filtered) filtered").monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
                Button("Reset Counts") { model.resetClickFilterTest() }
                    .disabled(test.isEmpty)
                    .accessibilityHint("Sets the counts for \(name) back to zero")
            }
        }
        .onDisappear { if test != nil { model.stopClickFilterTest() } }
    }
}

// MARK: - About

struct AboutPane: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text(WhiskerInfo.name).font(.title)
            Text("Version \(AppInfo.version)").foregroundStyle(.secondary)
            Text("Make every button and wheel on your mouse do what you want, per app.")
                .multilineTextAlignment(.center)
            HStack(spacing: 16) {
                Link("Website", destination: WhiskerInfo.siteURL)
                Link("Source Code", destination: WhiskerInfo.repositoryURL)
            }
            Text("Free and open source under the MIT Licence.").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
