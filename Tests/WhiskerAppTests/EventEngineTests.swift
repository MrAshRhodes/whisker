import CoreGraphics
import Foundation
import Testing
import WhiskerCore
@testable import Whisker

@Suite("Event engine")
struct EventEngineTests {
    /// Records what the engine asks for. A gate can hold a `.down` inside `perform` to widen race windows.
    final class Recorder: ActionPerforming, @unchecked Sendable {
        struct Call: Equatable {
            var action: Action
            var phase: ActionPhase
            var clickState: Int64
        }

        private let lock = NSLock()
        private var _calls: [Call] = []
        private var _releases = 0
        private var _sequenceCancellations: [SequenceStop] = []
        var gate: DispatchSemaphore?
        let enteredDown = DispatchSemaphore(value: 0)

        var calls: [Call] { lock.withLock { _calls } }
        var releases: Int { lock.withLock { _releases } }
        var sequenceCancellations: [SequenceStop] { lock.withLock { _sequenceCancellations } }

        func perform(_ action: Action, phase: ActionPhase, at location: CGPoint, flags: CGEventFlags, clickState: Int64) {
            if phase == .down, let gate {
                enteredDown.signal()
                _ = gate.wait(timeout: .now() + 2)
            }
            lock.withLock { _calls.append(Call(action: action, phase: phase, clickState: clickState)) }
        }

        func cancelPendingClicks() {}
        func cancelSequence(_ reason: SequenceStop) { lock.withLock { _sequenceCancellations.append(reason) } }

        func releaseAll() {
            lock.withLock { _releases += 1 }
        }

        private var _scrolls: [ScrollPixels] = []
        private var _anchors: [CGPoint] = []
        var scrolls: [ScrollPixels] { lock.withLock { _scrolls } }
        var anchors: [CGPoint] { lock.withLock { _anchors } }

        func holdScroll(_ pixels: ScrollPixels, anchor: CGPoint) {
            lock.withLock {
                _scrolls.append(pixels)
                _anchors.append(anchor)
            }
        }

        struct Smooth: Equatable {
            var vertical: Double
            var horizontal: Double
            var context: SmoothingContext
            var duration: Int
        }

        private var _smooth: [Smooth] = []
        private var _smoothCancels = 0
        private var _accepting = true
        var smooth: [Smooth] { lock.withLock { _smooth } }
        var smoothCancels: Int { lock.withLock { _smoothCancels } }
        var acceptsSmoothing: Bool {
            get { lock.withLock { _accepting } }
            set { lock.withLock { _accepting = newValue } }
        }

        func smoothScroll(vertical: Double, horizontal: Double, context: SmoothingContext, durationMilliseconds: Int) -> Bool {
            lock.withLock {
                guard _accepting else { return false }
                _smooth.append(Smooth(vertical: vertical, horizontal: horizontal, context: context, duration: durationMilliseconds))
                return true
            }
        }

        func cancelSmoothScroll() {
            lock.withLock { _smoothCancels += 1 }
        }
    }

    static let remap = Action.click(button: 0, modifiers: [])

    static func makeEngine(_ recorder: Recorder) -> EventEngine {
        var settings = WhiskerSettings()
        settings.profiles[0].mappings = [Mapping(trigger: .button(3), action: remap)]
        let engine = EventEngine(synthesizer: recorder, attribute: { _, _ in nil }, frontmostApp: { nil })
        engine.update(settings)
        return engine
    }

    static func button3(down: Bool, clickState: Int64 = 1) -> CGEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: down ? .otherMouseDown : .otherMouseUp, mouseCursorPosition: .zero, mouseButton: .center)!
        event.setIntegerValueField(.mouseEventButtonNumber, value: 3)
        event.setIntegerValueField(.mouseEventClickState, value: clickState)
        return event
    }

    @Test func settingsFrontAppAndActivationChangesCallOffASequence() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder)
        #expect(recorder.sequenceCancellations == [.lifecycle])

        engine.frontmostAppChanged()
        engine.applicationActivated()
        #expect(recorder.sequenceCancellations == [.lifecycle, .applicationChanged, .applicationChanged])

        var disabled = WhiskerSettings()
        disabled.general.enabled = false
        engine.update(disabled)
        #expect(recorder.releases == 1)
    }

    @Test func cleanupWaitsForAPressThatIsBeingPosted() {
        let recorder = Recorder()
        let gate = DispatchSemaphore(value: 0)
        recorder.gate = gate
        let engine = Self.makeEngine(recorder)

        let tap = Thread { _ = engine.handle(.otherMouseDown, Self.button3(down: true)) }
        tap.start()
        #expect(recorder.enteredDown.wait(timeout: .now() + 2) == .success)
        let cleanup = Thread { engine.releaseAll() }
        cleanup.start()
        Thread.sleep(forTimeInterval: 0.15)
        gate.signal()
        for _ in 0..<100 where recorder.calls.count < 2 {
            Thread.sleep(forTimeInterval: 0.02)
        }

        #expect(recorder.calls.map(\.phase) == [.down, .up])
    }

    // MARK: Hold to scroll

    final class Motion: @unchecked Sendable {
        private let lock = NSLock()
        private var _device: DeviceAttribution? = DeviceAttribution(id: "046d:c52b", exact: true)
        private var _reads = 0
        var device: DeviceAttribution? {
            get { lock.withLock { _device } }
            set { lock.withLock { _device = newValue } }
        }
        var reads: Int { lock.withLock { _reads } }
        func read() -> DeviceAttribution? { lock.withLock { _reads += 1; return _device } }
    }

    static let ball = DeviceAttribution(id: "046d:c52b", exact: true)
    static let anchor = CGPoint(x: 200, y: 150)

    static func makeHoldEngine(_ recorder: Recorder, _ motion: Motion, hold: HoldScroll = HoldScroll(axes: .free)) -> EventEngine {
        var settings = WhiskerSettings()
        settings.profiles[0].mappings = [Mapping(trigger: .button(3), action: .holdToScroll(hold))]
        let engine = EventEngine(
            synthesizer: recorder, attribute: { _, _ in ball }, frontmostApp: { "com.example.app" },
            attributeMotion: { _ in motion.read() }
        )
        engine.update(settings)
        return engine
    }

    static func holdPress() -> CGEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown, mouseCursorPosition: anchor, mouseButton: .center)!
        event.setIntegerValueField(.mouseEventButtonNumber, value: 3)
        return event
    }

    static func holdDrag(_ dx: Int, _ dy: Int) -> CGEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDragged, mouseCursorPosition: CGPoint(x: anchor.x + Double(dx), y: anchor.y + Double(dy)), mouseButton: .center)!
        event.setIntegerValueField(.mouseEventButtonNumber, value: 3)
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        return event
    }

    @Test func holdToScrollSwallowsMovementAndScrollsUntilRelease() {
        let recorder = Recorder()
        let engine = Self.makeHoldEngine(recorder, Motion())
        #expect(engine.handle(.otherMouseDown, Self.holdPress()) == nil)
        #expect(engine.handle(.otherMouseDragged, Self.holdDrag(2, 6)) == nil)
        #expect(engine.handle(.otherMouseDragged, Self.holdDrag(-1, -3)) == nil)
        #expect(recorder.scrolls == [ScrollPixels(vertical: 6, horizontal: 2), ScrollPixels(vertical: -3, horizontal: -1)])
        #expect(recorder.anchors == [Self.anchor, Self.anchor])
        #expect(recorder.calls.isEmpty)
        #expect(engine.handle(.otherMouseUp, EventEngineTests.button3(down: false)) == nil)

        // Released: movement is nobody's business again.
        let move = Self.holdDrag(2, 6)
        #expect(engine.handle(.otherMouseDragged, move) != nil)
        #expect(recorder.scrolls.count == 2)
    }

    @Test func movementOfAnotherMouseNeverScrolls() {
        let recorder = Recorder()
        let motion = Motion()
        let engine = Self.makeHoldEngine(recorder, motion)
        _ = engine.handle(.otherMouseDown, Self.holdPress())
        motion.device = DeviceAttribution(id: "1234:5678", exact: true)
        let drag = Self.holdDrag(2, 6)
        #expect(engine.handle(.otherMouseDragged, drag) != nil)
        #expect(drag.type == .mouseMoved)
        motion.device = nil
        #expect(engine.handle(.otherMouseDragged, Self.holdDrag(2, 6)) != nil)
        #expect(recorder.scrolls.isEmpty)
    }

    @Test func movementIsOnlyReadWhileAHoldIsActive() {
        let recorder = Recorder()
        let motion = Motion()
        let engine = Self.makeHoldEngine(recorder, motion)
        #expect(engine.handle(.otherMouseDragged, Self.holdDrag(2, 6)) != nil)
        #expect(motion.reads == 0)
        _ = engine.handle(.otherMouseDown, Self.holdPress())
        _ = engine.handle(.otherMouseDragged, Self.holdDrag(2, 6))
        #expect(motion.reads == 1)
        _ = engine.handle(.otherMouseUp, EventEngineTests.button3(down: false))
        _ = engine.handle(.otherMouseDragged, Self.holdDrag(2, 6))
        #expect(motion.reads == 1)
    }

    @Test func appChangeDeviceLossDisableAndCaptureEndTheHold() {
        func startsHolding(_ end: (EventEngine) -> Void) -> Bool {
            let recorder = Recorder()
            let engine = Self.makeHoldEngine(recorder, Motion())
            _ = engine.handle(.otherMouseDown, Self.holdPress())
            end(engine)
            let drag = Self.holdDrag(2, 6)
            let passed = engine.handle(.otherMouseDragged, drag) != nil
            return !passed && recorder.scrolls.isEmpty == false
        }
        #expect(startsHolding { _ in })
        #expect(!startsHolding { $0.devicesChanged(connected: []) })
        #expect(startsHolding { $0.devicesChanged(connected: [Self.ball.id]) })
        #expect(!startsHolding { $0.setCapturing(true) })
        #expect(!startsHolding { $0.releaseAll() })
        #expect(!startsHolding { $0.stop() })
        #expect(!startsHolding { engine in
            var off = WhiskerSettings()
            off.general.enabled = false
            engine.update(off)
        })
        #expect(!startsHolding { engine in engine.update(WhiskerSettings()) })
    }

    @Test func holdStatusIsReportedOffTheTapThread() async {
        let recorder = Recorder()
        let motion = Motion()
        motion.device = nil
        let engine = Self.makeHoldEngine(recorder, motion)
        let statuses = NSLock()
        nonisolated(unsafe) var seen: [HoldScrollStatus] = []
        engine.onHoldStatus = { status in statuses.withLock { seen.append(status) } }
        _ = engine.handle(.otherMouseDown, Self.holdPress())
        for _ in 0..<3 { _ = engine.handle(.otherMouseDragged, Self.holdDrag(1, 1)) }
        for _ in 0..<100 where statuses.withLock({ seen.last }) != .fellBack(.attributionLost) {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(statuses.withLock { seen } == [.scrolling, .fellBack(.attributionLost)])
    }

    // MARK: Button gestures

    static let gestureTap = Action.media(.playPause)
    static let gestureLeft = Action.navigate(.back)
    static let gestures = ButtonGestures(
        up: .missionControl(.missionControl), down: .missionControl(.showDesktop),
        left: gestureLeft, right: .navigate(.forward), tap: gestureTap, threshold: 60
    )
    static let elsewhere = DeviceAttribution(id: "1234:5678", exact: true)
    static let gestureApp = "com.example.app"

    static func makeGestureEngine(_ recorder: Recorder, _ motion: Motion, front: EventEngineBypassTests.FrontApp? = nil) -> EventEngine {
        var settings = WhiskerSettings()
        settings.profiles[0].mappings = [Mapping(trigger: .button(3), action: .passthrough, gestures: gestures)]
        let engine = EventEngine(
            synthesizer: recorder, attribute: { _, _ in ball }, frontmostApp: { front?.bundleID ?? gestureApp },
            attributeMotion: { _ in motion.read() }
        )
        engine.update(settings)
        return engine
    }

    static func release() -> CGEvent { EventEngineTests.button3(down: false) }

    @Test func aGestureButtonIsSwallowedMovesThePointerAndPerformsItsDirectionOnceOnRelease() {
        let recorder = Recorder()
        let engine = Self.makeGestureEngine(recorder, Motion())
        #expect(engine.handle(.otherMouseDown, Self.holdPress()) == nil)
        // The pointer keeps moving, the app sees no drag, and what is picked can't change any more.
        for (dx, dy) in [(-30, 2), (-40, 1), (0, 90)] {
            let drag = Self.holdDrag(dx, dy)
            #expect(engine.handle(.otherMouseDragged, drag) != nil)
            #expect(drag.type == .mouseMoved)
        }
        let primary = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: Self.anchor, mouseButton: .left)!
        #expect(engine.handle(.leftMouseDown, primary) != nil)
        #expect(recorder.calls.isEmpty)

        #expect(engine.handle(.otherMouseUp, Self.release()) == nil)
        #expect(recorder.calls == [.init(action: Self.gestureLeft, phase: .once, clickState: 1)])

        // Over: its movement is nobody's business again and nothing runs twice.
        let drag = Self.holdDrag(-90, 0)
        #expect(engine.handle(.otherMouseDragged, drag) != nil)
        #expect(drag.type == .otherMouseDragged)
        #expect(recorder.calls.count == 1)
    }

    @Test func aTapRunsOnReleaseAndMovementThatIsNotThePressingMiceNeverPicksADirection() {
        let recorder = Recorder()
        let motion = Motion()
        let engine = Self.makeGestureEngine(recorder, motion)
        _ = engine.handle(.otherMouseDown, Self.holdPress())
        _ = engine.handle(.otherMouseDragged, Self.holdDrag(3, -2))
        _ = engine.handle(.otherMouseUp, Self.release())
        #expect(recorder.calls.map(\.action) == [Self.gestureTap])

        // The pointer is going a long way, but another mouse is moving it.
        motion.device = Self.elsewhere
        _ = engine.handle(.otherMouseDown, Self.holdPress())
        #expect(engine.handle(.otherMouseDragged, Self.holdDrag(-200, 0)) != nil)
        _ = engine.handle(.otherMouseUp, Self.release())
        #expect(recorder.calls.map(\.action) == [Self.gestureTap, Self.gestureTap])

        // Movement nobody can be blamed for keeps coming: the attempt is called off rather than guessed at.
        motion.device = nil
        _ = engine.handle(.otherMouseDown, Self.holdPress())
        for _ in 0..<3 { _ = engine.handle(.otherMouseDragged, Self.holdDrag(-200, 0)) }
        _ = engine.handle(.otherMouseUp, Self.release())
        #expect(recorder.calls.count == 2)
    }

    @Test func movementIsOnlyReadWhileAGestureIsStillOpen() {
        let recorder = Recorder()
        let motion = Motion()
        let engine = Self.makeGestureEngine(recorder, motion)
        #expect(engine.handle(.otherMouseDragged, Self.holdDrag(5, 5)) != nil)
        #expect(motion.reads == 0)
        _ = engine.handle(.otherMouseDown, Self.holdPress())
        _ = engine.handle(.otherMouseDragged, Self.holdDrag(10, 0))
        #expect(motion.reads == 1)
        _ = engine.handle(.otherMouseDragged, Self.holdDrag(70, 0))
        #expect(motion.reads == 2)
        // A direction is picked: nothing is read any more, and neither is it once the button is up.
        _ = engine.handle(.otherMouseDragged, Self.holdDrag(70, 0))
        _ = engine.handle(.otherMouseUp, Self.release())
        _ = engine.handle(.otherMouseDragged, Self.holdDrag(70, 0))
        #expect(motion.reads == 2)
    }

    @Test func appChangesDeviceLossSettingsAndCaptureCallOffTheGesture() {
        func performs(_ end: (EventEngine, EventEngineBypassTests.FrontApp) -> Void) -> Bool {
            let recorder = Recorder()
            let front = EventEngineBypassTests.FrontApp()
            front.activate(Self.gestureApp)
            let engine = Self.makeGestureEngine(recorder, Motion(), front: front)
            _ = engine.handle(.otherMouseDown, Self.holdPress())
            _ = engine.handle(.otherMouseDragged, Self.holdDrag(-80, 0))
            end(engine, front)
            _ = engine.handle(.otherMouseDragged, Self.holdDrag(-80, 0))
            _ = engine.handle(.otherMouseUp, Self.release())
            return recorder.calls == [.init(action: Self.gestureLeft, phase: .once, clickState: 1)]
        }
        #expect(performs { _, _ in })
        #expect(performs { engine, _ in engine.devicesChanged(connected: [Self.ball.id]) })
        // Leaving the app and coming back is still a change of app.
        #expect(!performs { engine, front in
            front.activate("com.example.other")
            engine.frontmostAppChanged()
            front.activate(Self.gestureApp)
            engine.frontmostAppChanged()
        })
        #expect(!performs { engine, _ in engine.devicesChanged(connected: []) })
        #expect(!performs { engine, _ in engine.setCapturing(true) })
        #expect(!performs { engine, _ in engine.releaseAll() })
        #expect(!performs { engine, _ in engine.stop() })
        #expect(!performs { engine, _ in
            var off = WhiskerSettings()
            off.general.enabled = false
            engine.update(off)
        })
        #expect(!performs { engine, _ in engine.update(WhiskerSettings()) })
    }

    @Test func stoppedEngineLetsPressesThrough() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder)
        engine.stop()

        #expect(engine.handle(.otherMouseDown, Self.button3(down: true)) != nil)
        #expect(recorder.calls.isEmpty)
    }

    @Test func pausedTapReleasesHeldButtonsAndRepeats() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder)
        #expect(engine.handle(.otherMouseDown, Self.button3(down: true)) == nil)

        let releasesBefore = recorder.releases
        let notice = CGEvent(source: nil)!
        _ = engine.handle(.tapDisabledByTimeout, notice)

        #expect(recorder.calls.map(\.phase) == [.down, .up])
        #expect(recorder.releases == releasesBefore + 1)
        // The real release afterwards isn't turned into a second synthetic one.
        #expect(engine.handle(.otherMouseUp, Self.button3(down: false)) != nil)
        #expect(recorder.calls.count == 2)
    }

    @Test func remappedClicksKeepTheClickCount() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder)
        _ = engine.handle(.otherMouseDown, Self.button3(down: true, clickState: 2))
        _ = engine.handle(.otherMouseUp, Self.button3(down: false, clickState: 2))

        #expect(recorder.calls == [
            .init(action: Self.remap, phase: .down, clickState: 2),
            .init(action: Self.remap, phase: .up, clickState: 2),
        ])
    }
}

@Suite("Event engine application bypass")
struct EventEngineBypassTests {
    typealias Recorder = EventEngineTests.Recorder

    /// The app in front, switched the way the front-app monitor switches it.
    final class FrontApp: @unchecked Sendable {
        private let lock = NSLock()
        private var app = FrontmostApp()

        var bundleID: String? { lock.withLock { app.bundleID } }
        func activate(_ bundleID: String?) { lock.withLock { app.activated(bundleID) } }
    }

    static let game = "com.example.game"
    static let notes = "com.example.notes"
    static let mouse = DeviceAttribution(id: "046d:c52b", exact: true)

    static func settings(
        action: Action = EventEngineTests.remap,
        bypassing: [String] = [game],
        enabled: Bool = true,
        invertWheel: Bool = false
    ) -> WhiskerSettings {
        var settings = WhiskerSettings()
        settings.general.enabled = enabled
        settings.general.bypassApps = bypassing
        settings.profiles[0].mappings = [Mapping(trigger: .button(3), action: action)]
        if invertWheel { settings.devices[mouse.id] = DeviceSettings(wheel: WheelSettings(invertVertical: true)) }
        return settings
    }

    /// Starting while a listed app is in front stands aside once, so tests count releases relative to this.
    static func makeEngine(_ recorder: Recorder, front: FrontApp, _ settings: WhiskerSettings = settings()) -> EventEngine {
        let engine = EventEngine(synthesizer: recorder, attribute: { _, _ in mouse }, frontmostApp: { front.bundleID })
        engine.update(settings)
        return engine
    }

    static func press() -> CGEvent { EventEngineTests.button3(down: true) }
    static func release() -> CGEvent { EventEngineTests.button3(down: false) }

    static func drag() -> CGEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDragged, mouseCursorPosition: .zero, mouseButton: .center)!
        event.setIntegerValueField(.mouseEventButtonNumber, value: 3)
        return event
    }

    static func wheelNotch() -> CGEvent {
        CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0)!
    }

    @Test func standingAsideEndsWhatWasHeldOnce() {
        let recorder = Recorder()
        let front = FrontApp()
        front.activate(Self.notes)
        let engine = Self.makeEngine(recorder, front: front)
        #expect(engine.handle(.otherMouseDown, Self.press()) == nil)

        front.activate(Self.game)
        engine.frontmostAppChanged()
        engine.frontmostAppChanged()
        #expect(recorder.calls.map(\.phase) == [.down, .up])

        // The button is still down: it keeps moving the pointer, but the app sees no drag and no release.
        let drag = Self.drag()
        #expect(engine.handle(.otherMouseDragged, drag) != nil)
        #expect(drag.type == .mouseMoved)
        #expect(engine.handle(.otherMouseUp, Self.release()) == nil)
        // The next press and release are the app's own.
        #expect(engine.handle(.otherMouseDown, Self.press()) != nil)
        #expect(engine.handle(.otherMouseUp, Self.release()) != nil)
        #expect(recorder.calls.map(\.phase) == [.down, .up])
    }

    @Test func aRepeatingShortcutStopsWhenWhiskerStandsAside() {
        let recorder = Recorder()
        let front = FrontApp()
        front.activate(Self.notes)
        let repeating = Action.shortcut(KeyShortcut(keyCode: 0x7C), repeatWhileHeld: true)
        let engine = Self.makeEngine(recorder, front: front, Self.settings(action: repeating))
        #expect(engine.handle(.otherMouseDown, Self.press()) == nil)
        let releasesBefore = recorder.releases

        front.activate(Self.game)
        engine.frontmostAppChanged()

        #expect(recorder.calls == [
            .init(action: repeating, phase: .down, clickState: 1),
            .init(action: repeating, phase: .up, clickState: 1),
        ])
        #expect(recorder.releases == releasesBefore + 1)
        #expect(engine.handle(.otherMouseUp, Self.release()) == nil)
        engine.frontmostAppChanged()
        #expect(recorder.calls.count == 2)
        #expect(recorder.releases == releasesBefore + 1)
    }

    @Test func leavingABypassedAppNeedsNoCleanUp() {
        let recorder = Recorder()
        let front = FrontApp()
        front.activate(Self.game)
        let engine = Self.makeEngine(recorder, front: front)
        #expect(engine.handle(.otherMouseDown, Self.press()) != nil)
        #expect(engine.handle(.otherMouseUp, Self.release()) != nil)
        let releasesBefore = recorder.releases

        front.activate(Self.notes)
        engine.frontmostAppChanged()

        #expect(recorder.calls.isEmpty)
        #expect(recorder.releases == releasesBefore)
        #expect(engine.handle(.otherMouseDown, Self.press()) == nil)
        #expect(engine.handle(.otherMouseUp, Self.release()) == nil)
        #expect(recorder.calls.map(\.phase) == [.down, .up])
    }

    @Test func rapidFocusChangesNeverLeaveAPressStuckOrReleasedTwice() {
        let recorder = Recorder()
        let front = FrontApp()
        front.activate(Self.notes)
        let engine = Self.makeEngine(recorder, front: front)
        for _ in 0..<5 {
            #expect(engine.handle(.otherMouseDown, Self.press()) == nil)
            for app in [Self.game, Self.notes, Self.game] {
                front.activate(app)
                engine.frontmostAppChanged()
            }
            #expect(engine.handle(.otherMouseUp, Self.release()) == nil)
            front.activate(Self.notes)
            engine.frontmostAppChanged()
        }

        #expect(recorder.calls.map(\.phase) == Array(repeating: [ActionPhase.down, .up], count: 5).flatMap { $0 })
    }

    @Test func theWheelIsLeftAloneInABypassedApp() {
        let recorder = Recorder()
        let front = FrontApp()
        front.activate(Self.game)
        let engine = Self.makeEngine(recorder, front: front, Self.settings(invertWheel: true))

        let inTheGame = Self.wheelNotch()
        #expect(engine.handle(.scrollWheel, inTheGame) != nil)
        #expect(inTheGame.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 1)

        front.activate(Self.notes)
        let inNotes = Self.wheelNotch()
        #expect(engine.handle(.scrollWheel, inNotes) != nil)
        #expect(inNotes.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -1)
    }

    @Test func sleepSessionChangesAndUnidentifiableAppsKeepTheBypassState() {
        for (app, bypassed) in [(Self.game, true), (Self.notes, false)] {
            let recorder = Recorder()
            let front = FrontApp()
            front.activate(app)
            let engine = Self.makeEngine(recorder, front: front)

            // Sleep and switching users let go of what is held; an app without an identity, or none, is no answer.
            engine.releaseAll()
            let releasesAfterSleep = recorder.releases
            for unknown in [nil, ""] {
                front.activate(unknown)
                engine.frontmostAppChanged()
            }

            #expect(recorder.releases == releasesAfterSleep)
            #expect((engine.handle(.otherMouseDown, Self.press()) != nil) == bypassed)
            #expect((engine.handle(.otherMouseUp, Self.release()) != nil) == bypassed)
            #expect(recorder.calls.map(\.phase) == (bypassed ? [] : [.down, .up]))
        }
    }

    @Test func editingTheListWhileAnAppIsInFront() {
        let recorder = Recorder()
        let front = FrontApp()
        front.activate(Self.game)
        let engine = Self.makeEngine(recorder, front: front, Self.settings(bypassing: []))
        #expect(engine.handle(.otherMouseDown, Self.press()) == nil)

        // Adding the app in front lets go of the held press, as if the app had just come to the front.
        engine.update(Self.settings(bypassing: [Self.game]))
        #expect(recorder.calls.map(\.phase) == [.down, .up])
        #expect(engine.handle(.otherMouseUp, Self.release()) == nil)
        #expect(engine.handle(.otherMouseDown, Self.press()) != nil)
        #expect(engine.handle(.otherMouseUp, Self.release()) != nil)

        // Taking it off brings the mapping back straight away.
        engine.update(Self.settings(bypassing: []))
        #expect(engine.handle(.otherMouseDown, Self.press()) == nil)
        #expect(engine.handle(.otherMouseUp, Self.release()) == nil)
        #expect(recorder.calls.map(\.phase) == [.down, .up, .down, .up])
    }

    @Test func theMasterSwitchWinsOverTheList() {
        let recorder = Recorder()
        let front = FrontApp()
        for app in [Self.game, Self.notes] {
            front.activate(app)
            let engine = Self.makeEngine(recorder, front: front, Self.settings(enabled: false))
            #expect(engine.handle(.otherMouseDown, Self.press()) != nil)
            #expect(engine.handle(.otherMouseUp, Self.release()) != nil)
        }
        #expect(recorder.calls.isEmpty)

        // Turned back on while a listed app is in front, Whisker still leaves that app alone.
        front.activate(Self.game)
        let engine = Self.makeEngine(recorder, front: front, Self.settings(enabled: false))
        engine.update(Self.settings())
        #expect(engine.handle(.otherMouseDown, Self.press()) != nil)
        #expect(engine.handle(.otherMouseUp, Self.release()) != nil)
        front.activate(Self.notes)
        #expect(engine.handle(.otherMouseDown, Self.press()) == nil)
        #expect(engine.handle(.otherMouseUp, Self.release()) == nil)
        #expect(recorder.calls.map(\.phase) == [.down, .up])
    }
}

@Suite("Event engine button swap")
struct EventEngineSwapTests {
    typealias Recorder = EventEngineTests.Recorder

    static let mouse = DeviceAttribution(id: "046d:c52b", exact: true)
    static let left = Action.click(button: 0, modifiers: [])
    static let right = Action.click(button: 1, modifiers: [])

    static func settings() -> WhiskerSettings {
        var settings = WhiskerSettings()
        settings.profiles[0].mappings = []
        settings.general.allowPrimaryButtonRemap = true
        settings.devices[mouse.id] = DeviceSettings(swapPrimarySecondary: true)
        return settings
    }

    static func makeEngine(_ recorder: Recorder) -> EventEngine {
        let engine = EventEngine(synthesizer: recorder, attribute: { _, _ in mouse }, frontmostApp: { nil })
        engine.update(settings())
        return engine
    }

    static func event(_ type: CGEventType, button: Int, clickState: Int64 = 1) -> CGEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 4, y: 5), mouseButton: button == 0 ? .left : .right)!
        event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        event.setIntegerValueField(.mouseEventClickState, value: clickState)
        return event
    }

    @Test func aSwappedPressIsPostedAsTheOtherButtonAndItsDragBecomesThatButtonsDrag() throws {
        let presses: [(down: CGEventType, drag: CGEventType, up: CGEventType, button: Int, delivered: Action, draggedAs: CGEventType)] = [
            (.leftMouseDown, .leftMouseDragged, .leftMouseUp, 0, Self.right, .rightMouseDragged),
            (.rightMouseDown, .rightMouseDragged, .rightMouseUp, 1, Self.left, .leftMouseDragged),
        ]
        for press in presses {
            let recorder = Recorder()
            let engine = Self.makeEngine(recorder)
            #expect(engine.handle(press.down, Self.event(press.down, button: press.button, clickState: 2)) == nil)
            // The tap hands the same event back, so it has to stay alive while the result is read.
            let drag = Self.event(press.drag, button: press.button)
            let dragged = try #require(engine.handle(press.drag, drag)).takeUnretainedValue()
            #expect(dragged.type == press.draggedAs)
            #expect(dragged.getIntegerValueField(.mouseEventButtonNumber) == Int64(1 - press.button))
            #expect(engine.handle(press.up, Self.event(press.up, button: press.button, clickState: 2)) == nil)
            #expect(recorder.calls == [
                .init(action: press.delivered, phase: .down, clickState: 2),
                .init(action: press.delivered, phase: .up, clickState: 2),
            ])
        }
    }

    @Test func aMouseThatIsNotSwappedAndOtherButtonsPassThrough() {
        let recorder = Recorder()
        let engine = EventEngine(synthesizer: recorder, attribute: { _, _ in DeviceAttribution(id: "1234:abcd", exact: true) }, frontmostApp: { nil })
        engine.update(Self.settings())
        #expect(engine.handle(.leftMouseDown, Self.event(.leftMouseDown, button: 0)) != nil)
        #expect(engine.handle(.leftMouseUp, Self.event(.leftMouseUp, button: 0)) != nil)

        let swapping = Self.makeEngine(recorder)
        #expect(swapping.handle(.otherMouseDown, EventEngineTests.button3(down: true)) != nil)
        #expect(swapping.handle(.otherMouseUp, EventEngineTests.button3(down: false)) != nil)
        #expect(recorder.calls.isEmpty)
    }

    @Test func aMouseLostMidPressReleasesTheButtonOnceAndItsOwnReleaseIsNotRepeated() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder)
        #expect(engine.handle(.leftMouseDown, Self.event(.leftMouseDown, button: 0)) == nil)

        engine.devicesChanged(connected: [])
        #expect(recorder.calls.map(\.phase) == [.down, .up])
        #expect(recorder.calls.map(\.action) == [Self.right, Self.right])
        _ = engine.handle(.leftMouseUp, Self.event(.leftMouseUp, button: 0))
        #expect(recorder.calls.count == 2)
    }

    @Test func aMouseStillConnectedKeepsItsPressAcrossAChangeOfDevices() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder)
        #expect(engine.handle(.leftMouseDown, Self.event(.leftMouseDown, button: 0)) == nil)

        engine.devicesChanged(connected: [Self.mouse.id, "1234:abcd"])
        #expect(recorder.calls.map(\.phase) == [.down])
        #expect(engine.handle(.leftMouseUp, Self.event(.leftMouseUp, button: 0)) == nil)
        #expect(recorder.calls.map(\.phase) == [.down, .up])
    }

    @Test func cleaningUpMidPressReleasesTheButtonAndSwallowsTheRealRelease() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder)
        #expect(engine.handle(.rightMouseDown, Self.event(.rightMouseDown, button: 1)) == nil)

        engine.releaseAll()
        #expect(recorder.calls == [
            .init(action: Self.left, phase: .down, clickState: 1),
            .init(action: Self.left, phase: .up, clickState: 1),
        ])
        #expect(engine.handle(.rightMouseDragged, Self.event(.rightMouseDragged, button: 1)) != nil)
        #expect(engine.handle(.rightMouseUp, Self.event(.rightMouseUp, button: 1)) == nil)
        #expect(recorder.calls.count == 2)
    }

    @Test func turningTheSwapOffMidPressStillFinishesThatPressAsItStarted() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder)
        #expect(engine.handle(.leftMouseDown, Self.event(.leftMouseDown, button: 0)) == nil)

        engine.update(WhiskerSettings())
        #expect(engine.handle(.leftMouseUp, Self.event(.leftMouseUp, button: 0)) == nil)
        #expect(recorder.calls.map(\.action) == [Self.right, Self.right])
        #expect(engine.handle(.leftMouseDown, Self.event(.leftMouseDown, button: 0)) != nil)
    }
}

@Suite("Event engine lost mouse")
struct EventEngineLostMouseTests {
    typealias Recorder = EventEngineTests.Recorder

    static let mouse = DeviceAttribution(id: "046d:c52b", exact: true)
    static let other = "1234:abcd"
    static let click = Action.click(button: 0, modifiers: [])
    static let repeating = Action.shortcut(KeyShortcut(keyCode: 0x7C), repeatWhileHeld: true)

    static func makeEngine(_ recorder: Recorder, action: Action = click, attributed: Bool = true) -> EventEngine {
        var settings = WhiskerSettings()
        settings.profiles[0].mappings = [Mapping(trigger: .button(3), action: action)]
        let engine = EventEngine(synthesizer: recorder, attribute: { _, _ in attributed ? mouse : nil }, frontmostApp: { nil })
        engine.update(settings)
        return engine
    }

    @Test func aMouseLostWhileItsButtonHoldsAMappedClickLetsGoOnceAndItsOwnReleaseIsNotRepeated() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder)
        #expect(engine.handle(.otherMouseDown, EventEngineTests.button3(down: true)) == nil)

        engine.devicesChanged(connected: [])
        #expect(recorder.calls == [
            .init(action: Self.click, phase: .down, clickState: 1),
            .init(action: Self.click, phase: .up, clickState: 1),
        ])
        engine.devicesChanged(connected: [])
        #expect(recorder.calls.count == 2)
    }

    @Test func aMouseLostWhileItsButtonRepeatsAKeyStopsTheRepeat() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder, action: Self.repeating)
        #expect(engine.handle(.otherMouseDown, EventEngineTests.button3(down: true)) == nil)

        engine.devicesChanged(connected: [])
        #expect(recorder.calls.map(\.phase) == [.down, .up])
        #expect(recorder.calls.map(\.action) == [Self.repeating, Self.repeating])
    }

    @Test func aPressStaysHeldWhileItsMouseIsStillConnected() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder)
        #expect(engine.handle(.otherMouseDown, EventEngineTests.button3(down: true)) == nil)

        engine.devicesChanged(connected: [Self.mouse.id, Self.other])
        engine.devicesChanged(connected: [Self.mouse.id])
        #expect(recorder.calls.map(\.phase) == [.down])
        #expect(engine.handle(.otherMouseUp, EventEngineTests.button3(down: false)) == nil)
        #expect(recorder.calls.map(\.phase) == [.down, .up])
    }

    @Test func aPressThatCouldNotBeAttributedIsOnlyLetGoOnceNoMouseIsLeft() {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder, attributed: false)
        #expect(engine.handle(.otherMouseDown, EventEngineTests.button3(down: true)) == nil)

        engine.devicesChanged(connected: [Self.other])
        #expect(recorder.calls.map(\.phase) == [.down])
        engine.devicesChanged(connected: [])
        #expect(recorder.calls.map(\.phase) == [.down, .up])
    }

    @Test func aPressOfAMouseThatHasGoneDoesNotKeepAClickLockFromStarting() {
        let recorder = Recorder()
        var settings = WhiskerSettings()
        settings.general.experimentalClickLock = true
        settings.profiles[0].mappings = [
            Mapping(trigger: .button(3), action: .none),
            Mapping(trigger: .button(4), action: .clickLock),
        ]
        let engine = EventEngine(synthesizer: recorder, attribute: { _, _ in Self.mouse }, frontmostApp: { nil }, movement: { _, _ in ReadyMovement() })
        engine.update(settings)
        #expect(engine.handle(.otherMouseDown, EventEngineTests.button3(down: true)) == nil)

        engine.devicesChanged(connected: [])
        engine.devicesChanged(connected: [Self.mouse.id])
        let press = EventEngineTests.button3(down: true)
        press.setIntegerValueField(.mouseEventButtonNumber, value: 4)
        #expect(engine.handle(.otherMouseDown, press) == nil)
        #expect(recorder.calls == [.init(action: .clickLock, phase: .down, clickState: 1)])
    }

    private final class ReadyMovement: ClickLockMovement {
        var isReady: Bool { true }
        func setEnabled(_ enabled: Bool) {}
        func invalidate() {}
    }
}

@Suite("Event engine repeated press")
struct EventEngineRepeatedPressTests {
    typealias Recorder = EventEngineTests.Recorder

    static let mouse = DeviceAttribution(id: "046d:c52b", exact: true)
    static let click = Action.click(button: 0, modifiers: [])
    static let repeating = Action.shortcut(KeyShortcut(keyCode: 0x7C), repeatWhileHeld: true)

    static func makeEngine(_ recorder: Recorder, held: Action) -> EventEngine {
        var settings = WhiskerSettings()
        settings.profiles[0].mappings = [
            Mapping(trigger: .button(3), action: held),
            Mapping(trigger: .button(3), modifiers: .command, action: .navigate(.back)),
        ]
        let engine = EventEngine(synthesizer: recorder, attribute: { _, _ in mouse }, frontmostApp: { nil })
        engine.update(settings)
        return engine
    }

    @Test(arguments: [click, repeating])
    func pressingAgainBeforeTheReleaseLetsGoOfTheFirstPressBeforeTheSecondActs(_ held: Action) {
        let recorder = Recorder()
        let engine = Self.makeEngine(recorder, held: held)
        #expect(engine.handle(.otherMouseDown, EventEngineTests.button3(down: true)) == nil)
        #expect(recorder.calls == [.init(action: held, phase: .down, clickState: 1)])

        // The first release never arrived; the same button goes down again with a mapping of its own.
        let again = EventEngineTests.button3(down: true)
        again.flags = .maskCommand
        #expect(engine.handle(.otherMouseDown, again) == nil)
        #expect(recorder.calls == [
            .init(action: held, phase: .down, clickState: 1),
            .init(action: held, phase: .up, clickState: 1),
            .init(action: .navigate(.back), phase: .once, clickState: 1),
        ])

        // Its real release changes nothing, and nothing is left to let go of at the end.
        let release = EventEngineTests.button3(down: false)
        release.flags = .maskCommand
        #expect(engine.handle(.otherMouseUp, release) == nil)
        #expect(recorder.calls.count == 3)
        engine.devicesChanged(connected: [])
        #expect(recorder.calls.count == 3)
    }

    @Test func aSwappedPressRepeatedBeforeItsReleaseLetsGoOfTheButtonItWasDeliveredAs() {
        let recorder = Recorder()
        var settings = WhiskerSettings()
        settings.general.allowPrimaryButtonRemap = true
        settings.devices[Self.mouse.id] = DeviceSettings(swapPrimarySecondary: true)
        let engine = EventEngine(synthesizer: recorder, attribute: { _, _ in Self.mouse }, frontmostApp: { nil })
        engine.update(settings)
        let rightClick = Action.click(button: 1, modifiers: [])

        let press = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)!
        #expect(engine.handle(.leftMouseDown, press) == nil)
        let again = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)!
        again.flags = .maskCommand
        // A press with a modifier isn't swapped, so it goes through after the lost one is let go.
        #expect(engine.handle(.leftMouseDown, again) != nil)
        #expect(recorder.calls == [
            .init(action: rightClick, phase: .down, clickState: 1),
            .init(action: rightClick, phase: .up, clickState: 1),
        ])
    }
}
