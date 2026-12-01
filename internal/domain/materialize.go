package domain

import (
	"encoding/json"
	"fmt"
	"sort"
	"time"
)

// EntityRecord is the materialized, schema-tolerant form of a synced entity:
// a set of field values plus the version stamp that produced each one.
//
// Keeping the payload as raw JSON instead of a typed struct means a client that
// is one schema version behind preserves fields it does not understand and
// writes them back on the next push instead of silently dropping them.
type EntityRecord struct {
	Type      EntityType                 `json:"entityType"`
	ID        string                     `json:"id"`
	Fields    map[string]json.RawMessage `json:"fields"`
	Versions  FieldVersions              `json:"fieldVersions"`
	CreatedAt time.Time                  `json:"createdAt"`
	UpdatedAt time.Time                  `json:"updatedAt"`
}

// DeletedAt returns the tombstone timestamp, if any.
func (r *EntityRecord) DeletedAt() *time.Time {
	raw, ok := r.Fields["deletedAt"]
	if !ok || isJSONNull(raw) {
		return nil
	}
	var t time.Time
	if err := json.Unmarshal(raw, &t); err != nil {
		return nil
	}
	return &t
}

// IsDeleted reports whether the record is tombstoned.
func (r *EntityRecord) IsDeleted() bool { return r.DeletedAt() != nil }

// Clone returns a deep copy.
func (r *EntityRecord) Clone() *EntityRecord {
	if r == nil {
		return nil
	}
	fields := make(map[string]json.RawMessage, len(r.Fields))
	for k, v := range r.Fields {
		fields[k] = append(json.RawMessage(nil), v...)
	}
	return &EntityRecord{
		Type:      r.Type,
		ID:        r.ID,
		Fields:    fields,
		Versions:  r.Versions.Clone(),
		CreatedAt: r.CreatedAt,
		UpdatedAt: r.UpdatedAt,
	}
}

// Game decodes the record into a full typed game. Unknown fields are ignored,
// derived fields are recomputed, and missing fields fall back to defaults.
func (r *EntityRecord) Game() (*Game, error) {
	if r.Type != EntityGame {
		return nil, fmt.Errorf("record is a %s, not a game", r.Type)
	}
	doc := map[string]json.RawMessage{}
	for k, v := range defaultGameFieldValues() {
		doc[k] = v
	}
	for k, v := range r.Fields {
		doc[k] = v
	}
	var g Game
	if err := unmarshalDoc(doc, r, &g); err != nil {
		return nil, err
	}
	g.NormalizedTitle = NormalizeTitle(g.Title)
	if err := g.Validate(); err != nil {
		return nil, err
	}
	return &g, nil
}

// PlaySession decodes the record into a full typed session.
func (r *EntityRecord) PlaySession() (*PlaySession, error) {
	if r.Type != EntitySession {
		return nil, fmt.Errorf("record is a %s, not a play session", r.Type)
	}
	doc := map[string]json.RawMessage{}
	for k, v := range defaultSessionFieldValues() {
		doc[k] = v
	}
	for k, v := range r.Fields {
		doc[k] = v
	}
	var s PlaySession
	if err := unmarshalDoc(doc, r, &s); err != nil {
		return nil, err
	}
	if err := s.Validate(); err != nil {
		return nil, err
	}
	return &s, nil
}

func unmarshalDoc(doc map[string]json.RawMessage, rec *EntityRecord, out any) error {
	doc["id"] = mustJSON(rec.ID)
	doc["createdAt"] = mustJSON(rec.CreatedAt)
	doc["updatedAt"] = mustJSON(rec.UpdatedAt)
	doc["fieldVersions"] = mustJSON(rec.Versions)
	blob, err := json.Marshal(doc)
	if err != nil {
		return err
	}
	if err := json.Unmarshal(blob, out); err != nil {
		return fmt.Errorf("decode %s %s: %w", rec.Type, rec.ID, err)
	}
	return nil
}

// ApplyOutcome reports what a single operation did.
type ApplyOutcome struct {
	OpID      string
	Duplicate bool
	Created   bool
	Changed   []string
	Conflicts []ConflictRecord
}

// ApplyResult summarises a batch.
type ApplyResult struct {
	Applied    int
	Duplicates int
	Changed    map[EntityType]int
	Conflicts  []ConflictRecord
}

// Materializer applies change operations to an in-memory entity set. It is the
// reference merge implementation: the macOS and HarmonyOS clients must produce
// identical state from the same operation stream, and the shared fixtures in
// /tests/fixtures/sync assert exactly that.
type Materializer struct {
	clock     LogicalClock
	games     map[string]*EntityRecord
	sessions  map[string]*EntityRecord
	applied   map[string]struct{}
	conflicts []ConflictRecord
	cursor    SyncCursor
}

// NewMaterializer creates an empty materializer for a device.
func NewMaterializer(device DeviceID) *Materializer {
	return &Materializer{
		clock:    NewLogicalClock(device, 0),
		games:    map[string]*EntityRecord{},
		sessions: map[string]*EntityRecord{},
		applied:  map[string]struct{}{},
		cursor:   SyncCursor{},
	}
}

// Clock exposes the logical clock so callers can author new operations.
func (m *Materializer) Clock() *LogicalClock { return &m.clock }

// Cursor returns the applied-stream position.
func (m *Materializer) Cursor() SyncCursor { return m.cursor.Clone() }

// SetCursor replaces the cursor, used after restoring a snapshot that already
// records which streams were consumed.
func (m *Materializer) SetCursor(cursor SyncCursor) { m.cursor = cursor.Clone() }

// Conflicts returns detected conflicts in creation order.
func (m *Materializer) Conflicts() []ConflictRecord {
	return append([]ConflictRecord(nil), m.conflicts...)
}

// Game returns a materialized game, or nil when unknown.
func (m *Materializer) Game(id string) *EntityRecord { return m.games[id].Clone() }

// Session returns a materialized session, or nil when unknown.
func (m *Materializer) Session(id string) *EntityRecord { return m.sessions[id].Clone() }

// Entities returns live (non-tombstoned) records of a type, sorted by id.
func (m *Materializer) Entities(t EntityType) []*EntityRecord {
	src := m.games
	if t == EntitySession {
		src = m.sessions
	}
	out := make([]*EntityRecord, 0, len(src))
	for _, rec := range src {
		out = append(out, rec.Clone())
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out
}

// Apply merges one operation. It never returns an error for duplicate
// operations: re-delivering the same opId is a normal, expected event after a
// network failure.
func (m *Materializer) Apply(op ChangeOperation) (ApplyOutcome, error) {
	if err := op.Validate(); err != nil {
		return ApplyOutcome{OpID: op.OpID}, NewError(CodeValidationFailed, err.Error())
	}
	out := ApplyOutcome{OpID: op.OpID}
	if _, ok := m.applied[op.OpID]; ok {
		out.Duplicate = true
		return out, nil
	}

	payload := op.Payload
	versions := op.FieldVersions
	if op.Operation == OpDelete {
		// A delete op carries no payload: the tombstone value and its version
		// are implied by the operation itself so two clients cannot disagree
		// about when the record was removed.
		payload = map[string]json.RawMessage{"deletedAt": mustJSON(op.CreatedAt)}
		versions = FieldVersions{"deletedAt": {DeviceID: op.DeviceID, Counter: op.Sequence}}
	}

	target := m.games
	if op.EntityType == EntitySession {
		target = m.sessions
	}
	rec, existed := target[op.EntityID]
	if !existed {
		rec = &EntityRecord{
			Type:      op.EntityType,
			ID:        op.EntityID,
			Fields:    defaultFieldValues(op.EntityType),
			Versions:  FieldVersions{},
			CreatedAt: op.CreatedAt,
			UpdatedAt: op.CreatedAt,
		}
		target[op.EntityID] = rec
		out.Created = true
	}
	if op.CreatedAt.Before(rec.CreatedAt) {
		rec.CreatedAt = op.CreatedAt
	}

	// Merge in a deterministic field order so conflict records are produced in
	// the same order on every device.
	fields := make([]string, 0, len(payload))
	for field := range payload {
		fields = append(fields, field)
	}
	sort.Strings(fields)

	for _, field := range fields {
		raw := payload[field]
		incoming := versions[field]
		if incoming.IsZero() {
			return out, NewError(CodeValidationFailed, fmt.Sprintf("fieldVersions: missing version for %q", field))
		}
		// Unknown fields are accepted and stored verbatim; only fields this build
		// models are checked against their contract.
		if containsString(op.EntityType.FieldNames(), field) {
			if err := validateFieldValue(op.EntityType, field, raw); err != nil {
				return out, ValidationError(map[string]string{field: err.Error()})
			}
		}
		canonical, err := CompactRawJSON(raw)
		if err != nil {
			return out, ValidationError(map[string]string{field: err.Error()})
		}
		existing, hasExisting := rec.Fields[field]
		existingStamp, hasStamp := rec.Versions[field]

		if !hasExisting && !hasStamp {
			rec.Fields[field] = canonical
			rec.Versions[field] = incoming
			out.Changed = append(out.Changed, field)
			m.clock.Observe(incoming)
			continue
		}

		comparison := CompareVersion(incoming, existingStamp)
		sameValue := false
		if hasExisting {
			sameValue, _ = JSONEqual(existing, canonical)
		}
		if comparison > 0 {
			if Concurrent(incoming, existingStamp) && hasExisting && !sameValue {
				out.Conflicts = append(out.Conflicts, m.newConflict(op, field, existing, canonical, existingStamp, incoming, "remote"))
			}
			rec.Fields[field] = canonical
			rec.Versions[field] = incoming
			out.Changed = append(out.Changed, field)
			m.clock.Observe(incoming)
			continue
		}
		if comparison < 0 && Concurrent(incoming, existingStamp) && hasExisting && !sameValue {
			out.Conflicts = append(out.Conflicts, m.newConflict(op, field, existing, canonical, existingStamp, incoming, "local"))
		}
		m.clock.Observe(incoming)
	}

	if op.CreatedAt.After(rec.UpdatedAt) {
		rec.UpdatedAt = op.CreatedAt
	}
	m.applied[op.OpID] = struct{}{}
	m.cursor.Advance(op.DeviceID, op.Sequence)
	m.conflicts = append(m.conflicts, out.Conflicts...)
	return out, nil
}

// ApplyBatch merges every operation in order. A single malformed operation
// aborts the batch; the caller decides whether to retry field by field.
func (m *Materializer) ApplyBatch(batch ChangeBatch) (ApplyResult, error) {
	result := ApplyResult{Changed: map[EntityType]int{}}
	if err := batch.Validate(0); err != nil {
		return result, NewError(CodeValidationFailed, err.Error())
	}
	for _, op := range batch.Operations {
		out, err := m.Apply(op)
		if err != nil {
			return result, err
		}
		if out.Duplicate {
			result.Duplicates++
			continue
		}
		result.Applied++
		result.Changed[op.EntityType] += len(out.Changed)
		result.Conflicts = append(result.Conflicts, out.Conflicts...)
	}
	return result, nil
}

// ResolveConflict marks a conflict as handled by the user.
func (m *Materializer) ResolveConflict(id string, resolution ConflictResolution) error {
	if !resolution.Valid() || resolution == ResolutionUnresolved {
		return NewError(CodeInvalidRequest, "resolution must be keptLocal, keptRemote or merged")
	}
	for i := range m.conflicts {
		if m.conflicts[i].ID == id {
			m.conflicts[i].Resolution = resolution
			return nil
		}
	}
	return NewError(CodeNotFound, "conflict not found")
}

func (m *Materializer) newConflict(op ChangeOperation, field string, local, remote json.RawMessage, localStamp, remoteStamp VersionStamp, winner string) ConflictRecord {
	return ConflictRecord{
		ID:            NewID(),
		EntityType:    op.EntityType,
		EntityID:      op.EntityID,
		Field:         field,
		LocalValue:    append(json.RawMessage(nil), local...),
		RemoteValue:   append(json.RawMessage(nil), remote...),
		Winner:        winner,
		LocalVersion:  localStamp,
		RemoteVersion: remoteStamp,
		Resolution:    ResolutionUnresolved,
		CreatedAt:     op.CreatedAt,
	}
}

func defaultFieldValues(t EntityType) map[string]json.RawMessage {
	if t == EntitySession {
		return defaultSessionFieldValues()
	}
	return defaultGameFieldValues()
}

func defaultGameFieldValues() map[string]json.RawMessage {
	return map[string]json.RawMessage{
		"source":                  rawJSON(`"local"`),
		"sourceGameId":            rawJSON(`null`),
		"title":                   rawJSON(`""`),
		"normalizedTitle":         rawJSON(`""`),
		"coverURL":                rawJSON(`null`),
		"coverArtURL":             rawJSON(`null`),
		"heroArtURL":              rawJSON(`null`),
		"artworkAttribution":      rawJSON(`null`),
		"artworkSourceURL":        rawJSON(`null`),
		"platformNames":           rawJSON(`[]`),
		"status":                  rawJSON(`"backlog"`),
		"rating":                  rawJSON(`null`),
		"tags":                    rawJSON(`[]`),
		"genres":                  rawJSON(`[]`),
		"releaseYear":             rawJSON(`null`),
		"startedAt":               rawJSON(`null`),
		"completedAt":             rawJSON(`null`),
		"importedPlaytimeSeconds": rawJSON(`0`),
		"deletedAt":               rawJSON(`null`),
	}
}

func defaultSessionFieldValues() map[string]json.RawMessage {
	return map[string]json.RawMessage{
		"gameId":          rawJSON(`""`),
		"playedOn":        rawJSON(`"1970-01-01"`),
		"startedAt":       rawJSON(`null`),
		"endedAt":         rawJSON(`null`),
		"durationSeconds": rawJSON(`0`),
		"platformName":    rawJSON(`null`),
		"note":            rawJSON(`null`),
		"deletedAt":       rawJSON(`null`),
	}
}

func rawJSON(s string) json.RawMessage { return json.RawMessage(s) }

func mustJSON(v any) json.RawMessage {
	b, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return b
}
