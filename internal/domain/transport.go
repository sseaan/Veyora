package domain

import "time"

// Transport envelopes shared by the HTTP server and the clients. The S3/WebDAV
// backends reuse ChangeBatch and ChangeOperation verbatim, so a sync payload
// never has a backend-specific shape.

// PushRequest is the body of POST /v1/sync/push.
type PushRequest struct {
	SchemaVersion int               `json:"schemaVersion"`
	DeviceID      DeviceID          `json:"deviceId"`
	Operations    []ChangeOperation `json:"operations"`
	// Device optionally registers or refreshes the author on the same round
	// trip, which is what a freshly installed client does.
	Device *Device `json:"device,omitempty"`
}

// AcceptedOperation is one operation stored by the backend.
type AcceptedOperation struct {
	OpID     string `json:"opId"`
	Sequence uint64 `json:"sequence"`
}

// RejectedOperation is one operation the backend refused. The batch as a whole
// still succeeds so that a single bad operation cannot block good ones.
type RejectedOperation struct {
	OpID    string `json:"opId"`
	Code    string `json:"code"`
	Message string `json:"message"`
}

// PushResponse is returned by POST /v1/sync/push.
type PushResponse struct {
	Accepted   []AcceptedOperation `json:"accepted"`
	Duplicates []string            `json:"duplicates"`
	Rejected   []RejectedOperation `json:"rejected"`
	Cursor     SyncCursor          `json:"cursor"`
}

// PullRequest is the body of POST /v1/sync/pull.
type PullRequest struct {
	SchemaVersion int        `json:"schemaVersion"`
	DeviceID      DeviceID   `json:"deviceId"`
	Cursor        SyncCursor `json:"cursor"`
	// Resume is an opaque transport continuation token. Correctness never
	// depends on it: dropping it costs performance, not data.
	Resume     string `json:"resume,omitempty"`
	Limit      int    `json:"limit,omitempty"`
	IncludeOwn bool   `json:"includeOwn,omitempty"`
}

// PullResponse is returned by POST /v1/sync/pull.
type PullResponse struct {
	Operations []ChangeOperation `json:"operations"`
	Cursor     SyncCursor        `json:"cursor"`
	Resume     string            `json:"resume"`
	HasMore    bool              `json:"hasMore"`
	Devices    []Device          `json:"devices"`
}

// StatusResponse is returned by GET /v1/sync/status.
type StatusResponse struct {
	SchemaVersion  int        `json:"schemaVersion"`
	Cursor         SyncCursor `json:"cursor"`
	OperationCount int        `json:"operationCount"`
	TombstoneCount int        `json:"tombstoneCount"`
	Devices        []Device   `json:"devices"`
	ServerTime     time.Time  `json:"serverTime"`
}

// RegisterDeviceRequest is the body of POST /v1/devices/register.
type RegisterDeviceRequest struct {
	DeviceID    DeviceID `json:"deviceId"`
	DisplayName string   `json:"displayName"`
	Platform    string   `json:"platform"`
}

// RevokeDeviceRequest is the body of POST /v1/devices/revoke.
type RevokeDeviceRequest struct {
	DeviceID DeviceID `json:"deviceId"`
}

// HealthResponse is returned by GET /v1/health.
type HealthResponse struct {
	Status        string    `json:"status"`
	SchemaVersion int       `json:"schemaVersion"`
	ServerTime    time.Time `json:"serverTime"`
}
