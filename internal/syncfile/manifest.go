package syncfile

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"sort"
	"strconv"
	"strings"
)

// Format and schema identifiers written into every manifest and object.
const (
	Format        = "sync-v1"
	SchemaVersion = 1
)

// ManifestPath is the only mutable object in a file backend.
func ManifestPath() string { return "manifest.v1.enc" }

// ChunkPath renders the immutable change-chunk path for a device range.
func ChunkPath(deviceID string, start, end uint64) string {
	return fmt.Sprintf("changes/%s/%010d-%010d.json.enc", strings.ToLower(deviceID), start, end)
}

// SnapshotPath renders the immutable snapshot path.
func SnapshotPath(snapshotID string) string {
	return fmt.Sprintf("snapshots/%s.json.enc", snapshotID)
}

// ObjectAAD is the authentication data bound to one object: the prefix plus the
// relative path, with duplicate slashes collapsed.
func ObjectAAD(prefix, path string) string {
	joined := strings.Trim(strings.Join([]string{"", prefix, path}, "/"), "/")
	if joined == "" {
		return "/"
	}
	for strings.Contains(joined, "//") {
		joined = strings.ReplaceAll(joined, "//", "/")
	}
	return joined
}

// ParseChunkPath is the inverse of ChunkPath. It rejects paths that do not
// match the canonical layout, so a manifest cannot smuggle objects around.
func ParseChunkPath(path string) (deviceID string, start, end uint64, err error) {
	parts := strings.Split(path, "/")
	if len(parts) != 3 || parts[0] != "changes" {
		return "", 0, 0, fmt.Errorf("invalid chunk path %q", path)
	}
	name := strings.TrimSuffix(parts[2], ".json.enc")
	if name == parts[2] {
		return "", 0, 0, fmt.Errorf("invalid chunk path %q", path)
	}
	bounds := strings.Split(name, "-")
	if len(bounds) != 2 || len(bounds[0]) != 10 || len(bounds[1]) != 10 {
		return "", 0, 0, fmt.Errorf("invalid chunk path %q", path)
	}
	if _, err := fmt.Sscanf(bounds[0], "%010d", &start); err != nil {
		return "", 0, 0, fmt.Errorf("invalid chunk path %q", path)
	}
	if _, err := fmt.Sscanf(bounds[1], "%010d", &end); err != nil {
		return "", 0, 0, fmt.Errorf("invalid chunk path %q", path)
	}
	if start == 0 || end < start {
		return "", 0, 0, fmt.Errorf("invalid chunk range %q", path)
	}
	return strings.ToLower(parts[1]), start, end, nil
}

// SHA256Hex is the digest recorded in the manifest for decrypted plaintext.
func SHA256Hex(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

// ManifestDevice mirrors the sync `Device` record plus its last seen time.
type ManifestDevice struct {
	DeviceID    string `json:"deviceId"`
	DisplayName string `json:"displayName"`
	Platform    string `json:"platform"`
	LastSeenAt  string `json:"lastSeenAt"`
}

// ManifestChunk indexes one immutable change block.
type ManifestChunk struct {
	DeviceID       string `json:"deviceId"`
	Start          uint64 `json:"start"`
	End            uint64 `json:"end"`
	Path           string `json:"path"`
	OperationCount int    `json:"operationCount"`
	MaxSequence    uint64 `json:"maxSequence"`
	SHA256         string `json:"sha256"`
}

// ManifestSnapshot indexes one materialized snapshot.
type ManifestSnapshot struct {
	ID        string            `json:"id"`
	Path      string            `json:"path"`
	UpTo      map[string]uint64 `json:"upTo"`
	CreatedAt string            `json:"createdAt"`
	SHA256    string            `json:"sha256"`
}

// Manifest is the decrypted index of a file backend.
type Manifest struct {
	SchemaVersion int                `json:"schemaVersion"`
	Format        string             `json:"format"`
	Prefix        string             `json:"prefix"`
	CreatedAt     string             `json:"createdAt"`
	UpdatedAt     string             `json:"updatedAt"`
	Revision      uint64             `json:"revision"`
	Devices       []ManifestDevice   `json:"devices"`
	Chunks        []ManifestChunk    `json:"chunks"`
	Snapshots     []ManifestSnapshot `json:"snapshots"`
	Checksum      string             `json:"checksum"`
}

// CanonicalJSON renders the manifest in the exact byte form the checksum is
// taken over. It is deliberately built by hand rather than through
// encoding/json: three languages must agree byte for byte, and stock encoders
// disagree about escaping (`<`, `&`, `/`, U+2028) and key ordering.
//
// Rules (see contracts/sync/sync-v1-file-format.md §3):
//   - object keys sorted byte-wise, no whitespace
//   - chunks sorted by (deviceId, start), snapshots by (createdAt, id),
//     devices by deviceId, upTo by deviceId
//   - strings: only `"`, `\` and C0 control characters are escaped; everything
//     else, including non-ASCII and `/`, is emitted as raw UTF-8
//   - numbers are non-negative integers in decimal
func (m *Manifest) CanonicalJSON() string {
	var b strings.Builder
	b.WriteString(`{"chunks":[`)
	for i, chunk := range sortedChunks(m.Chunks) {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"deviceId":`)
		writeJSONString(&b, chunk.DeviceID)
		b.WriteString(`,"end":`)
		writeUint(&b, chunk.End)
		b.WriteString(`,"maxSequence":`)
		writeUint(&b, chunk.MaxSequence)
		b.WriteString(`,"operationCount":`)
		writeUint(&b, uint64(chunk.OperationCount))
		b.WriteString(`,"path":`)
		writeJSONString(&b, chunk.Path)
		b.WriteString(`,"sha256":`)
		writeJSONString(&b, chunk.SHA256)
		b.WriteString(`,"start":`)
		writeUint(&b, chunk.Start)
		b.WriteByte('}')
	}
	b.WriteString(`],"createdAt":`)
	writeJSONString(&b, m.CreatedAt)
	b.WriteString(`,"devices":[`)
	for i, device := range sortedDevices(m.Devices) {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"deviceId":`)
		writeJSONString(&b, device.DeviceID)
		b.WriteString(`,"displayName":`)
		writeJSONString(&b, device.DisplayName)
		b.WriteString(`,"lastSeenAt":`)
		writeJSONString(&b, device.LastSeenAt)
		b.WriteString(`,"platform":`)
		writeJSONString(&b, device.Platform)
		b.WriteByte('}')
	}
	b.WriteString(`],"format":`)
	writeJSONString(&b, m.Format)
	b.WriteString(`,"prefix":`)
	writeJSONString(&b, m.Prefix)
	b.WriteString(`,"revision":`)
	writeUint(&b, m.Revision)
	b.WriteString(`,"schemaVersion":`)
	writeUint(&b, uint64(m.SchemaVersion))
	b.WriteString(`,"snapshots":[`)
	for i, snapshot := range sortedSnapshots(m.Snapshots) {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"createdAt":`)
		writeJSONString(&b, snapshot.CreatedAt)
		b.WriteString(`,"id":`)
		writeJSONString(&b, snapshot.ID)
		b.WriteString(`,"path":`)
		writeJSONString(&b, snapshot.Path)
		b.WriteString(`,"sha256":`)
		writeJSONString(&b, snapshot.SHA256)
		b.WriteString(`,"upTo":{`)
		keys := make([]string, 0, len(snapshot.UpTo))
		for device := range snapshot.UpTo {
			keys = append(keys, device)
		}
		sort.Strings(keys)
		for j, device := range keys {
			if j > 0 {
				b.WriteByte(',')
			}
			writeJSONString(&b, device)
			b.WriteByte(':')
			writeUint(&b, snapshot.UpTo[device])
		}
		b.WriteString(`}}`)
	}
	b.WriteString(`],"updatedAt":`)
	writeJSONString(&b, m.UpdatedAt)
	b.WriteByte('}')
	return b.String()
}

// ComputeChecksum hashes the canonical JSON with `checksum` excluded.
func (m *Manifest) ComputeChecksum() (string, error) {
	return SHA256Hex([]byte(m.CanonicalJSON())), nil
}

// Seal recomputes and stores the checksum.
func (m *Manifest) Seal() error {
	sum, err := m.ComputeChecksum()
	if err != nil {
		return err
	}
	m.Checksum = sum
	return nil
}

// Verify checks the format, version and checksum of a decoded manifest.
func (m *Manifest) Verify() error {
	if m.SchemaVersion != SchemaVersion {
		return fmt.Errorf("%w: manifest schemaVersion %d", ErrSchemaUnsupported, m.SchemaVersion)
	}
	if m.Format != Format {
		return fmt.Errorf("%w: manifest format %q", ErrSchemaUnsupported, m.Format)
	}
	if m.Checksum == "" {
		return fmt.Errorf("%w: manifest has no checksum", ErrIntegrity)
	}
	expected, err := m.ComputeChecksum()
	if err != nil {
		return err
	}
	if !strings.EqualFold(expected, m.Checksum) {
		return fmt.Errorf("%w: manifest checksum mismatch", ErrIntegrity)
	}
	for _, chunk := range m.Chunks {
		if _, _, _, err := ParseChunkPath(chunk.Path); err != nil {
			return err
		}
		if chunk.Start == 0 || chunk.End < chunk.Start || chunk.MaxSequence != chunk.End {
			return fmt.Errorf("invalid chunk %q (%d-%d/%d)", chunk.Path, chunk.Start, chunk.End, chunk.MaxSequence)
		}
		if chunk.OperationCount <= 0 {
			return fmt.Errorf("invalid chunk %q operationCount %d", chunk.Path, chunk.OperationCount)
		}
	}
	return nil
}

// Cursor returns the highest sequence per device recorded in the manifest.
func (m *Manifest) Cursor() map[string]uint64 {
	cursor := make(map[string]uint64)
	for _, chunk := range m.Chunks {
		if chunk.End > cursor[chunk.DeviceID] {
			cursor[chunk.DeviceID] = chunk.End
		}
	}
	return cursor
}

func sortedChunks(chunks []ManifestChunk) []ManifestChunk {
	out := append([]ManifestChunk(nil), chunks...)
	sort.Slice(out, func(i, j int) bool {
		if out[i].DeviceID != out[j].DeviceID {
			return out[i].DeviceID < out[j].DeviceID
		}
		return out[i].Start < out[j].Start
	})
	return out
}

func sortedSnapshots(snapshots []ManifestSnapshot) []ManifestSnapshot {
	out := append([]ManifestSnapshot(nil), snapshots...)
	sort.Slice(out, func(i, j int) bool {
		if out[i].CreatedAt != out[j].CreatedAt {
			return out[i].CreatedAt < out[j].CreatedAt
		}
		return out[i].ID < out[j].ID
	})
	return out
}

func sortedDevices(devices []ManifestDevice) []ManifestDevice {
	out := append([]ManifestDevice(nil), devices...)
	sort.Slice(out, func(i, j int) bool { return out[i].DeviceID < out[j].DeviceID })
	return out
}

func writeUint(b *strings.Builder, value uint64) {
	b.WriteString(strconv.FormatUint(value, 10))
}

// writeJSONString applies the cross-platform escaping rules described above.
func writeJSONString(b *strings.Builder, value string) {
	b.WriteByte('"')
	for _, r := range value {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		default:
			if r < 0x20 {
				b.WriteString(`\u00`)
				const hexDigits = "0123456789abcdef"
				b.WriteByte(hexDigits[(r>>4)&0xF])
				b.WriteByte(hexDigits[r&0xF])
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
}
