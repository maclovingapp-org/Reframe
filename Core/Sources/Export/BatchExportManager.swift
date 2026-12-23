import Foundation

/// Exports several files with bounded concurrency. A failed or cancelled job never stops
/// the others; hardware encoders are shared, so the default runs one job at a time.
public final class BatchExportManager: @unchecked Sendable {
    public enum JobState: Sendable {
        case queued
        case running(ExportProgress)
        case finished(ExportResult)
        case failed(String)
        case cancelled
    }

    public struct Job: Sendable {
        public var id: UUID
        public var request: ExportRequest
        public init(id: UUID, request: ExportRequest) {
            self.id = id
            self.request = request
        }
    }

    private let concurrency: Int
    private let active = Locked<[UUID: ExportCoordinator]>([:])
    private let cancelledAll = Locked(false)

    public init(concurrency: Int = 1) {
        self.concurrency = max(1, min(concurrency, 4))
    }

    public func cancelAll() {
        cancelledAll.withLock { $0 = true }
        active.current.values.forEach { $0.cancel() }
    }

    public func cancel(job id: UUID) {
        active.current[id]?.cancel()
    }

    /// Runs all jobs, reporting state changes through `update` (called on arbitrary threads).
    public func run(_ jobs: [Job], update: @escaping @Sendable (UUID, JobState) -> Void) async {
        for job in jobs { update(job.id, .queued) }
        await withTaskGroup(of: Void.self) { group in
            var iterator = jobs.makeIterator()
            var running = 0
            func startNext() -> Bool {
                guard let job = iterator.next() else { return false }
                group.addTask { [self] in
                    if cancelledAll.current {
                        update(job.id, .cancelled)
                        return
                    }
                    let coordinator = ExportCoordinator()
                    active.withLock { $0[job.id] = coordinator }
                    defer { active.withLock { $0[job.id] = nil } }
                    do {
                        let result = try await coordinator.export(job.request) { progress in update(job.id, .running(progress)) }
                        update(job.id, .finished(result))
                    } catch MediaEngineError.cancelled {
                        update(job.id, .cancelled)
                    } catch {
                        update(job.id, .failed(error.localizedDescription))
                    }
                }
                return true
            }
            while running < concurrency, startNext() { running += 1 }
            while await group.next() != nil {
                if !startNext() { running -= 1 }
            }
        }
    }
}
