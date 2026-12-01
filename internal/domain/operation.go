package domain

import (
	"encoding/json"
	"fmt"
	"sort"
	"strings"
	"time"
)

// SchemaVersion is the version of the sync wire model described by
// /contracts/sync. A server rejects batches from a newer major schema instead
// of guessing at semantics it does not understand.
const SchemaVersion = 1

// EntityType discriminates the synced entity kinds.
type EntityType string

const (
	EntityGame    EntityType = "game"
	EntitySession EntityType = "playSession"
)

// Valid reports whether the entity type is known.
func (e EntityType) Valid() bool { return e == EntityGame || e == EntitySession }

// FieldNames returns the mutable field list for the entity type.
func (e EntityType) FieldNames() []string {
	switch e {
	case EntityGame:
		return GameFieldNames
	case EntitySession:
		return SessionFieldNames
	default:
		return nil
	}
}

// Operation is the kind of change a client publishes.
type Operation string

const (
	OpCreate Operation = "create"
	OpUpdate Operation = "update"
	OpDelete Operation = "delete"
)

// Valid reports whether the operation is known.
func (o Operation) Valid() bool {
	return o == OpCreate || o == OpUpdate || o == OpDelete
}

// ChangeOperation is one idempotent unit of sync work.
//
// Sequence is assigned by the authoring device as a per-device monotonically
// increasing counter (starting at 1). Cursors are per-device high-water marks,
// so a device can publish in any order relative to other devices and no global
// ordering service is required.
type ChangeOperation struct {
	OpID          string                     `json:"opId"`
	DeviceID      DeviceID                   `json:"deviceId"`
	Sequence      uint64                     `json:"sequence"`
	EntityType    EntityType                 `json:"entityType"`
	EntityID      string                     `json:"entityId"`
	Operation     Operation                  `json:"operation"`
	Payload       map[string]json.RawMessage `json:"payload"`
	FieldVersions FieldVersions              `json:"fieldVersions"`
	CreatedAt     time.Time                  `json:"createdAt"`
	SchemaVersion int                        `json:"schemaVersion"`
}

// Validate checks the operation is self-consistent and safe to apply.
func (op *ChangeOperation) Validate() error {
	if _, err := NormalizeUUID(op.OpID); err != nil {
		return fmt.Errorf("opId: %w", err)
	}
	if op.DeviceID == "" {
		return fmt.Errorf("deviceId: required")
	}
	if _, err := normalizeUUID(string(op.DeviceID)); err != nil {
		return fmt.Errorf("deviceId: %w", err)
	}
	if op.DeviceID != DeviceID(strings.ToLower(string(op.DeviceID))) {
		return fmt.Errorf("deviceId: must be lowercase")
	}
	if op.Sequence == 0 {
		return fmt.Errorf("sequence: must be >= 1")
	}
	if !op.EntityType.Valid() {
		return fmt.Errorf("entityType: unknown value %q", op.EntityType)
	}
	if _, err := NormalizeUUID(op.EntityID); err != nil {
		return fmt.Errorf("entityId: %w", err)
	}
	if !op.Operation.Valid() {
		return fmt.Errorf("operation: unknown value %q", op.Operation)
	}
	if op.CreatedAt.IsZero() {
		return fmt.Errorf("createdAt: required")
	}
	if op.SchemaVersion != SchemaVersion {
		return fmt.Errorf("schemaVersion: expected %d, got %d", SchemaVersion, op.SchemaVersion)
	}
	if op.Operation == OpDelete {
		if len(op.Payload) > 0 {
			return fmt.Errorf("payload: delete operations must not carry a payload")
		}
		return nil
	}
	if len(op.Payload) == 0 {
		return fmt.Errorf("payload: at least one field is required")
	}
	allowed := op.EntityType.FieldNames()
	for field, raw := range op.Payload {
		// Unknown fields are accepted on purpose: a newer client may write
		// fields this build does not model yet, and dropping or rejecting them
		// would destroy data during a rolling upgrade.
		stamp, ok := op.FieldVersions[field]
		if !ok {
			return fmt.Errorf("fieldVersions: missing version for payload field %q", field)
		}
		if err := stamp.Validate(); err != nil {
			return fmt.Errorf("fieldVersions.%s: %w", field, err)
		}
		if stamp.DeviceID != op.DeviceID {
			return fmt.Errorf("fieldVersions.%s: author must be the operation device", field)
		}
		if stamp.Counter > op.Sequence {
			return fmt.Errorf("fieldVersions.%s: counter must not exceed the operation sequence", field)
		}
		if len(raw) == 0 {
			return fmt.Errorf("payload.%s: missing value", field)
		}
		if containsString(allowed, field) {
			if err := validateFieldValue(op.EntityType, field, raw); err != nil {
				return fmt.Errorf("payload.%s: %w", field, err)
			}
		}
	}
	if op.Operation == OpCreate {
		if op.EntityType == EntityGame {
			// A create must carry the fields the full record requires, otherwise
			// every reader would have to tolerate a half-formed entity.
			for _, field := range []string{"title", "source", "status", "platformNames"} {
				if _, ok := op.Payload[field]; !ok {
					return fmt.Errorf("payload.%s: required on create", field)
				}
			}
		} else {
			if _, ok := op.Payload["gameId"]; !ok {
				return fmt.Errorf("payload.gameId: required on create")
			}
			if _, ok := op.Payload["playedOn"]; !ok {
				return fmt.Errorf("payload.playedOn: required on create")
			}
			if _, ok := op.Payload["durationSeconds"]; !ok {
				return fmt.Errorf("payload.durationSeconds: required on create")
			}
		}
	}
	return nil
}

// CanonicalPayload returns the payload with sorted keys and normalized values,
// used for change detection and conflict comparisons.
func (op *ChangeOperation) CanonicalPayload() (map[string]string, error) {
	out := make(map[string]string, len(op.Payload))
	for field, raw := range op.Payload {
		canonical, err := CanonicalJSON(raw)
		if err != nil {
			return nil, fmt.Errorf("payload.%s: %w", field, err)
		}
		out[field] = canonical
	}
	return out, nil
}

// ChangeBatch is the unit a client uploads. A batch only ever contains
// operations authored by one device so that per-device sequences stay
// non-decreasing without cross-device coordination.
type ChangeBatch struct {
	SchemaVersion int               `json:"schemaVersion"`
	DeviceID      DeviceID          `json:"deviceId"`
	Operations    []ChangeOperation `json:"operations"`
}

// Validate checks batch-level invariants: one author, strict sequence order,
// unique op ids.
func (b *ChangeBatch) Validate(maxOperations int) error {
	if b.SchemaVersion != SchemaVersion {
		return fmt.Errorf("schemaVersion: expected %d, got %d", SchemaVersion, b.SchemaVersion)
	}
	if b.DeviceID == "" {
		return fmt.Errorf("deviceId: required")
	}
	if len(b.Operations) == 0 {
		return fmt.Errorf("operations: batch is empty")
	}
	if maxOperations > 0 && len(b.Operations) > maxOperations {
		return fmt.Errorf("operations: batch exceeds the %d operation limit", maxOperations)
	}
	seen := make(map[string]struct{}, len(b.Operations))
	lastSequence := uint64(0)
	for i := range b.Operations {
		op := &b.Operations[i]
		if err := op.Validate(); err != nil {
			return fmt.Errorf("operations[%d]: %w", i, err)
		}
		if op.DeviceID != b.DeviceID {
			return fmt.Errorf("operations[%d]: deviceId does not match the batch author", i)
		}
		if op.Sequence <= lastSequence {
			return fmt.Errorf("operations[%d]: sequence must strictly increase within a batch", i)
		}
		lastSequence = op.Sequence
		if _, dup := seen[op.OpID]; dup {
			return fmt.Errorf("operations[%d]: duplicate opId in batch", i)
		}
		seen[op.OpID] = struct{}{}
	}
	return nil
}

// Device describes a client installation known to a sync backend.
type Device struct {
	DeviceID    DeviceID  `json:"deviceId"`
	DisplayName string    `json:"displayName"`
	Platform    string    `json:"platform"`
	LastSeenAt  time.Time `json:"lastSeenAt"`
}

// DevicePlatform values.
const (
	PlatformMacOS     = "macos"
	PlatformHarmonyOS = "harmonyos"
)

// Validate checks a device registration.
func (d *Device) Validate() error {
	if _, err := normalizeUUID(string(d.DeviceID)); err != nil {
		return fmt.Errorf("deviceId: %w", err)
	}
	if strings.TrimSpace(d.DisplayName) == "" {
		return fmt.Errorf("displayName: required")
	}
	if len([]rune(d.DisplayName)) > 80 {
		return fmt.Errorf("displayName: must be at most 80 characters")
	}
	if d.Platform != PlatformMacOS && d.Platform != PlatformHarmonyOS {
		return fmt.Errorf("platform: must be %q or %q", PlatformMacOS, PlatformHarmonyOS)
	}
	return nil
}

// ConflictResolution records what the user did with a detected conflict.
type ConflictResolution string

const (
	ResolutionUnresolved ConflictResolution = "unresolved"
	ResolutionKeptLocal  ConflictResolution = "keptLocal"
	ResolutionKeptRemote ConflictResolution = "keptRemote"
	ResolutionMerged     ConflictResolution = "merged"
)

// Valid reports whether the resolution is known.
func (r ConflictResolution) Valid() bool {
	switch r {
	case ResolutionUnresolved, ResolutionKeptLocal, ResolutionKeptRemote, ResolutionMerged:
		return true
	}
	return false
}

// ConflictRecord preserves the losing value of a concurrent field edit so the
// user can review or restore it. Conflicts are stored locally only.
type ConflictRecord struct {
	ID            string             `json:"id"`
	EntityType    EntityType         `json:"entityType"`
	EntityID      string             `json:"entityId"`
	Field         string             `json:"field"`
	LocalValue    json.RawMessage    `json:"localValue"`
	RemoteValue   json.RawMessage    `json:"remoteValue"`
	Winner        string             `json:"winner"`
	LocalVersion  VersionStamp       `json:"localVersion"`
	RemoteVersion VersionStamp       `json:"remoteVersion"`
	Resolution    ConflictResolution `json:"resolution"`
	CreatedAt     time.Time          `json:"createdAt"`
}

// Engine error codes. They are part of the public contract: clients switch on
// the code, never on the human-readable message.
const (
	CodeUnauthorized       = "unauthorized"
	CodeForbidden          = "forbidden"
	CodeNotFound           = "not_found"
	CodeInvalidRequest     = "invalid_request"
	CodeValidationFailed   = "validation_failed"
	CodeSchemaUnsupported  = "schema_unsupported"
	CodeSequenceConflict   = "sequence_conflict"
	CodeBatchTooLarge      = "batch_too_large"
	CodeRateLimited        = "rate_limited"
	CodeConflict           = "conflict"
	CodeCursorStale        = "cursor_stale"
	CodeInternal           = "internal_error"
	CodeUnavailable        = "unavailable"
	CodeDecryptionFailed   = "decryption_failed"
	CodeIntegrityFailed    = "integrity_failed"
	CodePreconditionFailed = "precondition_failed"
	CodeAlreadyExists      = "already_exists"
)

// Error is a typed, transport-independent error. Transports map it onto HTTP
// status codes, S3 error responses or WebDAV status codes.
type Error struct {
	Code      string            `json:"code"`
	Message   string            `json:"message"`
	Fields    map[string]string `json:"fields,omitempty"`
	Retryable bool              `json:"retryable,omitempty"`
}

// Error implements the error interface.
func (e *Error) Error() string {
	if e == nil {
		return ""
	}
	return e.Code + ": " + e.Message
}

// NewError builds a typed error.
func NewError(code, message string) *Error {
	return &Error{Code: code, Message: message}
}

// ValidationError converts field-level validation failures into a typed error.
func ValidationError(fields map[string]string) *Error {
	message := "validation failed"
	if len(fields) > 0 {
		keys := make([]string, 0, len(fields))
		for k := range fields {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		parts := make([]string, 0, len(keys))
		for _, k := range keys {
			parts = append(parts, k+": "+fields[k])
		}
		message = strings.Join(parts, "; ")
	}
	return &Error{Code: CodeValidationFailed, Message: message, Fields: fields}
}

// AsError extracts a typed error, wrapping unknowns as internal errors.
func AsError(err error) *Error {
	if err == nil {
		return nil
	}
	if typed, ok := err.(*Error); ok {
		return typed
	}
	return &Error{Code: CodeInternal, Message: err.Error()}
}
