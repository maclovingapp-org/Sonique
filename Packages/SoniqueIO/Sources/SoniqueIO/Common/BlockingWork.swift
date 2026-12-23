import Foundation
import Synchronization

/// A cancellation flag shared between an async caller and blocking worker code.
final class CancellationFlag: Sendable {
    private let flag = Atomic<Bool>(false)

    var isCancelled: Bool { flag.load(ordering: .relaxed) }
    func cancel() { flag.store(true, ordering: .relaxed) }

    /// Throws `CancellationError` once cancelled.
    func check() throws {
        if isCancelled { throw CancellationError() }
    }
}

/// Runs long blocking I/O on a dedicated GCD queue (not the cooperative pool), propagating
/// Swift task cancellation into a flag the worker polls.
enum BlockingWork {
    private static let queue = DispatchQueue(label: "com.macloving.sonique.io", qos: .userInitiated, attributes: .concurrent)

    static func run<T: Sendable>(_ body: @escaping @Sendable (CancellationFlag) throws -> T) async throws -> T {
        let flag = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, any Error>) in
                queue.async {
                    do {
                        try flag.check()
                        cont.resume(returning: try body(flag))
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            flag.cancel()
        }
    }
}
