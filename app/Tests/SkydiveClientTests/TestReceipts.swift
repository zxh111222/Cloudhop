import Foundation
import Testing

/// A single test consumer reads the callbacks in order, including those
/// received before it started waiting. A missing callback fails the test.
final class TestReceipts<Element: Sendable> {
    private let pair = AsyncStream<Element>.makeStream()
    private let lock = NSLock()
    private var recorded: [Element] = []
    var values: [Element] { lock.withLock { recorded } }

    func record(_ value: Element) {
        lock.withLock {
            recorded.append(value)
            pair.continuation.yield(value)
        }
    }

    func receive(_ count: Int) async throws -> [Element] {
        let continuation = pair.continuation
        let timeout = Task {
            try await Task.sleep(for: .seconds(30))
            continuation.finish()
        }
        defer { timeout.cancel() }
        var iterator = pair.stream.makeAsyncIterator()
        var received = [Element]()
        while received.count < count, let value = await iterator.next() {
            received.append(value)
        }
        try #require(received.count == count, "Missing test receipt")
        return received
    }

    func next() async throws -> Element {
        let received = try await receive(1)
        return received[0]
    }
}
