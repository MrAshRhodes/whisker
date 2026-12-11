import Testing
@testable import Whisker

@Suite("Logging")
struct LoggingTests {
    @Test func aDeviceIdIsLoggedWithoutItsSerialNumber() {
        #expect(Log.deviceLabel("046d:c52b") == "046d:c52b")
        #expect(Log.deviceLabel("28bd:0937:ABC123") == "28bd:0937+serial")
        #expect(Log.deviceLabel("28BD:0937:ABC:123") == "28bd:0937+serial")
        #expect(!Log.deviceLabel("28bd:0937:ABC123").contains("ABC123"))
    }

    @Test func anIdThatIsNotADeviceIdIsNeverLoggedAsItIs() {
        #expect(Log.deviceLabel("secret") == "unrecognised device")
        #expect(Log.deviceLabel("") == "unrecognised device")
    }

    @Test func aRepairedSettingsPathLosesTheSerialNumberOfItsDevice() {
        let issue = "devices[28bd:0937:ABC123].pointer: The speed was out of range."
        #expect(Log.redactingDeviceSerials(issue) == "devices[28bd:0937+serial].pointer: The speed was out of range.")
        #expect(Log.redactingDeviceSerials("devices[046d:c52b].wheel: Fixed.") == "devices[046d:c52b].wheel: Fixed.")
        #expect(Log.redactingDeviceSerials("profiles[1].mappings[0]: Not valid.") == "profiles[1].mappings[0]: Not valid.")
    }
}
