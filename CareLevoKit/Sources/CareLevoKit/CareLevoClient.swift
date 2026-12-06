import Foundation

/// The BLE transport the client sits on. The app implements it with CoreBluetooth;
/// tests can implement it with a scripted fake.
public protocol PumpTransport: AnyObject {
    /// Every notification the peripheral sends, in order.
    var frames: AsyncStream<[UInt8]> { get }
    /// Writes one request frame. Returns when the write has been accepted by the stack.
    func write(_ payload: [UInt8]) async throws
}

enum FrameDisposition {
    case ignored
    case consumed
    case finished
}

protocol StreamBoxProtocol: AnyObject {
    var expectedOpcode: UInt8 { get }
    func handle(_ frame: [UInt8]) -> FrameDisposition
    func fail(_ error: Error)
}

private final class StreamBox<R>: StreamBoxProtocol {
    let expectedOpcode: UInt8
    private let decode: ([UInt8]) throws -> R
    private let isTerminal: (R) -> Bool
    private let continuation: AsyncThrowingStream<R, Error>.Continuation
    private var finished = false

    init(command: StreamCommand<R>, continuation: AsyncThrowingStream<R, Error>.Continuation) {
        self.expectedOpcode = command.expectedOpcode
        self.decode = command.decoder
        self.isTerminal = command.isTerminal
        self.continuation = continuation
    }

    func handle(_ frame: [UInt8]) -> FrameDisposition {
        guard !finished, frame.first == expectedOpcode else { return .ignored }
        do {
            let value = try decode(frame)
            continuation.yield(value)
            if isTerminal(value) {
                finished = true
                continuation.finish()
                return .finished
            }
            return .consumed
        } catch {
            finished = true
            continuation.finish(throwing: error)
            return .finished
        }
    }

    func fail(_ error: Error) {
        guard !finished else { return }
        finished = true
        continuation.finish(throwing: error)
    }
}

/// Serializes requests, correlates notifications by opcode, and routes unsolicited frames.
/// One operation is in flight at a time — the patch protocol is strictly request/response.
public actor CareLevoClient {

    private let transport: PumpTransport
    private var routerTask: Task<Void, Never>?
    private var busy = false

    private enum Pending {
        case single(UInt8, CheckedContinuation<[UInt8], Error>)
        case multi(Set<UInt8>, [UInt8: [UInt8]], CheckedContinuation<[UInt8: [UInt8]], Error>)
        case stream(any StreamBoxProtocol)
    }

    private var pending: Pending?

    public init(transport: PumpTransport) {
        self.transport = transport
    }

    public func start() {
        guard routerTask == nil else { return }
        routerTask = Task { [weak self] in
            guard let stream = self?.transport.frames else { return }
            for await frame in stream {
                await self?.route(frame)
            }
            await self?.abortPending(with: ProtocolError.disconnected)
        }
    }

    public func stop() {
        routerTask?.cancel()
        routerTask = nil
        abortPending(with: ProtocolError.disconnected)
    }

    // MARK: Requests

    public func request<R>(_ command: Command<R>) async throws -> R {
        try await acquire()
        do {
            let payload: [UInt8] = try await withCheckedThrowingContinuation { continuation in
                pending = .single(command.expectedOpcode, continuation)
                Task {
                    do {
                        try await self.transport.write(command.encode())
                    } catch {
                        await self.abortPending(with: error)
                    }
                }
            }
            let result = try command.decoder(payload)
            release()
            return result
        } catch {
            release()
            throw error
        }
    }

    public func requestMulti<R>(_ command: MultiCommand<R>) async throws -> R {
        try await acquire()
        do {
            let responses: [UInt8: [UInt8]] = try await withCheckedThrowingContinuation { continuation in
                pending = .multi(command.expectedOpcodes, [:], continuation)
                Task {
                    do {
                        try await self.transport.write(command.encode())
                    } catch {
                        await self.abortPending(with: error)
                    }
                }
            }
            let result = try command.decoder(responses)
            release()
            return result
        } catch {
            release()
            throw error
        }
    }

    public func stream<R>(_ command: StreamCommand<R>) -> AsyncThrowingStream<R, Error> {
        AsyncThrowingStream { continuation in
            let box = StreamBox(command: command, continuation: continuation)
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                Task { await self.abortPending(with: ProtocolError.timeout) }
            }
            Task {
                await self.begin(box, payload: command.encode())
            }
        }
    }

    // MARK: Internals

    private func begin(_ box: any StreamBoxProtocol, payload: [UInt8]) async {
        do {
            try await acquire()
        } catch {
            box.fail(error)
            return
        }
        pending = .stream(box)
        do {
            try await transport.write(payload)
        } catch {
            abortPending(with: error)
        }
    }

    private func acquire() async throws {
        while busy {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        busy = true
    }

    private func release() {
        busy = false
    }

    private func route(_ frame: [UInt8]) {
        guard let pending, !frame.isEmpty else { return }
        let opcode = frame[0]
        switch pending {
        case let .single(expected, continuation):
            guard opcode == expected else { return }
            self.pending = nil
            continuation.resume(returning: frame)

        case let .multi(expected, collected, continuation):
            guard expected.contains(opcode), collected[opcode] == nil else { return }
            var updated = collected
            updated[opcode] = frame
            if updated.count == expected.count {
                self.pending = nil
                continuation.resume(returning: updated)
            } else {
                self.pending = .multi(expected, updated, continuation)
            }

        case let .stream(box):
            switch box.handle(frame) {
            case .ignored:
                break
            case .consumed:
                break
            case .finished:
                self.pending = nil
                release()
            }
        }
    }

    /// Fails the in-flight operation (disconnect, write failure, timeout) and frees the slot.
    public func abortPending(with error: Error) {
        guard let pending else { return }
        self.pending = nil
        switch pending {
        case let .single(_, continuation):
            continuation.resume(throwing: error)
        case let .multi(_, _, continuation):
            continuation.resume(throwing: error)
        case let .stream(box):
            box.fail(error)
        }
        release()
    }

    public var isBusy: Bool { busy }
}

/// Races an operation against a deadline. Cancels the losing task.
public func withTimeout<T>(
    _ seconds: TimeInterval,
    _ operation: @escaping () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw ProtocolError.timeout
        }
        guard let result = try await group.next() else {
            throw ProtocolError.timeout
        }
        group.cancelAll()
        return result
    }
}
