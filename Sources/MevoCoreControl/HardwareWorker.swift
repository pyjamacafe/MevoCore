import Foundation
import MevoCoreKit
import os

nonisolated struct ConnectionSnapshot: Sendable {
    let deviceInfo: MevoDeviceInfo
    let capabilities: CameraCapabilities
    let state: CameraState
}

/// Dedicated off-MainActor background hardware worker.
/// All blocking IOKit USB UVC/XU control transfers and CoreAudio calls run exclusively
/// on `workerQueue` with latest-value coalescing so SwiftUI stays locked at 60–120fps.
nonisolated final class HardwareWorker: @unchecked Sendable {
    private let logger = Logger(subsystem: "com.mevocore.app", category: "HardwareWorker")
    private let workerQueue = DispatchQueue(label: "com.mevocore.app.hardware", qos: .userInitiated)
    private var controller: MevoController?

    private struct CoalescedState {
        var order: [String] = []
        var ops: [String: @Sendable (MevoController) throws -> Void] = [:]
        var isScheduled: Bool = false
    }

    private let pendingLock = OSAllocatedUnfairLock(initialState: CoalescedState())
    private let errorHandlerLock = OSAllocatedUnfairLock<(@Sendable (String) -> Void)?>(initialState: nil)

    func setErrorHandler(_ handler: (@Sendable (String) -> Void)?) {
        errorHandlerLock.withLock { $0 = handler }
    }

    func connect(presetStore: PresetStore) async throws -> ConnectionSnapshot {
        clearPendingWrites()
        return try await withCheckedThrowingContinuation { continuation in
            workerQueue.async {
                do {
                    let ctrl = try MevoController(presetStore: presetStore)
                    let state = try ctrl.readState()
                    self.controller = ctrl
                    continuation.resume(
                        returning: ConnectionSnapshot(
                            deviceInfo: ctrl.deviceInfo,
                            capabilities: ctrl.capabilities,
                            state: state
                        )
                    )
                } catch {
                    self.controller = nil
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func disconnect() async {
        clearPendingWrites()
        await withCheckedContinuation { continuation in
            workerQueue.async {
                self.controller?.uvc.close()
                self.controller = nil
                continuation.resume()
            }
        }
    }

    /// O(1) non-blocking latest-value coalescing enqueue.
    /// If a slider fires 120 updates/sec, only the most recent value for `key` is sent to USB.
    func enqueueWrite(
        key: String,
        operation: @escaping @Sendable (MevoController) throws -> Void
    ) {
        let shouldSchedule: Bool = pendingLock.withLock { state in
            if state.ops[key] == nil {
                state.order.append(key)
            }
            state.ops[key] = operation
            if !state.isScheduled {
                state.isScheduled = true
                return true
            }
            return false
        }

        guard shouldSchedule else { return }
        workerQueue.async { [weak self] in
            self?.drainPendingWrites()
        }
    }

    /// Runs a multi-step hardware operation (sync, preset apply, reset) off MainActor.
    func run<T: Sendable>(
        _ operation: @escaping @Sendable (MevoController) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            workerQueue.async {
                // Flush any queued slider writes first so order stays consistent.
                self.drainPendingWrites()
                guard let ctrl = self.controller else {
                    continuation.resume(throwing: MevoError.deviceNotFound(query: nil))
                    return
                }
                do {
                    let result = try operation(ctrl)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func clearPendingWrites() {
        pendingLock.withLock { state in
            state.order.removeAll()
            state.ops.removeAll()
        }
    }

    private func drainPendingWrites() {
        while true {
            let next: (key: String, op: @Sendable (MevoController) throws -> Void)? = pendingLock.withLock { state in
                while !state.order.isEmpty {
                    let key = state.order.removeFirst()
                    if let op = state.ops.removeValue(forKey: key) {
                        return (key, op)
                    }
                }
                state.isScheduled = false
                return nil
            }

            guard let item = next else { return }
            guard let ctrl = self.controller else { continue }

            do {
                try item.op(ctrl)
            } catch {
                logger.error("Background hardware write failed (\(item.key, privacy: .public)): \(error.localizedDescription, privacy: .public)")
                if let handler = errorHandlerLock.withLock({ $0 }) {
                    handler(error.localizedDescription)
                }
            }
        }
    }
}
