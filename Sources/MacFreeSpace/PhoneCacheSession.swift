import Foundation
import MacLoungeKit

/// What the Mac can tell about the iPhone session from its own side. The phone sends no session ID, so a reply on
/// another route, or one after a gap long enough to show the connection as lost, starts a new session: a question
/// or a lookup from before it is never carried over. A relaunch inside that gap is not visible here; the iPhone
/// keeps its own receipts hidden until the Mac confirms them again.
public enum PhoneCacheSession {
    public static func breaks(previous: ConnectionRoute?, route: ConnectionRoute,
                              lastSeen: TimeInterval?, now: TimeInterval) -> Bool {
        guard let previous, previous == route else { return true }
        return ConnectionStatus.resolve(lastReceivedAt: lastSeen, now: now) != .live
    }
}
