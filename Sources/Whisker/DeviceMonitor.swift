import Foundation
import IOKit.hid
import os
import WhiskerCore

/// A pointing device that is plugged in or paired right now.
typealias ConnectedDevice = PointingDevice

/// Watches mice come and go, and — when Input Monitoring is allowed — which one each click came from.
///
/// What the Devices pane explains (what a mouse reports, whether it sent input lately, whether Whisker is
/// listening) is read and published here on the main thread, apart from the event path: it never reaches
/// `onChange` or the attributor, and when it can't be read the pane just says so.
final class DeviceMonitor: ObservableObject, @unchecked Sendable {
    @Published private(set) var devices: [ConnectedDevice] = []
    /// Whether Whisker is listening for button and wheel reports. That is permission, not a promise about any one click.
    @Published private(set) var identification: IdentificationStatus = .notAllowed
    /// What each listed device reports it has, by device id.
    @Published private(set) var controls: [String: ControlsReport] = [:]
    /// Devices that sent a button or wheel report within `AttributionEvidence.window`.
    @Published private(set) var recentInput: Set<String> = []
    /// Best-effort battery state by device id. In memory only, and never reaches `onChange` or the event path.
    @Published private(set) var batteries: [String: BatteryState] = [:]
    /// Whether each listed device can form two-button chords, by device id. Only meaningful while listening.
    @Published private(set) var chordEligibility: [String: ChordEligibility] = [:]
    var onChange: (([ConnectedDevice]) -> Void)?

    var canIdentifyDevices: Bool { identification == .listening }

    private var manager: IOHIDManager?
    /// Only matched, never opened: keyboards are watched just to tell a keyboard's mouse-keys interface from a mouse.
    private var keyboardManager: IOHIDManager?
    private var interfaces: [IOHIDDevice: HIDInterfaceInfo] = [:]
    /// What each pointing interface reported, before it is combined per listed device.
    private var interfaceControls: [IOHIDDevice: ControlsReport] = [:]
    /// The listed device each pointing interface belongs to, for attributing input.
    private var deviceIDs: [IOHIDDevice: String] = [:]
    private var opened = false
    private let attributor = OSAllocatedUnfairLock(initialState: DeviceAttributor())
    /// Button presses and releases per physical connection, for two-button chords.
    private let chordAttributor = OSAllocatedUnfairLock(initialState: ChordAttributor())
    /// Main thread only. The chord token of each pointing interface: the lowest runtime id among the interfaces of
    /// its physical device, so a reconnection never gets an old token.
    private var chordTokens: [IOHIDDevice: UInt64] = [:]
    /// Movement reports arrive at the mouse's polling rate, so they are only kept while a mapping needs them.
    private let trackingMotion = OSAllocatedUnfairLock(initialState: false)
    /// Main thread only. One time per device, never saved or logged.
    private var evidence = AttributionEvidence()
    private var expiryTimer: Timer?
    private let hidAccess: HIDDeviceAccess
    private let batteryProvider: BatteryProvider
    /// The runtime id `hidAccess` gave each interface; never reused, so a late read can't reach a reconnected device.
    private var runtimeIDs: [IOHIDDevice: Int] = [:]
    private let inputMonitoringCheck: () -> Bool

    init(
        hidAccess: HIDDeviceAccess = IOKitHIDAccess(),
        inputMonitoringAllowed: @escaping () -> Bool = { DeviceMonitor.inputMonitoringAllowed }
    ) {
        self.hidAccess = hidAccess
        self.inputMonitoringCheck = inputMonitoringAllowed
        batteryProvider = BatteryProvider(
            access: hidAccess, clock: { DeviceMonitor.clock() },
            schedule: { delay, action in
                let timer = Timer(timeInterval: delay, repeats: false) { _ in action() }
                RunLoop.main.add(timer, forMode: .common)
                return { timer.invalidate() }
            }
        )
        batteryProvider.onChange = { [weak self] in self?.publishBatteries() }
    }

    /// Called from the event tap thread.
    func attribute(_ kind: DeviceAttributor.ReportKind, at time: TimeInterval) -> DeviceAttribution? {
        attributor.withLock { $0.attribute(kind: kind, at: time) }
    }

    /// Called from the event tap thread.
    func attributeMotion(at time: TimeInterval) -> DeviceAttribution? {
        attributor.withLock { $0.attributeMotion(at: time) }
    }

    /// Called from the event tap thread.
    func attributeChord(button: Int, down: Bool, at time: TimeInterval) -> ChordSource? {
        chordAttributor.withLock { $0.attribute(button: button, down: down, at: time) }
    }

    func setTrackingMotion(_ tracking: Bool) {
        trackingMotion.withLock { $0 = tracking }
    }

    /// Details for the connected devices, for the Devices pane.
    var connectedDetails: [DeviceDetails] {
        DeviceDetailsBuilder.details(for: devices, controls: controls, identification: identification, recentInput: recentInput, batteries: batteries)
    }

    /// Limited details for a mouse with saved settings that isn't connected.
    func rememberedDetails(id: String, name: String) -> DeviceDetails {
        DeviceDetailsBuilder.remembered(id: id, name: name, identification: identification)
    }

    /// Battery state as the Devices pane shows it, for each connected device.
    private func publishBatteries() {
        let states = BatteryStates.states(
            for: devices, tracker: batteryProvider.tracker, at: Self.clock(), inputMonitoringAllowed: inputMonitoringCheck()
        )
        if states != batteries { batteries = states }
    }

    /// Hands the battery provider the listed devices and the interfaces that belong to each. Reads nothing
    /// until Input Monitoring is allowed.
    private func syncBatteries(_ listed: [ConnectedDevice]) {
        var byDevice: [String: [Int]] = [:]
        for (device, id) in deviceIDs {
            if let runtimeID = runtimeIDs[device] { byDevice[id, default: []].append(runtimeID) }
        }
        batteryProvider.update(devices: listed, interfaces: byDevice, allowed: inputMonitoringCheck())
    }

    func start() {
        guard manager == nil else { return }
        manager = makeManager(usages: [kHIDUsage_GD_Mouse, kHIDUsage_GD_Pointer])
        keyboardManager = makeManager(usages: [kHIDUsage_GD_Keyboard, kHIDUsage_GD_Keypad])
        for manager in [manager, keyboardManager].compactMap({ $0 }) {
            for device in (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? [] {
                interfaces[device] = Self.info(for: device)
                runtimeIDs[device] = hidAccess.register(device)
            }
        }
        readControls()
        refresh()
        openIfAllowed()
    }

    private func makeManager(usages: [Int]) -> IOHIDManager {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matches = usages.map { [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: $0] }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<DeviceMonitor>.fromOpaque(context).takeUnretainedValue().added(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<DeviceMonitor>.fromOpaque(context).takeUnretainedValue().removed(device)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        return manager
    }

    /// Reading which device sent each click needs Input Monitoring. Whisker only asks when the user wants it.
    func requestIdentification() {
        if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        openIfAllowed()
    }

    /// Looks at Input Monitoring again without asking for it. Whoever answered the system prompt, or switched it on
    /// in System Settings, is in another app at the time, so nothing else tells Whisker. Does nothing once it is
    /// listening or before `start()`.
    func recheckIdentification() {
        guard manager != nil, !opened else { return }
        openIfAllowed()
    }

    private func openIfAllowed() {
        guard let manager else { return }
        let granted = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        guard !opened, granted else {
            let status = IdentificationStatus(accessGranted: granted, listening: opened)
            if identification != status { identification = status }
            return
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(manager, { context, _, sender, value in
            guard let context, let sender else { return }
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            Unmanaged<DeviceMonitor>.fromOpaque(context).takeUnretainedValue().input(value, from: device)
        }, context)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        opened = result == kIOReturnSuccess
        let status = IdentificationStatus(accessGranted: true, listening: opened)
        // A retry that fails the same way again has nothing new to say.
        if identification != status {
            identification = status
            Log.devices.info("Device identification \(self.opened ? "on" : "unavailable", privacy: .public)")
        }
        // macOS may only describe a device's controls once the manager has opened it.
        if opened { refreshControls() }
        publishBatteries()
    }

    private func added(_ device: IOHIDDevice) {
        guard interfaces[device] == nil else { return }
        let info = Self.info(for: device)
        interfaces[device] = info
        runtimeIDs[device] = hidAccess.register(device)
        if info.isPointing { interfaceControls[device] = Self.report(for: device, allowed: Self.inputMonitoringAllowed) }
        refresh()
    }

    private func removed(_ device: IOHIDDevice) {
        guard interfaces.removeValue(forKey: device) != nil else { return }
        interfaceControls[device] = nil
        refresh()
        if let runtimeID = runtimeIDs.removeValue(forKey: device) { hidAccess.forget(runtimeID: runtimeID) }
    }

    /// Reads what every pointing interface reports again, for when the answer may have changed: Input
    /// Monitoring was allowed, or someone opened a device's details. Opens nothing and asks for no permission.
    func refreshControls() {
        readControls()
        publishControls()
        syncBatteries(devices)
        for id in devices.map(\.id) { batteryProvider.refresh(deviceID: id) }
    }

    private func readControls() {
        let allowed = Self.inputMonitoringAllowed
        for (device, info) in interfaces where info.isPointing {
            interfaceControls[device] = Self.report(for: device, allowed: allowed)
        }
    }

    private func publishControls() {
        var reports: [String: [ControlsReport]] = [:]
        for (device, id) in deviceIDs {
            reports[id, default: []].append(interfaceControls[device] ?? .unavailable(.notProvided))
        }
        let combined = reports.mapValues(ControlsReport.combine)
        if combined != controls { controls = combined }
    }

    static var inputMonitoringAllowed: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    /// Whisker doesn't ask macOS to describe a device until Input Monitoring is allowed: it has to be the user
    /// who chooses to turn that on, and asking about an undetermined permission could prompt for it.
    private static func report(for device: IOHIDDevice, allowed: Bool) -> ControlsReport {
        allowed ? controls(for: device) : .unavailable(.inputMonitoringOff)
    }

    /// The elements an interface says it has. macOS hands back nothing for a device it won't describe, which is
    /// read as "unavailable" and never as "no buttons".
    static func controls(for device: IOHIDDevice) -> ControlsReport {
        let elements = IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement]
        return ControlsReport.read(elements?.map {
            HIDElementInfo(
                kind: HIDElementKind(ioKitType: Int(IOHIDElementGetType($0).rawValue)),
                usagePage: Int(IOHIDElementGetUsagePage($0)),
                usage: Int(IOHIDElementGetUsage($0))
            )
        })
    }

    static func info(for device: IOHIDDevice) -> HIDInterfaceInfo {
        func property<T>(_ key: String) -> T? { IOHIDDeviceGetProperty(device, key as CFString) as? T }
        var interfaceNumber: Int?
        let service = IOHIDDeviceGetService(device)
        if service != IO_OBJECT_NULL {
            interfaceNumber = IORegistryEntrySearchCFProperty(
                service, kIOServicePlane, "bInterfaceNumber" as CFString, kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            ) as? Int
        }
        return HIDInterfaceInfo(
            vendorID: property(kIOHIDVendorIDKey) ?? 0,
            productID: property(kIOHIDProductIDKey) ?? 0,
            serial: property(kIOHIDSerialNumberKey),
            product: property(kIOHIDProductKey),
            transport: property(kIOHIDTransportKey),
            locationID: property(kIOHIDLocationIDKey),
            interfaceNumber: interfaceNumber,
            primaryUsagePage: property(kIOHIDPrimaryUsagePageKey) ?? 0,
            primaryUsage: property(kIOHIDPrimaryUsageKey) ?? 0
        )
    }

    private func refresh() {
        let listed = PointingDeviceClassifier.pointingDevices(from: Array(interfaces.values))
        var owner: [String: String] = [:]
        for device in listed {
            for key in device.physicalKeys { owner[key] = device.id }
        }
        deviceIDs = interfaces.compactMapValues { $0.isPointing ? owner[$0.physicalKey] : nil }
        syncChordConnections(listed)
        publishControls()
        pruneEvidence(keeping: Set(listed.map(\.id)))
        guard listed != devices else {
            syncBatteries(listed)
            return
        }
        let before = Set(devices.map(\.id)), after = Set(listed.map(\.id))
        for device in listed where !before.contains(device.id) {
            Log.devices.info("Connected \(device.name, privacy: .public) [\(Log.deviceLabel(device.id), privacy: .public)]\(device.isExcluded ? " (left alone)" : "", privacy: .public)")
        }
        for id in before.subtracting(after) {
            Log.devices.info("Disconnected [\(Log.deviceLabel(id), privacy: .public)]")
        }
        devices = listed
        syncBatteries(listed)
        changed()
    }

    /// Tells chord attribution which connections exist, and publishes which devices can form chords.
    private func syncChordConnections(_ listed: [ConnectedDevice]) {
        let excluded = Set(listed.filter(\.isExcluded).map(\.id))
        var lowest: [String: Int] = [:]
        for device in deviceIDs.keys {
            guard let key = interfaces[device]?.physicalKey, let runtimeID = runtimeIDs[device] else { continue }
            lowest[key] = min(lowest[key] ?? runtimeID, runtimeID)
        }
        var tokens: [IOHIDDevice: UInt64] = [:]
        var infos: [UInt64: ChordConnectionInfo] = [:]
        for (device, id) in deviceIDs {
            guard let info = interfaces[device], let runtimeID = lowest[info.physicalKey] else { continue }
            let token = UInt64(bitPattern: Int64(runtimeID))
            tokens[device] = token
            if infos[token] == nil {
                infos[token] = ChordConnectionInfo(
                    token: token, deviceID: id, vendorID: info.vendorID, productID: info.productID,
                    transport: info.transport, locationID: info.locationID, excluded: excluded.contains(id)
                )
            }
        }
        chordTokens = tokens
        let all = infos.values.sorted { $0.token < $1.token }
        chordAttributor.withLock { $0.update(connections: all) }
        let eligibility = ChordConnectionPolicy.eligibility(byDevice: all)
        if eligibility != chordEligibility { chordEligibility = eligibility }
    }

    private func changed() {
        let usable = devices.filter { !$0.isExcluded }.map(\.id)
        let excluded = Set(devices.filter(\.isExcluded).map(\.id))
        attributor.withLock {
            $0.connected = usable
            $0.excluded = excluded
        }
        onChange?(devices)
    }

    private func input(_ value: IOHIDValue, from device: IOHIDDevice) {
        let reported = IOHIDValueGetElement(value)
        if let runtimeID = runtimeIDs[device], BatteryDiscovery.isBatteryUsage(page: Int(IOHIDElementGetUsagePage(reported)), usage: Int(IOHIDElementGetUsage(reported))) {
            batteryProvider.notified(runtimeID: runtimeID)
            return
        }
        let element = IOHIDValueGetElement(value)
        let page = Int(IOHIDElementGetUsagePage(element))
        let usage = Int(IOHIDElementGetUsage(element))
        // Chords need releases as well as presses, so these are recorded before releases are dropped below.
        if page == kHIDPage_Button, (1...32).contains(usage), let token = chordTokens[device] {
            let down = IOHIDValueGetIntegerValue(value) != 0
            let now = ProcessInfo.processInfo.systemUptime
            chordAttributor.withLock { $0.record(token: token, button: usage - 1, down: down, at: now) }
        }
        guard let id = deviceIDs[device], IOHIDValueGetIntegerValue(value) != 0 else { return }
        let kind: DeviceAttributor.ReportKind
        switch (page, usage) {
        case (kHIDPage_GenericDesktop, kHIDUsage_GD_X), (kHIDPage_GenericDesktop, kHIDUsage_GD_Y):
            guard trackingMotion.withLock({ $0 }) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            attributor.withLock { $0.recordMotion(deviceID: id, at: now) }
            return
        case (kHIDPage_Button, 1...32): kind = .button(usage - 1)
        case (kHIDPage_GenericDesktop, kHIDUsage_GD_Wheel), (kHIDPage_Consumer, kHIDUsage_Csmr_ACPan): kind = .wheel
        default: return
        }
        let now = ProcessInfo.processInfo.systemUptime
        attributor.withLock { $0.record(deviceID: id, kind: kind, at: now) }
        recordInput(from: id, at: Self.clock())
    }

    /// Keeps counting while the Mac sleeps, so input from before a sleep isn't still recent on waking.
    static func clock() -> TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }

    /// Notes that a device sent a button or wheel report. The pane only hears about it when the device becomes
    /// recent, so a busy mouse costs one timestamp update here and nothing more.
    func recordInput(from id: String, at now: TimeInterval) {
        guard evidence.record(deviceID: id, at: now) else { return }
        publishRecent(at: now)
    }

    /// Publishes which devices are recent as of `now`, if that changed, and waits for the next one to go stale.
    func publishRecent(at now: TimeInterval) {
        let recent = evidence.recent(at: now)
        if recent != recentInput { recentInput = recent }
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard let due = evidence.nextExpiry(at: now) else { return }
        let timer = Timer(timeInterval: due - now + 0.1, repeats: false) { [weak self] _ in
            self?.publishRecent(at: Self.clock())
        }
        RunLoop.main.add(timer, forMode: .common)
        expiryTimer = timer
    }

    /// Forgets devices that are gone, so one that comes back has to send input again before it counts.
    func pruneEvidence(keeping connected: Set<String>, at now: TimeInterval = DeviceMonitor.clock()) {
        guard !evidence.isEmpty else { return }
        evidence.prune(keeping: connected, at: now)
        publishRecent(at: now)
    }
}

/// One mouse or pointer interface of a listed device, as input timing sees it.
struct InputTimingInterface: Equatable {
    /// The id `HIDDeviceAccess` knows the interface by; never reused for another connection.
    var runtimeID: Int
    /// The USB interface number, when macOS reports one, to tell one interface from another on the sheet.
    var interfaceNumber: Int?
}

/// What input timing needs to know about connected devices, kept apart from `DeviceMonitor` so tests can
/// supply their own.
protocol InputTimingSource: AnyObject {
    var devices: [ConnectedDevice] { get }
    /// The pointing interfaces that belong to the listed device `id`, in a stable order. A keyboard interface
    /// (a gaming mouse's macro keys, say) is never among them.
    func pointingInterfaces(ofDevice id: String) -> [InputTimingInterface]
}

extension DeviceMonitor: InputTimingSource {
    func pointingInterfaces(ofDevice id: String) -> [InputTimingInterface] {
        deviceIDs.compactMap { device, owner in
            guard owner == id, let runtimeID = runtimeIDs[device] else { return nil }
            return InputTimingInterface(runtimeID: runtimeID, interfaceNumber: interfaces[device]?.interfaceNumber)
        }
        .sorted { $0.runtimeID < $1.runtimeID }
    }
}

protocol ExtraButtonSource: InputTimingSource {
    /// Existing enumeration metadata only: this must never open the keyboard manager.
    func discoveryMetadata(ofDevice id: String) -> [HIDInterfaceInfo]
}

extension DeviceMonitor: ExtraButtonSource {
    func discoveryMetadata(ofDevice id: String) -> [HIDInterfaceInfo] {
        guard let device = devices.first(where: { $0.id == id }) else { return [] }
        return interfaces.values.filter { device.physicalKeys.contains($0.physicalKey) }
    }
}
