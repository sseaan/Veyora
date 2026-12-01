package domain

import (
	"encoding/json"
	"fmt"
	"strings"
	"time"
)

// ValidatePayload checks every payload field in isolation.
//
// A payload is only a partial update, so cross-field rules (completed status
// requires a completion date) are enforced on the merged entity, not here. The
// server uses this to reject malformed data before it reaches other devices,
// while staying agnostic about the entity's full state.
func ValidatePayload(entityType EntityType, payload map[string]json.RawMessage) *Error {
	if len(payload) == 0 {
		return ValidationError(map[string]string{"payload": "at least one field is required"})
	}
	fields := map[string]string{}
	for field, raw := range payload {
		if !containsString(entityType.FieldNames(), field) {
			// Forward compatibility: unknown fields are stored and re-published
			// untouched, so they must not be rejected here.
			continue
		}
		if err := validateFieldValue(entityType, field, raw); err != nil {
			fields[field] = err.Error()
		}
	}
	if len(fields) > 0 {
		return ValidationError(fields)
	}
	return nil
}

func validateFieldValue(entityType EntityType, field string, raw json.RawMessage) error {
	switch entityType {
	case EntityGame:
		return validateGameFieldValue(field, raw)
	case EntitySession:
		return validateSessionFieldValue(field, raw)
	default:
		return fmt.Errorf("unknown entity type")
	}
}

func validateGameFieldValue(field string, raw json.RawMessage) error {
	switch field {
	case "title":
		s, err := requireString(raw)
		if err != nil {
			return err
		}
		return ValidateTitle(*s)
	case "normalizedTitle":
		s, err := requireString(raw)
		if err != nil {
			return err
		}
		if *s != NormalizeTitle(*s) {
			return fmt.Errorf("must already be normalized")
		}
		return nil
	case "status":
		s, err := requireString(raw)
		if err != nil {
			return err
		}
		if !GameStatus(*s).Valid() {
			return fmt.Errorf("unknown status %q", *s)
		}
		return nil
	case "source":
		s, err := requireString(raw)
		if err != nil {
			return err
		}
		if !GameSource(*s).Valid() {
			return fmt.Errorf("unknown source %q", *s)
		}
		return nil
	case "sourceGameId":
		_, err := DecodeStringField(raw)
		return err
	case "coverURL", "coverArtURL", "heroArtURL", "artworkSourceURL":
		if isJSONNull(raw) {
			return nil
		}
		s, err := requireString(raw)
		if err != nil {
			return err
		}
		if len(*s) > 2048 {
			return fmt.Errorf("too long")
		}
		if !strings.HasPrefix(*s, "https://") && !strings.HasPrefix(*s, "http://") {
			return fmt.Errorf("must be an http(s) URL")
		}
		return nil
	case "artworkAttribution":
		if isJSONNull(raw) {
			return nil
		}
		s, err := requireString(raw)
		if err != nil {
			return err
		}
		if len([]rune(*s)) > 200 {
			return fmt.Errorf("at most 200 characters")
		}
		return nil
	case "platformNames", "tags", "genres":
		list, err := requireStringArray(raw)
		if err != nil {
			return err
		}
		if field != "platformNames" {
			if len(list) > 64 {
				return fmt.Errorf("at most 64 entries")
			}
		}
		for _, s := range list {
			if strings.TrimSpace(s) == "" {
				return fmt.Errorf("entries must not be blank")
			}
			if len([]rune(s)) > 64 {
				return fmt.Errorf("entries must be at most 64 characters")
			}
		}
		if field == "platformNames" && len(list) > 16 {
			return fmt.Errorf("at most 16 entries")
		}
		return nil
	case "rating":
		if isJSONNull(raw) {
			return nil
		}
		var v float64
		if err := json.Unmarshal(raw, &v); err != nil {
			return fmt.Errorf("expected a number or null")
		}
		return ValidateRating(&v)
	case "releaseYear":
		if isJSONNull(raw) {
			return nil
		}
		var v int
		if err := json.Unmarshal(raw, &v); err != nil {
			return fmt.Errorf("expected an integer or null")
		}
		if v < 1950 || v > 2200 {
			return fmt.Errorf("must be between 1950 and 2200")
		}
		return nil
	case "startedAt", "completedAt":
		if isJSONNull(raw) {
			return nil
		}
		var d Date
		if err := json.Unmarshal(raw, &d); err != nil {
			return err
		}
		if !d.Valid() {
			return fmt.Errorf("invalid date")
		}
		return nil
	case "notes":
		if isJSONNull(raw) {
			return nil
		}
		s, err := requireString(raw)
		if err != nil {
			return err
		}
		if len([]rune(*s)) > 5000 {
			return fmt.Errorf("must be at most 5000 characters")
		}
		if strings.ContainsFunc(*s, isControlRune) {
			return fmt.Errorf("must not contain control characters")
		}
		return nil
	case "importedPlaytimeSeconds":
		var v int64
		if err := json.Unmarshal(raw, &v); err != nil {
			return fmt.Errorf("expected an integer")
		}
		if v < 0 {
			return fmt.Errorf("must not be negative")
		}
		return nil
	case "deletedAt":
		return validateNullableTimestamp(raw)
	default:
		return fmt.Errorf("unknown field")
	}
}

func validateSessionFieldValue(field string, raw json.RawMessage) error {
	switch field {
	case "gameId":
		s, err := requireString(raw)
		if err != nil {
			return err
		}
		_, err = NormalizeUUID(*s)
		return err
	case "playedOn":
		var d Date
		if err := json.Unmarshal(raw, &d); err != nil {
			return err
		}
		if !d.Valid() {
			return fmt.Errorf("invalid date")
		}
		return nil
	case "startedAt", "endedAt":
		if isJSONNull(raw) {
			return nil
		}
		var t time.Time
		if err := json.Unmarshal(raw, &t); err != nil {
			return fmt.Errorf("expected an RFC 3339 timestamp or null")
		}
		if t.IsZero() {
			return fmt.Errorf("invalid timestamp")
		}
		return nil
	case "durationSeconds":
		var v int64
		if err := json.Unmarshal(raw, &v); err != nil {
			return fmt.Errorf("expected an integer")
		}
		if v <= 0 {
			return fmt.Errorf("must be greater than zero")
		}
		if v > MaxSessionDurationSeconds {
			return fmt.Errorf("must be at most %d seconds", MaxSessionDurationSeconds)
		}
		return nil
	case "platformName":
		if isJSONNull(raw) {
			return nil
		}
		s, err := requireString(raw)
		if err != nil {
			return err
		}
		if strings.TrimSpace(*s) == "" {
			return fmt.Errorf("must not be blank when present")
		}
		if len([]rune(*s)) > 64 {
			return fmt.Errorf("must be at most 64 characters")
		}
		return nil
	case "note":
		if isJSONNull(raw) {
			return nil
		}
		s, err := requireString(raw)
		if err != nil {
			return err
		}
		if len([]rune(*s)) > 2000 {
			return fmt.Errorf("must be at most 2000 characters")
		}
		return nil
	case "deletedAt":
		return validateNullableTimestamp(raw)
	default:
		return fmt.Errorf("unknown field")
	}
}

func validateNullableTimestamp(raw json.RawMessage) error {
	if isJSONNull(raw) {
		return nil
	}
	var t time.Time
	if err := json.Unmarshal(raw, &t); err != nil {
		return fmt.Errorf("expected an RFC 3339 timestamp or null")
	}
	if t.IsZero() {
		return fmt.Errorf("invalid timestamp")
	}
	return nil
}

func requireString(raw json.RawMessage) (*string, error) {
	if isJSONNull(raw) {
		return nil, fmt.Errorf("must not be null")
	}
	var s string
	if err := json.Unmarshal(raw, &s); err != nil {
		return nil, fmt.Errorf("expected a string")
	}
	return &s, nil
}

func requireStringArray(raw json.RawMessage) ([]string, error) {
	if isJSONNull(raw) {
		return nil, fmt.Errorf("must not be null")
	}
	var list []string
	if err := json.Unmarshal(raw, &list); err != nil {
		return nil, fmt.Errorf("expected an array of strings")
	}
	return list, nil
}
