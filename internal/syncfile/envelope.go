// Package syncfile is the reference implementation of the encrypted object
// envelope and the manifest used by the S3 and WebDAV backends.
//
// The clients implement the same bytes in Swift and ArkTS; this package exists
// so the shared fixtures and the contract have one executable definition. It is
// not wired into the server or the clients at runtime.
//
// See contracts/sync/sync-v1-file-format.md for the normative description.
package syncfile

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
)

// Envelope constants. A reader must reject anything outside these bounds.
const (
	FormatVersion = 0x01
	KDFPBKDF2     = 0x01
	AEADAESGCM    = 0x01

	SaltLen  = 16
	NonceLen = 12
	TagLen   = 16

	DefaultIterations = 600_000
	MinIterations     = 10_000
	MaxIterations     = 5_000_000

	keyLen    = 32
	headerLen = 20
)

var (
	// ErrDecryption means the passphrase, the AAD or the ciphertext is wrong.
	// Callers surface it as `decryption_failed` and never touch local data.
	ErrDecryption = errors.New("syncfile: decryption failed")
	// ErrSchemaUnsupported means the object was written by a newer client.
	ErrSchemaUnsupported = errors.New("syncfile: unsupported schema version")
	// ErrIntegrity means the plaintext did not match the expected hash.
	ErrIntegrity = errors.New("syncfile: integrity check failed")
)

// Envelope is the cleartext header of an encrypted object.
type Envelope struct {
	Version    byte
	KDF        byte
	AEAD       byte
	Iterations uint32
	Salt       []byte
	Nonce      []byte
}

// ParseEnvelope validates and decodes the cleartext header.
func ParseEnvelope(object []byte) (Envelope, error) {
	if len(object) < headerLen {
		return Envelope{}, fmt.Errorf("%w: object shorter than header", ErrDecryption)
	}
	env := Envelope{
		Version:    object[0],
		KDF:        object[1],
		AEAD:       object[2],
		Iterations: binary.BigEndian.Uint32(object[16:20]),
	}
	if env.Version != FormatVersion || env.KDF != KDFPBKDF2 || env.AEAD != AEADAESGCM {
		return Envelope{}, fmt.Errorf("%w: version=%d kdf=%d aead=%d", ErrSchemaUnsupported, env.Version, env.KDF, env.AEAD)
	}
	if object[3] != 0 {
		return Envelope{}, fmt.Errorf("%w: reserved byte must be zero", ErrSchemaUnsupported)
	}
	if env.Iterations < MinIterations || env.Iterations > MaxIterations {
		return Envelope{}, fmt.Errorf("%w: iterations %d out of range", ErrSchemaUnsupported, env.Iterations)
	}
	saltLen := binary.BigEndian.Uint32(object[4:8])
	nonceLen := binary.BigEndian.Uint32(object[8:12])
	tagLen := binary.BigEndian.Uint32(object[12:16])
	if saltLen != SaltLen || nonceLen != NonceLen || tagLen != TagLen {
		return Envelope{}, fmt.Errorf("%w: unexpected salt/nonce/tag lengths %d/%d/%d", ErrSchemaUnsupported, saltLen, nonceLen, tagLen)
	}
	body := object[headerLen:]
	if len(body) < SaltLen+NonceLen+TagLen {
		return Envelope{}, fmt.Errorf("%w: truncated object", ErrDecryption)
	}
	env.Salt = append([]byte(nil), body[:SaltLen]...)
	env.Nonce = append([]byte(nil), body[SaltLen:SaltLen+NonceLen]...)
	return env, nil
}

// Encrypt seals plaintext with the versioned envelope. AAD is the remote path
// including the configured prefix; see ObjectAAD.
func Encrypt(plaintext []byte, passphrase, aad string, salt, nonce []byte, iterations uint32) ([]byte, error) {
	if iterations == 0 {
		iterations = DefaultIterations
	}
	if iterations < MinIterations || iterations > MaxIterations {
		return nil, fmt.Errorf("iterations %d out of range", iterations)
	}
	if len(salt) != SaltLen {
		return nil, fmt.Errorf("salt must be %d bytes", SaltLen)
	}
	if len(nonce) != NonceLen {
		return nil, fmt.Errorf("nonce must be %d bytes", NonceLen)
	}
	key, err := DeriveKey(passphrase, salt, iterations)
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	sealed := gcm.Seal(nil, nonce, plaintext, []byte(aad))

	out := make([]byte, 0, headerLen+SaltLen+NonceLen+len(sealed))
	header := make([]byte, headerLen)
	header[0] = FormatVersion
	header[1] = KDFPBKDF2
	header[2] = AEADAESGCM
	header[3] = 0
	binary.BigEndian.PutUint32(header[4:8], SaltLen)
	binary.BigEndian.PutUint32(header[8:12], NonceLen)
	binary.BigEndian.PutUint32(header[12:16], TagLen)
	binary.BigEndian.PutUint32(header[16:20], iterations)
	out = append(out, header...)
	out = append(out, salt...)
	out = append(out, nonce...)
	out = append(out, sealed...)
	return out, nil
}

// Decrypt opens an object produced by Encrypt.
func Decrypt(object []byte, passphrase, aad string) ([]byte, error) {
	env, err := ParseEnvelope(object)
	if err != nil {
		return nil, err
	}
	key, err := DeriveKey(passphrase, env.Salt, env.Iterations)
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	sealed := object[headerLen+SaltLen+NonceLen:]
	plaintext, err := gcm.Open(nil, env.Nonce, sealed, []byte(aad))
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrDecryption, err)
	}
	return plaintext, nil
}

// DeriveKey runs PBKDF2-HMAC-SHA256 with the contract's parameters.
func DeriveKey(passphrase string, salt []byte, iterations uint32) ([]byte, error) {
	if iterations < MinIterations || iterations > MaxIterations {
		return nil, fmt.Errorf("iterations %d out of range", iterations)
	}
	return pbkdf2.Key(sha256.New, passphrase, salt, int(iterations), keyLen)
}

// RandomBytes is a small helper for salts and nonces.
func RandomBytes(n int) ([]byte, error) {
	buf := make([]byte, n)
	if _, err := rand.Read(buf); err != nil {
		return nil, err
	}
	return buf, nil
}
