import Testing
@testable import Whisker

@Suite("Accessibility permission")
@MainActor
struct PermissionTests {
    final class FakeTrust {
        var trusted = true
    }

    @Test func revocationAndRestorationAreReported() {
        let fake = FakeTrust()
        let permission = AccessibilityPermission(check: { fake.trusted })
        var changes: [Bool] = []
        permission.onChange = { changes.append($0) }

        permission.refresh()
        fake.trusted = false
        permission.refresh()
        permission.refresh()
        fake.trusted = true
        permission.refresh()

        #expect(changes == [false, true])
        #expect(permission.isTrusted)
    }

    @Test func everyPollChecksTheGrantFirstAndThenRunsWhatIsRetried() {
        let fake = FakeTrust()
        let permission = AccessibilityPermission(check: { fake.trusted })
        var events: [String] = []
        permission.onChange = { events.append("changed \($0)") }
        permission.onPoll = { events.append("poll") }

        permission.poll()
        fake.trusted = false
        permission.poll()
        permission.poll()

        #expect(events == ["poll", "changed false", "poll", "poll"])
    }
}
