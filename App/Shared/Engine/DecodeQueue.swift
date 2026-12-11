import Foundation

/// Where photos are decoded: off Swift's shared thread pool, in two lanes.
///
/// A decode blocks its thread for a few hundred milliseconds or more (ImageIO, LibRaw,
/// the HEVC decoder). On Swift concurrency's cooperative pool, which has only a few
/// threads, a batch of imports plus the grid's thumbnails filled every thread with blocked
/// decodes, and the HEVC decoder, which needs threads of its own to finish, then waited
/// forever. Here decodes run on operation queues' own threads, and waiting work holds no
/// thread.
///
/// Two lanes, so what the user is looking at never waits behind background work:
/// - `interactive` (the editor, thumbnails, exports): two at a time;
/// - `background` (making proxies): one at a time, which also bounds memory (each holds a
///   decoded photo) and keeps a batch import from heating the phone.
/// Within a lane, `priority` orders what's waiting.
enum DecodeQueue {
    enum Lane { case interactive, background }

    private static let interactive = makeQueue("app.lightmill.decode.interactive", limit: 2, qos: .userInitiated)
    private static let background = makeQueue("app.lightmill.decode.background", limit: 1, qos: .utility)

    private static func makeQueue(_ name: String, limit: Int, qos: QualityOfService) -> OperationQueue {
        let q = OperationQueue()
        q.name = name
        q.maxConcurrentOperationCount = limit
        q.qualityOfService = qos
        return q
    }

    static func run<T: Sendable>(_ lane: Lane = .interactive, priority: Operation.QueuePriority = .normal,
                                 _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let op = BlockOperation { continuation.resume(with: Result { try work() }) }
            op.queuePriority = priority
            (lane == .interactive ? interactive : background).addOperation(op)
        }
    }
}
