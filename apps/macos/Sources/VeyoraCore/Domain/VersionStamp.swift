import Foundation

/// Per-field logical version: a Lamport counter plus the device that wrote it.
///
/// Ordering is total and platform independent:
/// 1. larger counter wins;
/// 2. on equal counters the lexicographically larger device id wins.
///
/// Equal counters from different devices mean the two writes were concurrent.
/// The fixed tie-break keeps merges deterministic; the losing value is preserved
/// in a `ConflictRecord` so the user can review it.
public struct VersionStamp: Hashable, Codable, Sendable {
    public var deviceId: String
    public var counter: UInt64

    public init(deviceId: String, counter: UInt64) {
        self.deviceId = deviceId
        self.counter = counter
    }

    public var isZero: Bool { counter == 0 && deviceId.isEmpty }

    /// Compares two stamps: negative when `lhs` is older.
    public static func compare(_ lhs: VersionStamp, _ rhs: VersionStamp) -> Int {
        if lhs.counter != rhs.counter {
            return lhs.counter < rhs.counter ? -1 : 1
        }
        if lhs.deviceId != rhs.deviceId {
            return lhs.deviceId < rhs.deviceId ? -1 : 1
        }
        return 0
    }

    public static func concurrent(_ lhs: VersionStamp, _ rhs: VersionStamp) -> Bool {
        lhs.counter == rhs.counter && lhs.deviceId != rhs.deviceId
    }
}

extension VersionStamp: Comparable {
    public static func < (lhs: VersionStamp, rhs: VersionStamp) -> Bool {
        compare(lhs, rhs) < 0
    }
}

/// A per-device Lamport clock. Every synced write consumes one tick.
public final class LogicalClock {
    public private(set) var deviceId: String
    public private(set) var value: UInt64

    public init(deviceId: String, initial: UInt64 = 0) {
        self.deviceId = deviceId
        self.value = initial
    }

    public func tick() -> VersionStamp {
        value += 1
        return VersionStamp(deviceId: deviceId, counter: value)
    }

    /// Raises the clock past a stamp observed from any device, so this device's
    /// next write sorts after everything it has seen.
    public func observe(_ stamp: VersionStamp) {
        if stamp.counter > value { value = stamp.counter }
    }

    public func observe(_ stamps: some Sequence<VersionStamp>) {
        for stamp in stamps { observe(stamp) }
    }
}

/// Per-device stream positions already applied locally.
public typealias SyncCursor = [String: UInt64]

public extension SyncCursor {
    func sequence(for deviceId: String) -> UInt64 { self[deviceId] ?? 0 }

    mutating func advance(deviceId: String, sequence: UInt64) {
        if sequence > (self[deviceId] ?? 0) {
            self[deviceId] = sequence
        }
    }

    func merged(with other: SyncCursor) -> SyncCursor {
        var result = self
        for (device, sequence) in other {
            result.advance(deviceId: device, sequence: sequence)
        }
        return result
    }
}
