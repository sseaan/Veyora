package domain

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"sort"
	"strings"
)

// Device, game, session, operation and conflict identifiers are all RFC 4122
// version 4 UUIDs. Every client must generate them locally so records can be
// created fully offline; the server never assigns identifiers.

// NewID returns a random version 4 UUID in canonical lowercase form.
func NewID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		// crypto/rand failing is unrecoverable for identifier generation.
		panic("veyora: cannot read random bytes: " + err.Error())
	}
	b[6] = (b[6] & 0x0f) | 0x40 // version 4
	b[8] = (b[8] & 0x3f) | 0x80 // variant RFC 4122
	return formatUUID(b)
}

// IsUUID reports whether s is a canonical lowercase UUID.
func IsUUID(s string) bool {
	_, err := normalizeUUID(s)
	return err == nil && s == strings.ToLower(s)
}

// normalizeUUID validates a UUID and returns its canonical lowercase form.
// It accepts upper case input and the urn:uuid: prefix, and rejects any other
// spelling so that identifiers can never disagree about their own identity.
func normalizeUUID(s string) (string, error) {
	if s == "" {
		return "", fmt.Errorf("empty identifier")
	}
	trimmed := strings.ToLower(strings.TrimSpace(s))
	trimmed = strings.TrimPrefix(trimmed, "urn:uuid:")
	if trimmed != s && trimmed != strings.ToLower(strings.TrimSpace(s)) {
		return "", fmt.Errorf("identifier %q is not a UUID", s)
	}
	var hexOnly string
	switch len(trimmed) {
	case 36:
		for i, r := range trimmed {
			switch i {
			case 8, 13, 18, 23:
				if r != '-' {
					return "", fmt.Errorf("identifier %q is not a UUID", s)
				}
			default:
				if !isHex(r) {
					return "", fmt.Errorf("identifier %q is not a UUID", s)
				}
			}
		}
		hexOnly = strings.ReplaceAll(trimmed, "-", "")
	case 32:
		for _, r := range trimmed {
			if !isHex(r) {
				return "", fmt.Errorf("identifier %q is not a UUID", s)
			}
		}
		hexOnly = trimmed
	default:
		return "", fmt.Errorf("identifier %q is not a UUID", s)
	}
	var b [16]byte
	if _, err := hex.Decode(b[:], []byte(hexOnly)); err != nil {
		return "", fmt.Errorf("identifier %q is not a UUID", s)
	}
	return formatUUID(b), nil
}

// NormalizeUUID exposes canonicalization to callers that accept user or
// server input and want to reject malformed identifiers early.
func NormalizeUUID(s string) (string, error) { return normalizeUUID(s) }

func formatUUID(b [16]byte) string {
	var sb strings.Builder
	sb.Grow(36)
	for i, v := range b {
		switch i {
		case 4, 6, 8, 10:
			sb.WriteByte('-')
		}
		sb.WriteString(hex.EncodeToString([]byte{v}))
	}
	return sb.String()
}

func isHex(r rune) bool {
	return (r >= '0' && r <= '9') || (r >= 'a' && r <= 'f')
}

// SortIDs returns ids in ascending lexicographic order. Sorting UUID strings
// (never raw bytes) keeps ordering identical on every platform and avoids
// locale-sensitive comparisons.
func SortIDs(ids []string) []string {
	out := append([]string(nil), ids...)
	sort.Strings(out)
	return out
}
