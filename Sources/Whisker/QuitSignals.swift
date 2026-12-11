import Foundation

/// Turns the signals that ask a process to end (`SIGTERM`, `SIGINT`) into an ordinary quit.
///
/// Left alone, they end the process at once, so `applicationWillTerminate` never runs: a Click Lock or a held
/// mapping would stay pressed, pointer and wheel values would stay changed and the last settings could be lost.
/// The handler runs on the main queue, which is where Quit runs too.
final class QuitSignals {
    private let numbers: [Int32]
    private var sources: [any DispatchSourceSignal] = []

    init(_ numbers: [Int32] = [SIGTERM, SIGINT], handler: @escaping @Sendable () -> Void) {
        self.numbers = numbers
        for number in numbers {
            // The default action would end the process before the dispatch source is told. A handler that does nothing
            // rather than SIG_IGN, because an ignored signal is inherited by every process Whisker starts.
            signal(number) { _ in }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler(handler: handler)
            source.resume()
            sources.append(source)
        }
    }

    deinit {
        for source in sources { source.cancel() }
        for number in numbers { signal(number, SIG_DFL) }
    }
}
