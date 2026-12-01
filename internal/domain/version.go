package domain

import (
	"encoding/json"
	"fmt"
	"strings"
)

// DeviceID identifies a single installation of a Veyora client. It is a
// lowercase UUID string and is created once per install.
type DeviceID string

// NormalizeDeviceID validates and canonicalizes a device identifier.
func NormalizeDeviceID(raw string) (DeviceID, error) {
	id, err := normalizeUUID(string(raw))
	if err != nil {
		return "", fmt.Errorf("deviceId: %w", err)
	}
	return DeviceID(id), nil
}

// VersionStamp is a per-field logical version: a Lamport counter plus the
// device that produced it.
//
// Ordering is total and platform independent:
//  1. the larger Counter is newer;
//  2. on equal counters the lexicographically larger DeviceID string wins.
//
// Stamps with equal counters from different devices are treated as concurrent
// edits: the fixed tie-break keeps the merge deterministic, and the losing
// value is preserved in a ConflictRecord so the user can recover it.
type VersionStamp struct {
	DeviceID DeviceID `json:"deviceId"`
	Counter  uint64   `json:"counter"`
}

// CompareVersion returns -1 if a is older than b, 0 if identical, 1 if newer.
func CompareVersion(a, b VersionStamp) int {
	switch {
	case a.Counter != b.Counter:
		if a.Counter < b.Counter {
			return -1
		}
		return 1
	case a.DeviceID != b.DeviceID:
		return strings.Compare(string(a.DeviceID), string(b.DeviceID))
	default:
		return 0
	}
}

// Concurrent reports whether two stamps represent simultaneous edits by
// different devices (equal logical time, different author).
func Concurrent(a, b VersionStamp) bool {
	return a.Counter == b.Counter && a.DeviceID != b.DeviceID
}

// Validate checks the stamp is well formed.
func (v VersionStamp) Validate() error {
	if v.DeviceID == "" {
		return fmt.Errorf("version stamp: deviceId is required")
	}
	if _, err := normalizeUUID(string(v.DeviceID)); err != nil {
		return fmt.Errorf("version stamp: %w", err)
	}
	if v.Counter == 0 {
		return fmt.Errorf("version stamp: counter must be >= 1")
	}
	return nil
}

// IsZero reports whether the stamp is unset.
func (v VersionStamp) IsZero() bool { return v.Counter == 0 && v.DeviceID == "" }

// LogicalClock is a Lamport counter for one device. Every write to a synced
// entity consumes one tick; observing a remote stamp raises the clock to at
// least that counter so later local edits sort after what we have seen.
type LogicalClock struct {
	device DeviceID
	value  uint64
}

// NewLogicalClock starts a clock at the highest counter already present in
// local field versions, which is what a fresh install needs after importing a
// remote snapshot.
func NewLogicalClock(device DeviceID, initial uint64) LogicalClock {
	return LogicalClock{device: device, value: initial}
}

// Tick consumes one logical tick and returns the stamp for the write.
func (c *LogicalClock) Tick() VersionStamp {
	c.value++
	return VersionStamp{DeviceID: c.device, Counter: c.value}
}

// Observe advances the clock past a stamp published by any device.
func (c *LogicalClock) Observe(s VersionStamp) {
	if s.Counter > c.value {
		c.value = s.Counter
	}
}

// Value returns the current counter.
func (c *LogicalClock) Value() uint64 { return c.value }

// Device returns the clock's author.
func (c *LogicalClock) Device() DeviceID { return c.device }

// FieldVersions maps a field name to the stamp of the write that produced the
// current value. Fields absent from the map were never written on this device
// chain and lose to any incoming stamp.
type FieldVersions map[string]VersionStamp

// Clone returns a deep copy.
func (f FieldVersions) Clone() FieldVersions {
	out := make(FieldVersions, len(f))
	for k, v := range f {
		out[k] = v
	}
	return out
}

// MaxCounter returns the highest counter in the map.
func (f FieldVersions) MaxCounter() uint64 {
	var max uint64
	for _, v := range f {
		if v.Counter > max {
			max = v.Counter
		}
	}
	return max
}

// MarshalJSON produces an object keyed by field name.
func (f FieldVersions) MarshalJSON() ([]byte, error) {
	type alias map[string]VersionStamp
	if f == nil {
		return []byte("{}"), nil
	}
	return json.Marshal(alias(f))
}

// UnmarshalJSON accepts an object keyed by field name. A null body decodes to
// an empty map so clients never have to nil-check.
func (f *FieldVersions) UnmarshalJSON(b []byte) error {
	trimmed := strings.TrimSpace(string(b))
	if trimmed == "" || trimmed == "null" {
		*f = FieldVersions{}
		return nil
	}
	type alias map[string]VersionStamp
	out := alias{}
	if err := json.Unmarshal(b, &out); err != nil {
		return err
	}
	*f = FieldVersions(out)
	return nil
}

// SyncCursor is a vector of per-device stream positions: for each device it
// records the highest sequence number whose operations have already been
// applied locally. A cursor is portable across the HTTP, S3 and WebDAV
// backends, which is what makes the three transports interchangeable.
type SyncCursor map[DeviceID]uint64

// Sequence returns the stored position for a device (0 when unseen).
func (c SyncCursor) Sequence(device DeviceID) uint64 {
	if c == nil {
		return 0
	}
	return c[device]
}

// Advance moves the cursor forward for a device; it never moves backwards.
func (c SyncCursor) Advance(device DeviceID, sequence uint64) {
	if c[device] >= sequence {
		return
	}
	c[device] = sequence
}

// Clone returns a deep copy.
func (c SyncCursor) Clone() SyncCursor {
	out := make(SyncCursor, len(c))
	for k, v := range c {
		out[k] = v
	}
	return out
}

// Merge takes the per-device maximum of two cursors.
func (c SyncCursor) Merge(other SyncCursor) SyncCursor {
	out := c.Clone()
	if out == nil {
		out = SyncCursor{}
	}
	for device, seq := range other {
		out.Advance(device, seq)
	}
	return out
}

// MarshalJSON emits the cursor as a JSON object of deviceId -> sequence.
func (c SyncCursor) MarshalJSON() ([]byte, error) {
	if c == nil {
		return []byte("{}"), nil
	}
	out := make(map[string]uint64, len(c))
	for device, seq := range c {
		out[string(device)] = seq
	}
	return json.Marshal(out)
}

// UnmarshalJSON decodes a deviceId -> sequence object.
func (c *SyncCursor) UnmarshalJSON(b []byte) error {
	trimmed := strings.TrimSpace(string(b))
	if trimmed == "" || trimmed == "null" {
		*c = SyncCursor{}
		return nil
	}
	raw := map[string]uint64{}
	if err := json.Unmarshal(b, &raw); err != nil {
		return err
	}
	out := make(SyncCursor, len(raw))
	for device, seq := range raw {
		out[DeviceID(device)] = seq
	}
	*c = out
	return nil
}
