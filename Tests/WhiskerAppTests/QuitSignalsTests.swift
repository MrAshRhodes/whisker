import Foundation
import Testing
@testable import Whisker

@Suite("Quit signals")
@MainActor
struct QuitSignalsTests {
    @Test func aStopSignalRunsTheHandlerOnTheMainQueueInsteadOfEndingTheProcess() async {
        var signals: QuitSignals?
        let onMainThread = await withCheckedContinuation { continuation in
            signals = QuitSignals([SIGUSR2]) { continuation.resume(returning: Thread.isMainThread) }
            kill(getpid(), SIGUSR2)
        }
        #expect(onMainThread)
        withExtendedLifetime(signals) {}
    }
}
