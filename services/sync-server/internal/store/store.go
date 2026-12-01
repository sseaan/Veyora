// Package store persists the operation log and device registry in SQLite.
//
// The server is deliberately dumb: it validates, deduplicates and orders
// operations. It never materializes game or session rows, so a schema change on
// the client side cannot corrupt server state and the server never needs to know
// the merge rules.
package store

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"

	_ "modernc.org/sqlite"

	"github.com/sseaan/Veyora/internal/domain"
)

// Store owns the SQLite connection.
type Store struct {
	db   *sql.DB
	path string
}

// Open opens (and migrates) the SQLite database at path.
func Open(ctx context.Context, path string) (*Store, error) {
	dsn := "file:" + path + "?_pragma=busy_timeout(10000)&_pragma=journal_mode(WAL)&_pragma=foreign_keys(1)&_pragma=synchronous(NORMAL)"
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, fmt.Errorf("open sqlite: %w", err)
	}
	db.SetMaxOpenConns(1) // SQLite + WAL: one writer avoids busy errors.
	s := &Store{db: db, path: path}
	if err := s.migrate(ctx); err != nil {
		db.Close()
		return nil, err
	}
	return s, nil
}

// Close releases the connection.
func (s *Store) Close() error { return s.db.Close() }

// Path returns the database file path.
func (s *Store) Path() string { return s.path }

// SchemaVersion returns the applied migration version.
func (s *Store) SchemaVersion(ctx context.Context) (int, error) {
	var v int
	err := s.db.QueryRowContext(ctx, "PRAGMA user_version").Scan(&v)
	return v, err
}

var migrations = [][]string{
	// v1: initial schema.
	{
		`CREATE TABLE devices (
			device_id     TEXT PRIMARY KEY,
			display_name  TEXT NOT NULL,
			platform      TEXT NOT NULL,
			first_seen_at TEXT NOT NULL,
			last_seen_at  TEXT NOT NULL,
			revoked_at    TEXT
		)`,
		`CREATE TABLE operations (
			server_sequence INTEGER PRIMARY KEY AUTOINCREMENT,
			op_id           TEXT NOT NULL UNIQUE,
			device_id       TEXT NOT NULL,
			sequence        INTEGER NOT NULL,
			entity_type     TEXT NOT NULL,
			entity_id       TEXT NOT NULL,
			operation       TEXT NOT NULL,
			payload         TEXT NOT NULL,
			field_versions  TEXT NOT NULL,
			created_at      TEXT NOT NULL,
			received_at     TEXT NOT NULL,
			payload_hash    TEXT NOT NULL,
			UNIQUE (device_id, sequence)
		)`,
		`CREATE INDEX idx_operations_device_sequence ON operations (device_id, sequence)`,
		`CREATE INDEX idx_operations_received ON operations (received_at)`,
		`CREATE TABLE tokens (
			token_hash   TEXT PRIMARY KEY,
			label        TEXT NOT NULL,
			created_at   TEXT NOT NULL,
			last_used_at TEXT,
			revoked_at   TEXT
		)`,
		`CREATE TABLE meta (
			key   TEXT PRIMARY KEY,
			value TEXT NOT NULL
		)`,
	},
}

func (s *Store) migrate(ctx context.Context) error {
	var current int
	if err := s.db.QueryRowContext(ctx, "PRAGMA user_version").Scan(&current); err != nil {
		return fmt.Errorf("read schema version: %w", err)
	}
	if current > len(migrations) {
		return fmt.Errorf("database schema version %d is newer than this binary supports (%d)", current, len(migrations))
	}
	for version := current; version < len(migrations); version++ {
		tx, err := s.db.BeginTx(ctx, nil)
		if err != nil {
			return fmt.Errorf("begin migration %d: %w", version+1, err)
		}
		for _, stmt := range migrations[version] {
			if _, err := tx.ExecContext(ctx, stmt); err != nil {
				tx.Rollback()
				return fmt.Errorf("migration %d failed: %w", version+1, err)
			}
		}
		if _, err := tx.ExecContext(ctx, fmt.Sprintf("PRAGMA user_version = %d", version+1)); err != nil {
			tx.Rollback()
			return fmt.Errorf("set schema version %d: %w", version+1, err)
		}
		if err := tx.Commit(); err != nil {
			return fmt.Errorf("commit migration %d: %w", version+1, err)
		}
	}
	return nil
}

// DeviceRecord is a stored device.
type DeviceRecord struct {
	domain.Device
	RevokedAt *time.Time
}

// RegisterDevice creates or refreshes a device. Re-registering a revoked device
// keeps it revoked: revocation is a deliberate security action.
func (s *Store) RegisterDevice(ctx context.Context, d *domain.Device) error {
	if err := d.Validate(); err != nil {
		return domain.ValidationError(map[string]string{"device": err.Error()})
	}
	now := formatTime(time.Now())
	existing, err := s.Device(ctx, d.DeviceID)
	if err != nil {
		return err
	}
	if existing != nil {
		if existing.RevokedAt != nil {
			return domain.NewError(domain.CodeForbidden, "device has been revoked")
		}
		_, err = s.db.ExecContext(ctx,
			`UPDATE devices SET display_name = ?, platform = ?, last_seen_at = ? WHERE device_id = ?`,
			d.DisplayName, d.Platform, now, d.DeviceID)
		if err != nil {
			return fmt.Errorf("update device: %w", err)
		}
		return nil
	}
	created := d.LastSeenAt
	if created.IsZero() {
		created = time.Now()
	}
	_, err = s.db.ExecContext(ctx,
		`INSERT INTO devices (device_id, display_name, platform, first_seen_at, last_seen_at) VALUES (?, ?, ?, ?, ?)`,
		d.DeviceID, d.DisplayName, d.Platform, formatTime(created), now)
	if err != nil {
		return fmt.Errorf("insert device: %w", err)
	}
	return nil
}

// Device returns a device or nil when unknown.
func (s *Store) Device(ctx context.Context, id domain.DeviceID) (*DeviceRecord, error) {
	row := s.db.QueryRowContext(ctx,
		`SELECT device_id, display_name, platform, last_seen_at, revoked_at FROM devices WHERE device_id = ?`, id)
	var rec DeviceRecord
	var lastSeen string
	var revoked sql.NullString
	err := row.Scan(&rec.DeviceID, &rec.DisplayName, &rec.Platform, &lastSeen, &revoked)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read device: %w", err)
	}
	if rec.LastSeenAt, err = parseTime(lastSeen); err != nil {
		return nil, err
	}
	if revoked.Valid {
		if t, err := parseTime(revoked.String); err == nil {
			rec.RevokedAt = &t
		}
	}
	return &rec, nil
}

// Devices lists every registered device.
func (s *Store) Devices(ctx context.Context) ([]domain.Device, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT device_id, display_name, platform, last_seen_at FROM devices ORDER BY first_seen_at`)
	if err != nil {
		return nil, fmt.Errorf("list devices: %w", err)
	}
	defer rows.Close()
	out := []domain.Device{}
	for rows.Next() {
		var d domain.Device
		var lastSeen string
		if err := rows.Scan(&d.DeviceID, &d.DisplayName, &d.Platform, &lastSeen); err != nil {
			return nil, err
		}
		if d.LastSeenAt, err = parseTime(lastSeen); err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

// RevokeDevice marks a device revoked. Unknown devices return not_found rather
// than silently succeeding, so the user notices a typo.
func (s *Store) RevokeDevice(ctx context.Context, id domain.DeviceID) error {
	res, err := s.db.ExecContext(ctx,
		`UPDATE devices SET revoked_at = ? WHERE device_id = ? AND revoked_at IS NULL`,
		formatTime(time.Now()), id)
	if err != nil {
		return fmt.Errorf("revoke device: %w", err)
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		dev, err := s.Device(ctx, id)
		if err != nil {
			return err
		}
		if dev == nil {
			return domain.NewError(domain.CodeNotFound, "device not found")
		}
		return domain.NewError(domain.CodeAlreadyExists, "device is already revoked")
	}
	return nil
}

// PushOutcome is the result of appending a batch.
type PushOutcome struct {
	Response domain.PushResponse
}

// AppendBatch validates and stores every operation of a batch.
//
// The batch is processed in a single transaction: either the accepted subset is
// durable, or nothing is written. Per-operation rejections (duplicate opId with
// different content, reused sequence) are reported in the response instead of
// failing the whole batch, because one bad client must not block the others.
func (s *Store) AppendBatch(ctx context.Context, req domain.PushRequest, maxOperations int) (domain.PushResponse, error) {
	resp := domain.PushResponse{Accepted: []domain.AcceptedOperation{}, Duplicates: []string{}, Rejected: []domain.RejectedOperation{}}
	if maxOperations > 0 && len(req.Operations) > maxOperations {
		return resp, domain.NewError(domain.CodeBatchTooLarge,
			fmt.Sprintf("batch has %d operations, limit is %d", len(req.Operations), maxOperations))
	}
	batch := domain.ChangeBatch{
		SchemaVersion: req.SchemaVersion,
		DeviceID:      req.DeviceID,
		Operations:    req.Operations,
	}
	if err := batch.Validate(maxOperations); err != nil {
		return resp, domain.NewError(domain.CodeValidationFailed, err.Error())
	}

	device, err := s.Device(ctx, req.DeviceID)
	if err != nil {
		return resp, err
	}
	if device == nil {
		if req.Device == nil {
			return resp, domain.NewError(domain.CodeForbidden, "device is not registered; call /v1/devices/register first")
		}
		if req.Device.DeviceID != req.DeviceID {
			return resp, domain.NewError(domain.CodeInvalidRequest, "device.deviceId must match the batch author")
		}
		if err := s.RegisterDevice(ctx, req.Device); err != nil {
			return resp, err
		}
	} else if device.RevokedAt != nil {
		return resp, domain.NewError(domain.CodeForbidden, "device has been revoked")
	} else if req.Device != nil {
		if req.Device.DeviceID != req.DeviceID {
			return resp, domain.NewError(domain.CodeInvalidRequest, "device.deviceId must match the batch author")
		}
		if err := s.RegisterDevice(ctx, req.Device); err != nil {
			return resp, err
		}
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return resp, fmt.Errorf("begin push: %w", err)
	}
	defer tx.Rollback()

	now := time.Now()
	for i := range batch.Operations {
		op := batch.Operations[i]
		payloadJSON, fieldVersionsJSON, hash, err := encodeOperation(&op)
		if err != nil {
			return resp, err
		}

		var existingHash string
		err = tx.QueryRowContext(ctx, `SELECT payload_hash FROM operations WHERE op_id = ?`, op.OpID).Scan(&existingHash)
		switch {
		case err == nil:
			if existingHash == hash {
				resp.Duplicates = append(resp.Duplicates, op.OpID)
			} else {
				resp.Rejected = append(resp.Rejected, domain.RejectedOperation{
					OpID: op.OpID, Code: domain.CodeConflict,
					Message: "opId already exists with different content",
				})
			}
			continue
		case !errors.Is(err, sql.ErrNoRows):
			return resp, fmt.Errorf("look up opId: %w", err)
		}

		var seqExists int
		err = tx.QueryRowContext(ctx,
			`SELECT COUNT(1) FROM operations WHERE device_id = ? AND sequence = ?`,
			op.DeviceID, op.Sequence).Scan(&seqExists)
		if err != nil {
			return resp, fmt.Errorf("check sequence: %w", err)
		}
		if seqExists > 0 {
			resp.Rejected = append(resp.Rejected, domain.RejectedOperation{
				OpID: op.OpID, Code: domain.CodeSequenceConflict,
				Message: fmt.Sprintf("sequence %d already used by device %s", op.Sequence, op.DeviceID),
			})
			continue
		}

		if _, err := tx.ExecContext(ctx,
			`INSERT INTO operations (op_id, device_id, sequence, entity_type, entity_id, operation, payload, field_versions, created_at, received_at, payload_hash)
			 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
			op.OpID, op.DeviceID, op.Sequence, op.EntityType, op.EntityID, op.Operation,
			payloadJSON, fieldVersionsJSON, formatTime(op.CreatedAt), formatTime(now), hash); err != nil {
			return resp, fmt.Errorf("insert operation %s: %w", op.OpID, err)
		}
		resp.Accepted = append(resp.Accepted, domain.AcceptedOperation{OpID: op.OpID, Sequence: op.Sequence})
	}

	if _, err := tx.ExecContext(ctx, `UPDATE devices SET last_seen_at = ? WHERE device_id = ?`, formatTime(now), req.DeviceID); err != nil {
		return resp, fmt.Errorf("touch device: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return resp, fmt.Errorf("commit push: %w", err)
	}

	cursor, err := s.Cursor(ctx)
	if err != nil {
		return resp, err
	}
	resp.Cursor = cursor
	return resp, nil
}

// Pull returns operations after the caller's cursor.
//
// resume is an opaque server-sequence hint. It only saves scanning; when it is
// missing or malformed the vector cursor alone still produces a correct result.
func (s *Store) Pull(ctx context.Context, req domain.PullRequest, maxLimit int) (domain.PullResponse, error) {
	resp := domain.PullResponse{Operations: []domain.ChangeOperation{}, Devices: []domain.Device{}}
	limit := req.Limit
	if limit <= 0 {
		limit = 500
	}
	if maxLimit > 0 && limit > maxLimit {
		limit = maxLimit
	}

	from, err := decodeResume(req.Resume)
	if err != nil {
		return resp, err
	}

	pageSize := limit + 1
	if pageSize > 1000 {
		pageSize = 1000
	}
	resumeSeq := from
	collected := 0
	lastReturned := from
	done := false

	for !done {
		rows, lastSeq, err := s.fetchOps(ctx, resumeSeq, pageSize, req.DeviceID, req.IncludeOwn)
		if err != nil {
			return resp, err
		}
		if len(rows) == 0 {
			break
		}
		resumeSeq = lastSeq
		for _, row := range rows {
			if row.sequence <= req.Cursor.Sequence(row.deviceID) {
				continue
			}
			if collected == limit {
				// One extra row proves there is more to pull.
				resp.HasMore = true
				done = true
				break
			}
			resp.Operations = append(resp.Operations, row.op)
			resp.Cursor = resp.Cursor.Merge(domain.SyncCursor{row.deviceID: row.sequence})
			lastReturned = row.serverSequence
			collected++
		}
		if len(rows) < pageSize {
			break
		}
	}
	if collected == 0 {
		lastReturned = resumeSeq
	}
	resp.Resume = encodeResume(lastReturned)
	devices, err := s.Devices(ctx)
	if err != nil {
		return resp, err
	}
	resp.Devices = devices
	return resp, nil
}

type opRow struct {
	serverSequence int64
	deviceID       domain.DeviceID
	sequence       uint64
	op             domain.ChangeOperation
}

func (s *Store) fetchOps(ctx context.Context, afterSeq int64, limit int, exclude domain.DeviceID, includeOwn bool) ([]opRow, int64, error) {
	query := `SELECT server_sequence, op_id, device_id, sequence, entity_type, entity_id, operation, payload, field_versions, created_at
	          FROM operations WHERE server_sequence > ?`
	args := []any{afterSeq}
	if !includeOwn {
		query += ` AND device_id <> ?`
		args = append(args, exclude)
	}
	query += ` ORDER BY server_sequence LIMIT ?`
	args = append(args, limit)

	rows, err := s.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, afterSeq, fmt.Errorf("query operations: %w", err)
	}
	defer rows.Close()

	out := []opRow{}
	last := afterSeq
	for rows.Next() {
		var (
			r                 opRow
			payload, versions string
			createdAt         string
		)
		if err := rows.Scan(&r.serverSequence, &r.op.OpID, &r.deviceID, &r.sequence,
			&r.op.EntityType, &r.op.EntityID, &r.op.Operation, &payload, &versions, &createdAt); err != nil {
			return nil, last, fmt.Errorf("scan operation: %w", err)
		}
		if err := json.Unmarshal([]byte(payload), &r.op.Payload); err != nil {
			return nil, last, fmt.Errorf("decode payload: %w", err)
		}
		if err := json.Unmarshal([]byte(versions), &r.op.FieldVersions); err != nil {
			return nil, last, fmt.Errorf("decode field versions: %w", err)
		}
		created, err := time.Parse(time.RFC3339Nano, createdAt)
		if err != nil {
			return nil, last, fmt.Errorf("decode createdAt: %w", err)
		}
		r.op.DeviceID = r.deviceID
		r.op.Sequence = r.sequence
		r.op.CreatedAt = created.UTC()
		r.op.SchemaVersion = domain.SchemaVersion
		last = r.serverSequence
		out = append(out, r)
	}
	return out, last, rows.Err()
}

// Cursor returns the highest stored sequence per device.
func (s *Store) Cursor(ctx context.Context) (domain.SyncCursor, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT device_id, MAX(sequence) FROM operations GROUP BY device_id`)
	if err != nil {
		return domain.SyncCursor{}, fmt.Errorf("read cursor: %w", err)
	}
	defer rows.Close()
	cursor := domain.SyncCursor{}
	for rows.Next() {
		var device domain.DeviceID
		var seq uint64
		if err := rows.Scan(&device, &seq); err != nil {
			return nil, err
		}
		cursor[device] = seq
	}
	return cursor, rows.Err()
}

// Status summarises server state.
func (s *Store) Status(ctx context.Context) (domain.StatusResponse, error) {
	cursor, err := s.Cursor(ctx)
	if err != nil {
		return domain.StatusResponse{}, err
	}
	var operations, tombstones int
	if err := s.db.QueryRowContext(ctx, `SELECT COUNT(1) FROM operations`).Scan(&operations); err != nil {
		return domain.StatusResponse{}, err
	}
	if err := s.db.QueryRowContext(ctx, `SELECT COUNT(1) FROM operations WHERE operation = 'delete'`).Scan(&tombstones); err != nil {
		return domain.StatusResponse{}, err
	}
	devices, err := s.Devices(ctx)
	if err != nil {
		return domain.StatusResponse{}, err
	}
	return domain.StatusResponse{
		SchemaVersion:  domain.SchemaVersion,
		Cursor:         cursor,
		OperationCount: operations,
		TombstoneCount: tombstones,
		Devices:        devices,
		ServerTime:     time.Now().UTC(),
	}, nil
}

// CreateToken generates a personal instance token and stores only its hash.
// The plaintext is returned once and never persisted.
func (s *Store) CreateToken(ctx context.Context, label string) (plaintext string, hash string, err error) {
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return "", "", fmt.Errorf("generate token: %w", err)
	}
	plaintext = "vey_" + base64.RawURLEncoding.EncodeToString(raw)
	sum := sha256.Sum256([]byte(plaintext))
	hash = hex.EncodeToString(sum[:])
	if _, err := s.db.ExecContext(ctx,
		`INSERT INTO tokens (token_hash, label, created_at) VALUES (?, ?, ?)`,
		hash, label, formatTime(time.Now())); err != nil {
		return "", "", fmt.Errorf("store token: %w", err)
	}
	return plaintext, hash, nil
}

// TokenHashOf returns the storage form of a presented token.
func TokenHashOf(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

// ActiveTokens returns hashes of non-revoked tokens.
func (s *Store) ActiveTokens(ctx context.Context) ([]string, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT token_hash FROM tokens WHERE revoked_at IS NULL ORDER BY created_at`)
	if err != nil {
		return nil, fmt.Errorf("list tokens: %w", err)
	}
	defer rows.Close()
	out := []string{}
	for rows.Next() {
		var h string
		if err := rows.Scan(&h); err != nil {
			return nil, err
		}
		out = append(out, h)
	}
	return out, rows.Err()
}

// RevokeToken revokes a token by hash.
func (s *Store) RevokeToken(ctx context.Context, hash string) error {
	res, err := s.db.ExecContext(ctx,
		`UPDATE tokens SET revoked_at = ? WHERE token_hash = ? AND revoked_at IS NULL`, formatTime(time.Now()), hash)
	if err != nil {
		return fmt.Errorf("revoke token: %w", err)
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		return domain.NewError(domain.CodeNotFound, "token not found or already revoked")
	}
	return nil
}

// TouchToken records that a token authenticated a request.
func (s *Store) TouchToken(ctx context.Context, hash string) {
	_, _ = s.db.ExecContext(ctx, `UPDATE tokens SET last_used_at = ? WHERE token_hash = ?`, formatTime(time.Now()), hash)
}

// SetMeta stores a key/value pair.
func (s *Store) SetMeta(ctx context.Context, key, value string) error {
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value`, key, value)
	return err
}

// Meta reads a stored value.
func (s *Store) Meta(ctx context.Context, key string) (string, error) {
	var v string
	err := s.db.QueryRowContext(ctx, `SELECT value FROM meta WHERE key = ?`, key).Scan(&v)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return v, err
}

func encodeOperation(op *domain.ChangeOperation) (payloadJSON, versionsJSON, hash string, err error) {
	canonical, err := op.CanonicalPayload()
	if err != nil {
		return "", "", "", domain.ValidationError(map[string]string{"payload": err.Error()})
	}
	payloadRaw := make(map[string]json.RawMessage, len(op.Payload))
	for k, v := range op.Payload {
		payloadRaw[k] = v
	}
	payloadBytes, err := json.Marshal(payloadRaw)
	if err != nil {
		return "", "", "", domain.ValidationError(map[string]string{"payload": err.Error()})
	}
	versionBytes, err := json.Marshal(op.FieldVersions)
	if err != nil {
		return "", "", "", domain.ValidationError(map[string]string{"fieldVersions": err.Error()})
	}

	h := sha256.New()
	writeHashField(h, op.OpID)
	writeHashField(h, string(op.DeviceID))
	writeHashField(h, strconv.FormatUint(op.Sequence, 10))
	writeHashField(h, string(op.EntityType))
	writeHashField(h, op.EntityID)
	writeHashField(h, string(op.Operation))
	writeHashField(h, op.CreatedAt.UTC().Format(time.RFC3339Nano))
	keys := make([]string, 0, len(canonical))
	for k := range canonical {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	for _, k := range keys {
		writeHashField(h, k+"="+canonical[k])
	}
	return string(payloadBytes), string(versionBytes), hex.EncodeToString(h.Sum(nil)), nil
}

func writeHashField(h interface{ Write([]byte) (int, error) }, value string) {
	h.Write([]byte(strconv.Itoa(len(value))))
	h.Write([]byte{':'})
	h.Write([]byte(value))
}

func encodeResume(serverSequence int64) string {
	return "v1:" + strconv.FormatInt(serverSequence, 10)
}

func decodeResume(resume string) (int64, error) {
	if resume == "" {
		return 0, nil
	}
	value, ok := strings.CutPrefix(resume, "v1:")
	if !ok {
		return 0, domain.NewError(domain.CodeInvalidRequest, "resume token is not recognised")
	}
	seq, err := strconv.ParseInt(value, 10, 64)
	if err != nil || seq < 0 {
		return 0, domain.NewError(domain.CodeInvalidRequest, "resume token is malformed")
	}
	return seq, nil
}

func formatTime(t time.Time) string {
	return t.UTC().Format(time.RFC3339Nano)
}

func parseTime(s string) (time.Time, error) {
	t, err := time.Parse(time.RFC3339Nano, s)
	if err != nil {
		return time.Time{}, fmt.Errorf("parse stored timestamp %q: %w", s, err)
	}
	return t.UTC(), nil
}

// TokenRecord describes a stored token without exposing enough material to
// authenticate with it.
type TokenRecord struct {
	HashPrefix string
	Label      string
	CreatedAt  time.Time
	LastUsedAt *time.Time
	RevokedAt  *time.Time
}

// ListTokens returns every token record, newest last.
func (s *Store) ListTokens(ctx context.Context) ([]TokenRecord, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT token_hash, label, created_at, last_used_at, revoked_at FROM tokens ORDER BY created_at`)
	if err != nil {
		return nil, fmt.Errorf("list tokens: %w", err)
	}
	defer rows.Close()
	out := []TokenRecord{}
	for rows.Next() {
		var (
			hash, label, created string
			lastUsed, revoked    sql.NullString
		)
		if err := rows.Scan(&hash, &label, &created, &lastUsed, &revoked); err != nil {
			return nil, err
		}
		createdAt, err := parseTime(created)
		if err != nil {
			return nil, err
		}
		rec := TokenRecord{HashPrefix: hash[:12], Label: label, CreatedAt: createdAt}
		if lastUsed.Valid {
			if t, err := parseTime(lastUsed.String); err == nil {
				rec.LastUsedAt = &t
			}
		}
		if revoked.Valid {
			if t, err := parseTime(revoked.String); err == nil {
				rec.RevokedAt = &t
			}
		}
		out = append(out, rec)
	}
	return out, rows.Err()
}

// DeviceRecords returns every device including revocation state, for the CLI.
func (s *Store) DeviceRecords(ctx context.Context) ([]DeviceRecord, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT device_id, display_name, platform, last_seen_at, revoked_at FROM devices ORDER BY first_seen_at`)
	if err != nil {
		return nil, fmt.Errorf("list devices: %w", err)
	}
	defer rows.Close()
	out := []DeviceRecord{}
	for rows.Next() {
		var (
			rec      DeviceRecord
			lastSeen string
			revoked  sql.NullString
		)
		if err := rows.Scan(&rec.DeviceID, &rec.DisplayName, &rec.Platform, &lastSeen, &revoked); err != nil {
			return nil, err
		}
		if rec.LastSeenAt, err = parseTime(lastSeen); err != nil {
			return nil, err
		}
		if revoked.Valid {
			if t, err := parseTime(revoked.String); err == nil {
				rec.RevokedAt = &t
			}
		}
		out = append(out, rec)
	}
	return out, rows.Err()
}

// TokenCount returns the number of non-revoked tokens.
func (s *Store) TokenCount(ctx context.Context) (int, error) {
	var n int
	err := s.db.QueryRowContext(ctx, `SELECT COUNT(1) FROM tokens WHERE revoked_at IS NULL`).Scan(&n)
	return n, err
}
