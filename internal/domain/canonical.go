package domain

import (
	"bytes"
	"encoding/json"
	"fmt"
	"strings"
)

// CanonicalJSON re-encodes arbitrary JSON with sorted object keys, no
// insignificant whitespace and preserved number literals.
//
// Cross-platform conflict detection compares values byte for byte. Without a
// canonical form, `{"a":1,"b":2}` and `{"b":2,"a":1}` would look like different
// values and produce phantom conflicts. Go's json.Marshal already sorts map
// keys, and json.Number keeps `1.0` from being rewritten as `1`.
func CanonicalJSON(raw []byte) (string, error) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 {
		return "", fmt.Errorf("empty JSON value")
	}
	dec := json.NewDecoder(bytes.NewReader(trimmed))
	dec.UseNumber()
	var value any
	if err := dec.Decode(&value); err != nil {
		return "", fmt.Errorf("invalid JSON: %w", err)
	}
	if dec.More() {
		return "", fmt.Errorf("invalid JSON: trailing content")
	}
	encoded, err := json.Marshal(value)
	if err != nil {
		return "", err
	}
	return string(encoded), nil
}

// JSONEqual reports whether two JSON values are semantically identical.
func JSONEqual(a, b []byte) (bool, error) {
	ca, err := CanonicalJSON(a)
	if err != nil {
		return false, err
	}
	cb, err := CanonicalJSON(b)
	if err != nil {
		return false, err
	}
	return ca == cb, nil
}

// CompactRawJSON returns raw JSON with surrounding whitespace removed and
// internal whitespace collapsed by a round-trip through encoding/json.
func CompactRawJSON(raw []byte) (json.RawMessage, error) {
	var buf bytes.Buffer
	if err := json.Compact(&buf, raw); err != nil {
		return nil, fmt.Errorf("invalid JSON: %w", err)
	}
	out := buf.Bytes()
	if !json.Valid(out) {
		return nil, fmt.Errorf("invalid JSON")
	}
	return json.RawMessage(out), nil
}

// DecodeStringField reads a JSON string, returning nil for an explicit null.
func DecodeStringField(raw json.RawMessage) (*string, error) {
	if isJSONNull(raw) {
		return nil, nil
	}
	var s string
	if err := json.Unmarshal(raw, &s); err != nil {
		return nil, fmt.Errorf("expected a string")
	}
	return &s, nil
}

// FieldString renders an optional string field for logs and messages.
func FieldString(v *string) string {
	if v == nil {
		return "<null>"
	}
	return *v
}

// isJSONNull reports whether the raw value is the JSON literal null.
func isJSONNull(raw []byte) bool {
	return strings.TrimSpace(string(raw)) == "null"
}
