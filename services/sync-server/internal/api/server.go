// Package api exposes the sync protocol over HTTP.
//
// The handlers are thin: they authenticate, decode, delegate to the store and
// map typed domain errors onto stable HTTP codes. No business record ever
// reaches the server, only operations.
package api

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/sseaan/Veyora/internal/domain"
	"github.com/sseaan/Veyora/services/sync-server/internal/config"
	"github.com/sseaan/Veyora/services/sync-server/internal/store"
)

// maxRequestIDLength bounds the echoed request id header.
const maxRequestIDLength = 128

// Server wires the store, configuration and middleware together.
type Server struct {
	store   *store.Store
	cfg     config.Config
	log     *slog.Logger
	auth    *authenticator
	limiter *rateLimiter
	handler http.Handler
}

// New builds the HTTP server handler.
func New(st *store.Store, cfg config.Config, log *slog.Logger) *Server {
	s := &Server{
		store:   st,
		cfg:     cfg,
		log:     log,
		auth:    newAuthenticator(st, cfg.TokenHashes),
		limiter: newRateLimiter(240, 60), // 240 requests/min per token, burst 60
	}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/health", s.handleHealth)
	mux.Handle("POST /v1/devices/register", s.requireAuth(s.handleRegisterDevice))
	mux.Handle("POST /v1/devices/revoke", s.requireAuth(s.handleRevokeDevice))
	mux.Handle("GET /v1/sync/status", s.requireAuth(s.handleStatus))
	mux.Handle("POST /v1/sync/push", s.requireAuth(s.handlePush))
	mux.Handle("POST /v1/sync/pull", s.requireAuth(s.handlePull))
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		s.writeError(w, r, domain.NewError(domain.CodeNotFound, "no such endpoint"))
	})
	// requestID must run before the logger so log lines carry the same id the
	// client sees in X-Request-Id.
	s.handler = s.recoverer(s.requestID(s.requestLogger(mux)))
	return s
}

// Handler returns the composed http.Handler.
func (s *Server) Handler() http.Handler { return s.handler }

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, domain.HealthResponse{
		Status:        "ok",
		SchemaVersion: domain.SchemaVersion,
		ServerTime:    time.Now().UTC(),
	})
}

func (s *Server) handleRegisterDevice(w http.ResponseWriter, r *http.Request) {
	var req domain.RegisterDeviceRequest
	if err := decodeJSON(w, r, &req, s.cfg.MaxBodyBytes); err != nil {
		s.writeError(w, r, err)
		return
	}
	device := domain.Device{
		DeviceID:    req.DeviceID,
		DisplayName: req.DisplayName,
		Platform:    req.Platform,
		LastSeenAt:  time.Now().UTC(),
	}
	if err := s.store.RegisterDevice(r.Context(), &device); err != nil {
		s.writeError(w, r, err)
		return
	}
	stored, err := s.store.Device(r.Context(), req.DeviceID)
	if err != nil {
		s.writeError(w, r, err)
		return
	}
	s.log.Info("device registered", "deviceId", device.DeviceID, "platform", device.Platform)
	writeJSON(w, http.StatusOK, stored.Device)
}

func (s *Server) handleRevokeDevice(w http.ResponseWriter, r *http.Request) {
	var req domain.RevokeDeviceRequest
	if err := decodeJSON(w, r, &req, s.cfg.MaxBodyBytes); err != nil {
		s.writeError(w, r, err)
		return
	}
	if _, err := domain.NormalizeDeviceID(string(req.DeviceID)); err != nil {
		s.writeError(w, r, domain.ValidationError(map[string]string{"deviceId": err.Error()}))
		return
	}
	if err := s.store.RevokeDevice(r.Context(), req.DeviceID); err != nil {
		s.writeError(w, r, err)
		return
	}
	s.log.Warn("device revoked", "deviceId", req.DeviceID)
	writeJSON(w, http.StatusOK, map[string]string{"status": "revoked", "deviceId": string(req.DeviceID)})
}

func (s *Server) handleStatus(w http.ResponseWriter, r *http.Request) {
	status, err := s.store.Status(r.Context())
	if err != nil {
		s.writeError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, status)
}

func (s *Server) handlePush(w http.ResponseWriter, r *http.Request) {
	var req domain.PushRequest
	if err := decodeJSON(w, r, &req, s.cfg.MaxBodyBytes); err != nil {
		s.writeError(w, r, err)
		return
	}
	if req.SchemaVersion != domain.SchemaVersion {
		s.writeError(w, r, domain.NewError(domain.CodeSchemaUnsupported, fmt.Sprintf("schemaVersion %d is not supported", req.SchemaVersion)))
		return
	}
	if _, err := domain.NormalizeDeviceID(string(req.DeviceID)); err != nil {
		s.writeError(w, r, domain.ValidationError(map[string]string{"deviceId": err.Error()}))
		return
	}
	resp, err := s.store.AppendBatch(r.Context(), req, s.cfg.MaxBatch)
	if err != nil {
		s.writeError(w, r, err)
		return
	}
	s.log.Info("push",
		"deviceId", req.DeviceID,
		"accepted", len(resp.Accepted),
		"duplicates", len(resp.Duplicates),
		"rejected", len(resp.Rejected),
	)
	writeJSON(w, http.StatusOK, resp)
}

func (s *Server) handlePull(w http.ResponseWriter, r *http.Request) {
	var req domain.PullRequest
	if err := decodeJSON(w, r, &req, s.cfg.MaxBodyBytes); err != nil {
		s.writeError(w, r, err)
		return
	}
	if req.SchemaVersion != domain.SchemaVersion {
		s.writeError(w, r, domain.NewError(domain.CodeSchemaUnsupported, fmt.Sprintf("schemaVersion %d is not supported", req.SchemaVersion)))
		return
	}
	if _, err := domain.NormalizeDeviceID(string(req.DeviceID)); err != nil {
		s.writeError(w, r, domain.ValidationError(map[string]string{"deviceId": err.Error()}))
		return
	}
	for device := range req.Cursor {
		if _, err := domain.NormalizeDeviceID(string(device)); err != nil {
			s.writeError(w, r, domain.ValidationError(map[string]string{"cursor": err.Error()}))
			return
		}
	}
	device, err := s.store.Device(r.Context(), req.DeviceID)
	if err != nil {
		s.writeError(w, r, err)
		return
	}
	if device == nil {
		s.writeError(w, r, domain.NewError(domain.CodeForbidden, "device is not registered; call /v1/devices/register first"))
		return
	}
	resp, err := s.store.Pull(r.Context(), req, int(s.cfg.MaxPull))
	if err != nil {
		s.writeError(w, r, err)
		return
	}
	s.log.Info("pull", "deviceId", req.DeviceID, "returned", len(resp.Operations), "hasMore", resp.HasMore)
	writeJSON(w, http.StatusOK, resp)
}

// requireAuth rejects requests without a valid personal instance token.
func (s *Server) requireAuth(next http.HandlerFunc) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tokenHash, ok := s.auth.verify(r.Context(), r.Header.Get("Authorization"))
		if !ok {
			w.Header().Set("WWW-Authenticate", `Bearer realm="veyora"`)
			s.writeError(w, r, domain.NewError(domain.CodeUnauthorized, "a valid personal instance token is required"))
			return
		}
		if !s.limiter.Allow(tokenHash) {
			w.Header().Set("Retry-After", "5")
			s.writeError(w, r, &domain.Error{Code: domain.CodeRateLimited, Message: "too many requests", Retryable: true})
			return
		}
		s.store.TouchToken(r.Context(), tokenHash)
		next(w, r)
	})
}

// authenticator verifies bearer tokens against the environment bootstrap hash
// and the hashes stored in SQLite. Only hashes are ever held in memory.
type authenticator struct {
	store     *store.Store
	envHashes []string
	mu        sync.Mutex
	cached    []string
	cachedAt  time.Time
	cacheTTL  time.Duration
}

func newAuthenticator(st *store.Store, envHashes []string) *authenticator {
	return &authenticator{store: st, envHashes: envHashes, cacheTTL: 30 * time.Second}
}

func (a *authenticator) verify(ctx context.Context, header string) (string, bool) {
	const prefix = "Bearer "
	if len(header) <= len(prefix) || !strings.EqualFold(header[:len(prefix)], prefix) {
		return "", false
	}
	token := strings.TrimSpace(header[len(prefix):])
	if token == "" || len(token) > 512 {
		return "", false
	}
	hash := store.TokenHashOf(token)

	for _, candidate := range a.envHashes {
		if constantTimeEqual(hash, candidate) {
			return hash, true
		}
	}

	active, err := a.activeHashes(ctx)
	if err != nil {
		return "", false
	}
	for _, candidate := range active {
		if constantTimeEqual(hash, candidate) {
			return hash, true
		}
	}
	return "", false
}

func (a *authenticator) activeHashes(ctx context.Context) ([]string, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if time.Since(a.cachedAt) < a.cacheTTL && a.cached != nil {
		return a.cached, nil
	}
	hashes, err := a.store.ActiveTokens(ctx)
	if err != nil {
		return nil, err
	}
	a.cached = hashes
	a.cachedAt = time.Now()
	return hashes, nil
}

func constantTimeEqual(a, b string) bool {
	if len(a) != len(b) {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1
}

// rateLimiter is a per-token token bucket. A personal instance only needs a
// crude guard against a runaway client, not a full quota system.
type rateLimiter struct {
	mu       sync.Mutex
	buckets  map[string]*bucket
	perMin   float64
	capacity float64
}

type bucket struct {
	tokens float64
	last   time.Time
}

func newRateLimiter(perMin float64, burst float64) *rateLimiter {
	return &rateLimiter{buckets: map[string]*bucket{}, perMin: perMin, capacity: burst}
}

func (l *rateLimiter) Allow(key string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := time.Now()
	b := l.buckets[key]
	if b == nil {
		b = &bucket{tokens: l.capacity, last: now}
		l.buckets[key] = b
	}
	b.tokens += now.Sub(b.last).Minutes() * l.perMin
	if b.tokens > l.capacity {
		b.tokens = l.capacity
	}
	b.last = now
	if b.tokens < 1 {
		return false
	}
	b.tokens--
	if len(l.buckets) > 1024 {
		for k, v := range l.buckets {
			if now.Sub(v.last) > 10*time.Minute {
				delete(l.buckets, k)
			}
		}
	}
	return true
}

func (s *Server) requestID(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		id := r.Header.Get("X-Request-Id")
		if id == "" || len(id) > maxRequestIDLength {
			id = domain.NewID()
		}
		w.Header().Set("X-Request-Id", id)
		next.ServeHTTP(w, r.WithContext(withRequestID(r.Context(), id)))
	})
}

func (s *Server) requestLogger(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r)
		s.log.Info("request",
			"requestId", requestIDFromContext(r.Context()),
			"method", r.Method,
			"path", r.URL.Path,
			"status", rec.status,
			"bytes", rec.bytes,
			"durationMs", time.Since(start).Milliseconds(),
			"remote", remoteHost(r),
		)
	})
}

func (s *Server) recoverer(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rec := recover(); rec != nil {
				s.log.Error("panic", "requestId", requestIDFromContext(r.Context()), "panic", fmt.Sprint(rec))
				s.writeError(w, r, domain.NewError(domain.CodeInternal, "internal server error"))
			}
		}()
		next.ServeHTTP(w, r)
	})
}

type statusRecorder struct {
	http.ResponseWriter
	status int
	bytes  int
}

func (w *statusRecorder) WriteHeader(status int) {
	w.status = status
	w.ResponseWriter.WriteHeader(status)
}

func (w *statusRecorder) Write(b []byte) (int, error) {
	n, err := w.ResponseWriter.Write(b)
	w.bytes += n
	return n, err
}

func decodeJSON(w http.ResponseWriter, r *http.Request, dst any, maxBytes int64) error {
	if ct := r.Header.Get("Content-Type"); ct != "" && !strings.HasPrefix(strings.ToLower(ct), "application/json") {
		return domain.NewError(domain.CodeInvalidRequest, "Content-Type must be application/json")
	}
	if maxBytes <= 0 {
		maxBytes = 8 << 20
	}
	body := http.MaxBytesReader(w, r.Body, maxBytes)
	dec := json.NewDecoder(body)
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		if errors.Is(err, io.EOF) {
			return domain.NewError(domain.CodeInvalidRequest, "request body must not be empty")
		}
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			return domain.NewError(domain.CodeBatchTooLarge, "request body is too large")
		}
		return domain.NewError(domain.CodeInvalidRequest, "malformed JSON body: "+err.Error())
	}
	if dec.More() {
		return domain.NewError(domain.CodeInvalidRequest, "request body must contain a single JSON object")
	}
	return nil
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(v)
}

func (s *Server) writeError(w http.ResponseWriter, r *http.Request, err error) {
	typed := domain.AsError(err)
	if typed.Code == "" {
		typed.Code = domain.CodeInternal
	}
	if typed.Code == domain.CodeInternal {
		s.log.Error("request failed", "requestId", requestIDFromContext(r.Context()), "error", err.Error())
	}
	writeJSON(w, statusForCode(typed.Code), typed)
}

func statusForCode(code string) int {
	switch code {
	case domain.CodeUnauthorized:
		return http.StatusUnauthorized
	case domain.CodeForbidden:
		return http.StatusForbidden
	case domain.CodeNotFound:
		return http.StatusNotFound
	case domain.CodeInvalidRequest, domain.CodeValidationFailed:
		return http.StatusBadRequest
	case domain.CodeConflict, domain.CodeSequenceConflict, domain.CodePreconditionFailed, domain.CodeAlreadyExists:
		return http.StatusConflict
	case domain.CodeBatchTooLarge:
		return http.StatusRequestEntityTooLarge
	case domain.CodeSchemaUnsupported:
		return http.StatusUnprocessableEntity
	case domain.CodeRateLimited:
		return http.StatusTooManyRequests
	case domain.CodeUnavailable:
		return http.StatusServiceUnavailable
	default:
		return http.StatusInternalServerError
	}
}

func remoteHost(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

type ctxKey string

const requestIDKey ctxKey = "requestId"

func withRequestID(ctx context.Context, id string) context.Context {
	return context.WithValue(ctx, requestIDKey, id)
}

func requestIDFromContext(ctx context.Context) string {
	if v, ok := ctx.Value(requestIDKey).(string); ok {
		return v
	}
	return ""
}
