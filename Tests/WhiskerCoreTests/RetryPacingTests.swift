import Testing
@testable import WhiskerCore

@Suite("Retry pacing")
struct RetryPacingTests {
    @Test func aFreshPacingIsDueAtOnce() {
        #expect(RetryPacing().isDue(at: 0))
    }

    @Test func theWaitDoublesAfterEachFailureUpToTheLimit() {
        var pacing = RetryPacing()
        var now = 100.0
        var waits: [Double] = []
        for _ in 0..<8 {
            pacing.recordFailure(at: now)
            var wait = 0.0
            while !pacing.isDue(at: now + wait) { wait += 0.5 }
            waits.append(wait)
            now += wait
        }
        #expect(waits == [1, 2, 4, 8, 16, 30, 30, 30])
        #expect(pacing.failures == 8)
    }

    @Test func notBeingDueIsDecidedByTheWaitAfterTheLatestFailure() {
        var pacing = RetryPacing()
        pacing.recordFailure(at: 10)
        #expect(!pacing.isDue(at: 10.9))
        #expect(pacing.isDue(at: 11))
        pacing.recordFailure(at: 11)
        #expect(!pacing.isDue(at: 12.9))
        #expect(pacing.isDue(at: 13))
    }

    @Test func successStartsTheWaitsOver() {
        var pacing = RetryPacing()
        pacing.recordFailure(at: 0)
        pacing.recordFailure(at: 1)
        pacing.reset()
        #expect(pacing.failures == 0)
        #expect(pacing.isDue(at: 0))
        pacing.recordFailure(at: 50)
        #expect(pacing.isDue(at: 51))
    }
}
