// Package domain holds the shared Veyora domain model and the pure logic that
// every client and the sync server must agree on: identifiers, field versions,
// validation, merge rules and canonical serialization.
//
// This package is the reference implementation for the contracts in
// /contracts. Swift and ArkTS clients mirror these rules and are verified
// against the same fixtures in /tests/fixtures.
package domain

import (
	"encoding/json"
	"fmt"
	"time"
)

// Date is a civil (timezone-free) calendar date, serialized as YYYY-MM-DD.
//
// Play dates are civil dates: a session played at 23:30 local time belongs to
// that local day on every device. Using a timezone-bearing timestamp here would
// silently shift sessions across day boundaries when devices disagree about
// their time zone, which would corrupt streaks and heatmaps.
type Date struct {
	Year  int
	Month time.Month
	Day   int
}

// DateLayout is the canonical wire format for Date.
const DateLayout = "2006-01-02"

// ParseDate parses a strict YYYY-MM-DD civil date.
func ParseDate(s string) (Date, error) {
	t, err := time.ParseInLocation(DateLayout, s, time.UTC)
	if err != nil {
		return Date{}, fmt.Errorf("invalid date %q: must be YYYY-MM-DD", s)
	}
	return Date{Year: t.Year(), Month: t.Month(), Day: t.Day()}, nil
}

// MustParseDate is ParseDate for tests and trusted literals.
func MustParseDate(s string) Date {
	d, err := ParseDate(s)
	if err != nil {
		panic(err)
	}
	return d
}

// DateOf converts an instant to a civil date in loc. A nil loc means UTC.
func DateOf(t time.Time, loc *time.Location) Date {
	if loc == nil {
		loc = time.UTC
	}
	t = t.In(loc)
	return Date{Year: t.Year(), Month: t.Month(), Day: t.Day()}
}

// Today returns the civil date of now in loc.
func Today(now time.Time, loc *time.Location) Date {
	return DateOf(now, loc)
}

// Valid reports whether the date round-trips through the calendar. time.Date
// normalizes overflow (Feb 30 -> Mar 2), so a round-trip comparison is the
// cheapest strict check.
func (d Date) Valid() bool {
	if d.Year < 1 || d.Year > 9999 || d.Month < time.January || d.Month > time.December || d.Day < 1 {
		return false
	}
	t := time.Date(d.Year, d.Month, d.Day, 0, 0, 0, 0, time.UTC)
	return t.Year() == d.Year && t.Month() == d.Month && t.Day() == d.Day
}

// String renders the canonical YYYY-MM-DD form.
func (d Date) String() string {
	return fmt.Sprintf("%04d-%02d-%02d", d.Year, int(d.Month), d.Day)
}

// Time returns midnight UTC for the date. It is only meant for calendar
// arithmetic, never for display in a user's time zone.
func (d Date) Time() time.Time {
	return time.Date(d.Year, d.Month, d.Day, 0, 0, 0, 0, time.UTC)
}

// UnixDay returns the number of days since 1970-01-01.
func (d Date) UnixDay() int64 {
	return d.Time().Unix() / 86400
}

// DateFromUnixDay is the inverse of UnixDay.
func DateFromUnixDay(day int64) Date {
	t := time.Unix(day*86400, 0).UTC()
	return Date{Year: t.Year(), Month: t.Month(), Day: t.Day()}
}

// AddDays returns the date n days later (n may be negative).
func (d Date) AddDays(n int) Date {
	return DateFromUnixDay(d.UnixDay() + int64(n))
}

// AddMonths returns the date n calendar months later, clamping the day to the
// last day of the target month (2026-01-31 + 1 month = 2026-02-28).
func (d Date) AddMonths(n int) Date {
	y := d.Year
	m := int(d.Month) + n
	for m > 12 {
		m -= 12
		y++
	}
	for m < 1 {
		m += 12
		y--
	}
	last := daysInMonth(y, time.Month(m))
	day := d.Day
	if day > last {
		day = last
	}
	return Date{Year: y, Month: time.Month(m), Day: day}
}

// Compare orders dates: -1 if d is before o, 0 if equal, 1 if after.
func (d Date) Compare(o Date) int {
	switch {
	case d.Year != o.Year:
		return cmpInt(d.Year, o.Year)
	case d.Month != o.Month:
		return cmpInt(int(d.Month), int(o.Month))
	default:
		return cmpInt(d.Day, o.Day)
	}
}

// Before reports d < o.
func (d Date) Before(o Date) bool { return d.Compare(o) < 0 }

// After reports d > o.
func (d Date) After(o Date) bool { return d.Compare(o) > 0 }

// Weekday returns the day of week.
func (d Date) Weekday() time.Weekday { return d.Time().Weekday() }

// IsZero reports whether the date is unset.
func (d Date) IsZero() bool { return d.Year == 0 && d.Month == 0 && d.Day == 0 }

// StartOfWeek returns the first day of the week containing d. start is the
// first day of week (time.Monday for ISO-8601 style, time.Sunday for US style).
func (d Date) StartOfWeek(start time.Weekday) Date {
	delta := (int(d.Weekday()) - int(start) + 7) % 7
	return d.AddDays(-delta)
}

// StartOfMonth returns the first day of d's month.
func (d Date) StartOfMonth() Date { return Date{Year: d.Year, Month: d.Month, Day: 1} }

// StartOfYear returns January 1 of d's year.
func (d Date) StartOfYear() Date { return Date{Year: d.Year, Month: time.January, Day: 1} }

// MonthKey returns the YYYY-MM grouping key.
func (d Date) MonthKey() string { return fmt.Sprintf("%04d-%02d", d.Year, int(d.Month)) }

// WeekKey returns the ISO week grouping key, e.g. 2026-W07.
func (d Date) WeekKey() string {
	y, w := d.Time().ISOWeek()
	return fmt.Sprintf("%04d-W%02d", y, w)
}

// LastDayOfMonth returns the final day of d's month.
func (d Date) LastDayOfMonth() Date {
	return Date{Year: d.Year, Month: d.Month, Day: daysInMonth(d.Year, d.Month)}
}

// MarshalJSON encodes the date as a quoted YYYY-MM-DD string.
func (d Date) MarshalJSON() ([]byte, error) {
	if !d.Valid() {
		return nil, fmt.Errorf("cannot encode invalid date %d-%d-%d", d.Year, int(d.Month), d.Day)
	}
	return json.Marshal(d.String())
}

// UnmarshalJSON decodes a quoted YYYY-MM-DD string and rejects anything else.
func (d *Date) UnmarshalJSON(b []byte) error {
	if len(b) == 0 || b[0] != '"' {
		return fmt.Errorf("date must be a quoted YYYY-MM-DD string")
	}
	var s string
	if err := json.Unmarshal(b, &s); err != nil {
		return err
	}
	parsed, err := ParseDate(s)
	if err != nil {
		return err
	}
	*d = parsed
	return nil
}

// DateRange is an inclusive civil-date range. Zero bounds are unbounded.
type DateRange struct {
	From Date
	To   Date
}

// Contains reports whether d falls inside the range.
func (r DateRange) Contains(d Date) bool {
	if !r.From.IsZero() && d.Before(r.From) {
		return false
	}
	if !r.To.IsZero() && d.After(r.To) {
		return false
	}
	return true
}

// IsZero reports whether the range is unbounded on both sides.
func (r DateRange) IsZero() bool { return r.From.IsZero() && r.To.IsZero() }

// Days returns the inclusive number of days, or 0 when a bound is missing.
func (r DateRange) Days() int {
	if r.From.IsZero() || r.To.IsZero() || r.To.Before(r.From) {
		return 0
	}
	return int(r.To.UnixDay()-r.From.UnixDay()) + 1
}

func daysInMonth(year int, month time.Month) int {
	return time.Date(year, month+1, 0, 0, 0, 0, 0, time.UTC).Day()
}

func cmpInt(a, b int) int {
	switch {
	case a < b:
		return -1
	case a > b:
		return 1
	default:
		return 0
	}
}
