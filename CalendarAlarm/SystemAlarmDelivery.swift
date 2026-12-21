import Foundation

// These records contain operational identifiers only, never calendar content.
struct SystemAlarmRecord: Codable, Equatable {
    let checkpoint: AlertCheckpoint?
    let atMillis: Int64
    let expiresMillis: Int64
    let isSnooze: Bool
    var confirmed = false
    var quickID: String?

    var isTest: Bool { checkpoint == nil && quickID == nil }
}

enum SystemAlarmAccess: Equatable {
    case unsupported, notRequested, allowed, denied, unavailable
}

func resolvedSystemAlarmAccess(
    current: SystemAlarmAccess,
    lastAuthorization: SystemAlarmAccess?
) -> SystemAlarmAccess {
    guard current == .notRequested, let lastAuthorization else { return current }
    return lastAuthorization
}

struct SystemAlarmSnapshot {
    let id: UUID
    let alerting: Bool
}

@MainActor
protocol SystemAlarmScheduling: AnyObject {
    var access: SystemAlarmAccess { get }
    func requestAccess() async throws -> SystemAlarmAccess
    func snapshots() throws -> [SystemAlarmSnapshot]
    func schedule(id: UUID, atMillis: Int64, title: String, sound: AlarmSound) async throws
    func cancel(id: UUID) throws
    func stop(id: UUID) throws
    func observe(_ update: @escaping @MainActor @Sendable () async -> Void) async
}

extension SystemAlarmScheduling {
    func cancelIfPresent(id: UUID) throws {
        do {
            try cancel(id: id)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The alarm can disappear between the snapshot and cancellation, or despite an error.
            // Only verified absence makes cancellation safe to treat as successful.
            if try snapshots().contains(where: { $0.id == id }) { throw error }
        }
    }

    func observe(_ update: @escaping @MainActor @Sendable () async -> Void) async { }
}
