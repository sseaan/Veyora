import Foundation

/// A timezone-free calendar date, mirroring the Go `domain.Date` and the
/// `YYYY-MM-DD` contract in `/contracts/common.schema.json`.
///
/// Play dates are civil dates: a session played at 23:30 local time belongs to
/// that local day on every device. Storing an instant here would silently move
/// sessions across day boundaries when devices disagree about time zones, which
/// would corrupt streaks and the heatmap.
public struct CivilDate: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    private static let isoCalendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    /// Creates a date, returning nil for impossible dates such as 2026-02-30.
    public init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else {
            return nil
        }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = Self.calendar.date(from: components) else { return nil }
        let back = Self.calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    /// Parses a strict `YYYY-MM-DD` string.
    public init?(_ string: String) {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return nil }
        self.init(year: year, month: month, day: day)
    }

    /// Converts an instant to a civil date in the given calendar's time zone.
    public init(date: Date, calendar: Calendar = .current) {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        self.year = components.year ?? 1970
        self.month = components.month ?? 1
        self.day = components.day ?? 1
    }

    /// Midnight UTC for the date, for calendar arithmetic only.
    public var utcDate: Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        return Self.calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    /// Days since 1970-01-01.
    public var unixDay: Int64 {
        Int64((utcDate.timeIntervalSince1970 / 86_400).rounded(.down))
    }

    public static func from(unixDay: Int64) -> CivilDate {
        let date = Date(timeIntervalSince1970: Double(unixDay) * 86_400)
        return CivilDate(date: date, calendar: calendar)
    }

    public var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public var monthKey: String {
        String(format: "%04d-%02d", year, month)
    }

    /// ISO-8601 week key, e.g. 2026-W07.
    public var weekKey: String {
        let components = Self.isoCalendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: utcDate)
        return String(format: "%04d-W%02d", components.yearForWeekOfYear ?? year, components.weekOfYear ?? 1)
    }

    public var startOfMonth: CivilDate {
        CivilDate(year: year, month: month, day: 1) ?? self
    }

    public var startOfYear: CivilDate {
        CivilDate(year: year, month: 1, day: 1) ?? self
    }

    public var lastDayOfMonth: CivilDate {
        guard let range = Self.calendar.range(of: .day, in: .month, for: utcDate) else { return self }
        return CivilDate(year: year, month: month, day: range.count) ?? self
    }

    /// First day of the week containing this date. `firstWeekday` follows
    /// Foundation: 1 = Sunday, 2 = Monday, ... 7 = Saturday.
    public func startOfWeek(firstWeekday: Int = 2) -> CivilDate {
        let weekday = Self.calendar.component(.weekday, from: utcDate)
        let delta = (weekday - firstWeekday + 7) % 7
        return adding(days: -delta)
    }

    public func adding(days: Int) -> CivilDate {
        guard let date = Self.calendar.date(byAdding: .day, value: days, to: utcDate) else { return self }
        return CivilDate(date: date, calendar: Self.calendar)
    }

    /// Adds calendar months, clamping the day to the target month's length
    /// (2026-01-31 + 1 month = 2026-02-28).
    public func adding(months: Int) -> CivilDate {
        let total = year * 12 + (month - 1) + months
        let newYear = Int(floor(Double(total) / 12))
        let newMonth = total - newYear * 12 + 1
        guard let firstOfTarget = CivilDate(year: newYear, month: newMonth, day: 1) else { return self }
        let last = firstOfTarget.lastDayOfMonth.day
        return CivilDate(year: newYear, month: newMonth, day: min(day, last)) ?? self
    }

    /// Days between two dates (positive when self is later).
    public func days(until other: CivilDate) -> Int {
        Int(other.unixDay - unixDay)
    }

    public func isValid() -> Bool {
        CivilDate(year: year, month: month, day: day) != nil
    }

    // MARK: - Comparable

    public static func < (lhs: CivilDate, rhs: CivilDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    // MARK: - Codable

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = CivilDate(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "invalid civil date \(raw); expected YYYY-MM-DD"
            )
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// Inclusive civil-date range. Nil bounds are unbounded.
public struct CivilDateRange: Hashable, Sendable {
    public var from: CivilDate?
    public var to: CivilDate?

    public init(from: CivilDate? = nil, to: CivilDate? = nil) {
        self.from = from
        self.to = to
    }

    public func contains(_ date: CivilDate) -> Bool {
        if let from, date < from { return false }
        if let to, date > to { return false }
        return true
    }

    public var isBounded: Bool { from != nil && to != nil }

    /// Inclusive day count, or nil when a bound is missing.
    public var dayCount: Int? {
        guard let from, let to, from <= to else { return nil }
        return from.days(until: to) + 1
    }
}
