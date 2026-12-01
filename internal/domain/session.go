package domain

import (
	"bytes"
	"encoding/json"
	"fmt"
	"strings"
	"time"
)

// PlaySession is one manually recorded play sitting. Sessions are the only
// source of date-aware playtime; imported platform totals never create
// sessions, so a Steam library import cannot fabricate a heatmap.
type PlaySession struct {
	ID     string `json:"id"`
	GameID string `json:"gameId"`
	// PlayedOn is the civil date the session is attributed to.
	PlayedOn Date `json:"playedOn"`
	// StartedAt/EndedAt are optional exact instants (RFC 3339, UTC).
	StartedAt *time.Time `json:"startedAt"`
	EndedAt   *time.Time `json:"endedAt"`
	// DurationSeconds must be positive; it is the authoritative length.
	DurationSeconds int64         `json:"durationSeconds"`
	PlatformName    *string       `json:"platformName"`
	Note            *string       `json:"note"`
	CreatedAt       time.Time     `json:"createdAt"`
	UpdatedAt       time.Time     `json:"updatedAt"`
	DeletedAt       *time.Time    `json:"deletedAt"`
	FieldVersions   FieldVersions `json:"fieldVersions"`
}

// SessionFieldNames lists every mutable field that can appear in a payload.
var SessionFieldNames = []string{
	"gameId", "playedOn", "startedAt", "endedAt", "durationSeconds",
	"platformName", "note", "deletedAt",
}

// MaxSessionDurationSeconds caps a single session at seven days, which catches
// typos such as a duration entered in seconds instead of minutes.
const MaxSessionDurationSeconds int64 = 7 * 24 * 60 * 60

// IsDeleted reports whether the session is tombstoned.
func (s *PlaySession) IsDeleted() bool { return s != nil && s.DeletedAt != nil }

// Validate enforces the plan's session constraints.
func (s *PlaySession) Validate() error {
	if _, err := NormalizeUUID(s.ID); err != nil {
		return fmt.Errorf("id: %w", err)
	}
	if _, err := NormalizeUUID(s.GameID); err != nil {
		return fmt.Errorf("gameId: %w", err)
	}
	if !s.PlayedOn.Valid() {
		return fmt.Errorf("playedOn: required and must be a valid date")
	}
	if s.DurationSeconds <= 0 {
		return fmt.Errorf("durationSeconds: must be greater than zero")
	}
	if s.DurationSeconds > MaxSessionDurationSeconds {
		return fmt.Errorf("durationSeconds: must be at most %d seconds", MaxSessionDurationSeconds)
	}
	if s.StartedAt != nil && s.EndedAt != nil {
		if !s.EndedAt.After(*s.StartedAt) {
			return fmt.Errorf("endedAt: must be later than startedAt")
		}
	}
	if s.EndedAt != nil && s.StartedAt == nil {
		return fmt.Errorf("startedAt: required when endedAt is set")
	}
	if s.StartedAt != nil {
		if s.StartedAt.IsZero() || s.StartedAt.After(time.Now().Add(48*time.Hour)) {
			return fmt.Errorf("startedAt: must be a real past or current instant")
		}
	}
	if s.PlatformName != nil {
		trimmed := strings.TrimSpace(*s.PlatformName)
		if trimmed == "" {
			return fmt.Errorf("platformName: must not be blank when present")
		}
		if len([]rune(trimmed)) > 64 {
			return fmt.Errorf("platformName: must be at most 64 characters")
		}
	}
	if s.Note != nil {
		if len([]rune(*s.Note)) > 2000 {
			return fmt.Errorf("note: must be at most 2000 characters")
		}
		if strings.ContainsFunc(*s.Note, isControlRune) {
			return fmt.Errorf("note: must not contain control characters")
		}
	}
	if s.CreatedAt.IsZero() {
		return fmt.Errorf("createdAt: required")
	}
	if s.UpdatedAt.Before(s.CreatedAt) {
		return fmt.Errorf("updatedAt: cannot be before createdAt")
	}
	for field, stamp := range s.FieldVersions {
		if err := stamp.Validate(); err != nil {
			return fmt.Errorf("fieldVersions.%s: %w", field, err)
		}
		if !containsString(SessionFieldNames, field) {
			return fmt.Errorf("fieldVersions: unknown field %q", field)
		}
	}
	return nil
}

// DurationMinutes renders the session length the way the UI shows it.
func (s *PlaySession) DurationMinutes() float64 {
	if s == nil {
		return 0
	}
	return float64(s.DurationSeconds) / 60
}

// PlaySessionFromJSON decodes a full session record and validates it.
func PlaySessionFromJSON(data []byte) (*PlaySession, error) {
	var s PlaySession
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&s); err != nil {
		return nil, fmt.Errorf("playSession: %w", err)
	}
	if s.FieldVersions == nil {
		s.FieldVersions = FieldVersions{}
	}
	if err := s.Validate(); err != nil {
		return nil, err
	}
	return &s, nil
}

// ValidateSessionTimes checks the optional time window without requiring a
// valid session, so the editor can validate fields as the user types.
func ValidateSessionTimes(startedAt, endedAt *time.Time) error {
	if startedAt == nil && endedAt != nil {
		return fmt.Errorf("endedAt: requires startedAt")
	}
	if startedAt != nil && endedAt != nil && !endedAt.After(*startedAt) {
		return fmt.Errorf("endedAt: must be later than startedAt")
	}
	return nil
}
