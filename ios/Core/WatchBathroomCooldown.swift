import Foundation

public enum WatchBathroomCooldown {
    public static func nextAllowed(
        localLast: Date?,
        snapshotLast: Date?,
        cooldownSeconds: Int
    ) -> Date? {
        guard cooldownSeconds > 0 else { return nil }
        let latest: Date?
        switch (localLast, snapshotLast) {
        case (let l?, let s?):
            latest = max(l, s)
        case (let l?, nil):
            latest = l
        case (nil, let s?):
            latest = s
        case (nil, nil):
            latest = nil
        }
        return latest?.addingTimeInterval(TimeInterval(cooldownSeconds))
    }

    public static func remainingSeconds(
        localLast: Date?,
        snapshotLast: Date?,
        cooldownSeconds: Int,
        now: Date
    ) -> Int {
        guard let next = nextAllowed(
            localLast: localLast,
            snapshotLast: snapshotLast,
            cooldownSeconds: cooldownSeconds
        ) else {
            return 0
        }
        let delta = next.timeIntervalSince(now)
        guard delta > 0 else { return 0 }
        return Int(ceil(delta))
    }
}
