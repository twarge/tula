import Foundation

/// What the write gate does that is worth feeling under a finger: the lock
/// opened or closed by hand, and a write the user asked for completed or
/// failed. Each is counted here once, as it happens, and the app plays a
/// haptic as a count changes (`RootView`).
///
/// What the app does on its own counts as nothing: the lock closing itself
/// because the connection settings changed, and the one write nobody asks
/// for.
public struct WriteGateFeedback: Equatable, Sendable {
    /// Times the user opened the lock.
    public private(set) var unlocks = 0
    /// Times the user closed it.
    public private(set) var locks = 0
    /// Writes the user asked for that the server took.
    public private(set) var completions = 0
    /// Writes the user asked for that failed.
    public private(set) var failures = 0

    public init() {}

    /// The lock went from `wasOpen` to `isOpen`; `byUser` says its toolbar
    /// button did it, rather than the lock closing itself. Only a change
    /// counts: a second tap that lands while the first is still opening the
    /// lock finds it open, and is the same opening.
    public mutating func lockChanged(from wasOpen: Bool, to isOpen: Bool, byUser: Bool) {
        guard byUser, wasOpen != isOpen else { return }
        if isOpen {
            unlocks += 1
        } else {
            locks += 1
        }
    }

    /// The one write nobody asks for: a list's sort is saved to the user's
    /// Desk settings behind a change of sort, and the app says nothing of
    /// it either way.
    static let unprompted: Set<WriteMethod> = [.saveUserSettings]

    /// A write ended, with the error it threw if it failed
    /// (`WriteClient.onWriteEnded`).
    public mutating func writeEnded(_ method: WriteMethod, error: (any Error)?) {
        guard !Self.unprompted.contains(method) else { return }
        if error == nil {
            completions += 1
        } else {
            failures += 1
        }
    }
}
