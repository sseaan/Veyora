import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';

/**
 * `sync-v1` object envelope: PBKDF2-HMAC-SHA256 + AES-256-GCM.
 *
 * Mirrors `internal/syncfile` and `SyncCrypto.swift`. The remote path is bound
 * as AAD, every object has its own salt/nonce, and the iteration count travels
 * in the header so it can be raised later without breaking old objects.
 */
export class SyncCryptoError extends Error {
  code: string;

  constructor(code: string, message: string) {
    super(message);
    this.code = code;
  }
}

export const FORMAT_VERSION: number = 1;
export const KDF_PBKDF2_SHA256: number = 1;
export const AEAD_AES_GCM: number = 1;
export const SALT_LENGTH: number = 16;
export const NONCE_LENGTH: number = 12;
export const TAG_LENGTH: number = 16;
export const HEADER_LENGTH: number = 20;
export const DEFAULT_ITERATIONS: number = 600000;
export const MIN_ITERATIONS: number = 10000;
export const MAX_ITERATIONS: number = 5000000;
export const SYNC_FORMAT: string = 'sync-v1';

export interface Envelope {
  version: number;
  kdf: number;
  aead: number;
  iterations: number;
  salt: Uint8Array;
  nonce: Uint8Array;
}

function concat(first: Uint8Array, second: Uint8Array): Uint8Array {
  const result: Uint8Array = new Uint8Array(first.length + second.length);
  result.set(first, 0);
  result.set(second, first.length);
  return result;
}

export function utf8(value: string): Uint8Array {
  return new util.TextEncoder().encodeInto(value);
}

export function fromUtf8(bytes: Uint8Array): string {
  return new util.TextDecoder('utf-8').decodeToString(bytes);
}

export function bytesToHex(bytes: Uint8Array): string {
  let result: string = '';
  for (let i = 0; i < bytes.length; i++) {
    const value: number = bytes[i];
    result += value < 16 ? `0${value.toString(16)}` : value.toString(16);
  }
  return result;
}

export function hexToBytes(hex: string): Uint8Array {
  if (hex.length % 2 !== 0) {
    throw new SyncCryptoError('invalid_configuration', '十六进制长度必须为偶数');
  }
  const bytes: Uint8Array = new Uint8Array(hex.length / 2);
  for (let i = 0; i < bytes.length; i++) {
    const byte: number = parseInt(hex.substring(i * 2, i * 2 + 2), 16);
    if (Number.isNaN(byte)) {
      throw new SyncCryptoError('invalid_configuration', '无效的十六进制');
    }
    bytes[i] = byte;
  }
  return bytes;
}

function writeUint32(target: Uint8Array, offset: number, value: number): void {
  target[offset] = (value >>> 24) & 0xFF;
  target[offset + 1] = (value >>> 16) & 0xFF;
  target[offset + 2] = (value >>> 8) & 0xFF;
  target[offset + 3] = value & 0xFF;
}

function readUint32(source: Uint8Array, offset: number): number {
  return ((source[offset] << 24) | (source[offset + 1] << 16) |
    (source[offset + 2] << 8) | source[offset + 3]) >>> 0;
}

export class SyncCrypto {
  /**
   * AAD = `<prefix>/<path>` with duplicate slashes collapsed. Binding the path
   * makes a moved or renamed object fail authentication.
   */
  static objectAAD(prefix: string, path: string): string {
    const parts: string[] = [];
    const raw: string[] = [prefix, path];
    for (let i = 0; i < raw.length; i++) {
      let value: string = raw[i].trim();
      while (value.startsWith('/')) {
        value = value.substring(1);
      }
      while (value.endsWith('/')) {
        value = value.substring(0, value.length - 1);
      }
      if (value.length > 0) {
        parts.push(value);
      }
    }
    let joined: string = parts.join('/');
    while (joined.indexOf('//') >= 0) {
      joined = joined.replace('//', '/');
    }
    return joined.length === 0 ? '/' : joined;
  }

  static async sha256(bytes: Uint8Array): Promise<Uint8Array> {
    const md: cryptoFramework.Md = cryptoFramework.createMd('SHA256');
    await md.update({ data: bytes });
    const digest: cryptoFramework.DataBlob = await md.digest();
    return digest.data;
  }

  static async sha256Hex(bytes: Uint8Array): Promise<string> {
    return bytesToHex(await SyncCrypto.sha256(bytes));
  }

  static async randomBytes(length: number): Promise<Uint8Array> {
    const random: cryptoFramework.Random = cryptoFramework.createRandom();
    const blob: cryptoFramework.DataBlob = await random.generateRandom(length);
    return blob.data;
  }

  /**
   * Expensive: 600k PBKDF2 iterations per unique salt. Each object carries its
   * own salt, so the cache mainly helps when the same object is read twice
   * (manifest read-back, retries, snapshot verification).
   */
  static async deriveKey(passphrase: string, salt: Uint8Array, iterations: number): Promise<Uint8Array> {
    return DerivedKeyCache.get(passphrase, salt, iterations);
  }

  static async deriveKeyRaw(passphrase: string, salt: Uint8Array, iterations: number): Promise<Uint8Array> {
    if (iterations < MIN_ITERATIONS || iterations > MAX_ITERATIONS) {
      throw new SyncCryptoError('schema_unsupported', `迭代次数越界：${iterations}`);
    }
    const kdf: cryptoFramework.Kdf = cryptoFramework.createKdf('PBKDF2|SHA256');
    const spec: cryptoFramework.PBKDF2Spec = {
      algName: 'PBKDF2',
      password: utf8(passphrase),
      salt: salt,
      iterations: iterations,
      keySize: 32
    };
    const secret: cryptoFramework.DataBlob = await kdf.generateSecret(spec);
    return secret.data;
  }

  static parse(object: Uint8Array): Envelope {
    if (object.length < HEADER_LENGTH) {
      throw new SyncCryptoError('decryption_failed', '对象短于头部');
    }
    if (object[0] !== FORMAT_VERSION || object[1] !== KDF_PBKDF2_SHA256 || object[2] !== AEAD_AES_GCM) {
      throw new SyncCryptoError(
        'schema_unsupported',
        `version=${object[0]} kdf=${object[1]} aead=${object[2]}`
      );
    }
    if (object[3] !== 0) {
      throw new SyncCryptoError('schema_unsupported', '保留字节必须为 0');
    }
    const saltLength: number = readUint32(object, 4);
    const nonceLength: number = readUint32(object, 8);
    const tagLength: number = readUint32(object, 12);
    const iterations: number = readUint32(object, 16);
    if (saltLength !== SALT_LENGTH || nonceLength !== NONCE_LENGTH || tagLength !== TAG_LENGTH) {
      throw new SyncCryptoError('schema_unsupported', 'salt/nonce/tag 长度不符合约定');
    }
    if (iterations < MIN_ITERATIONS || iterations > MAX_ITERATIONS) {
      throw new SyncCryptoError('schema_unsupported', `迭代次数越界：${iterations}`);
    }
    if (object.length < HEADER_LENGTH + SALT_LENGTH + NONCE_LENGTH + TAG_LENGTH) {
      throw new SyncCryptoError('decryption_failed', '对象被截断');
    }
    return {
      version: FORMAT_VERSION,
      kdf: KDF_PBKDF2_SHA256,
      aead: AEAD_AES_GCM,
      iterations: iterations,
      salt: object.slice(HEADER_LENGTH, HEADER_LENGTH + SALT_LENGTH),
      nonce: object.slice(HEADER_LENGTH + SALT_LENGTH, HEADER_LENGTH + SALT_LENGTH + NONCE_LENGTH)
    };
  }

  static async encrypt(
    plaintext: Uint8Array,
    passphrase: string,
    aad: string,
    salt: Uint8Array,
    nonce: Uint8Array,
    iterations: number = DEFAULT_ITERATIONS
  ): Promise<Uint8Array> {
    if (salt.length !== SALT_LENGTH) {
      throw new SyncCryptoError('invalid_configuration', `salt 必须为 ${SALT_LENGTH} 字节`);
    }
    if (nonce.length !== NONCE_LENGTH) {
      throw new SyncCryptoError('invalid_configuration', `nonce 必须为 ${NONCE_LENGTH} 字节`);
    }
    if (iterations < MIN_ITERATIONS || iterations > MAX_ITERATIONS) {
      throw new SyncCryptoError('invalid_configuration', `迭代次数越界：${iterations}`);
    }

    const keyBytes: Uint8Array = await SyncCrypto.deriveKey(passphrase, salt, iterations);
    const generator: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('AES256');
    const key: cryptoFramework.SymKey = await generator.convertKey({ data: keyBytes });
    const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
    const params: cryptoFramework.GcmParamsSpec = {
      algName: 'GcmParamsSpec',
      iv: { data: nonce },
      aad: { data: utf8(aad) },
      authTag: { data: new Uint8Array(0) }
    };
    await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, key, params);
    // doFinal on the whole plaintext returns ciphertext || authTag.
    const sealed: cryptoFramework.DataBlob = await cipher.doFinal({ data: plaintext });
    if (sealed.data.length < TAG_LENGTH) {
      throw new SyncCryptoError('invalid_configuration', 'GCM 输出长度异常');
    }

    const header: Uint8Array = new Uint8Array(HEADER_LENGTH);
    header[0] = FORMAT_VERSION;
    header[1] = KDF_PBKDF2_SHA256;
    header[2] = AEAD_AES_GCM;
    header[3] = 0;
    writeUint32(header, 4, SALT_LENGTH);
    writeUint32(header, 8, NONCE_LENGTH);
    writeUint32(header, 12, TAG_LENGTH);
    writeUint32(header, 16, iterations);

    return concat(concat(concat(header, salt), nonce), sealed.data);
  }

  static async encryptWithFreshSalt(
    plaintext: Uint8Array,
    passphrase: string,
    prefix: string,
    path: string
  ): Promise<Uint8Array> {
    const salt: Uint8Array = await SyncCrypto.randomBytes(SALT_LENGTH);
    const nonce: Uint8Array = await SyncCrypto.randomBytes(NONCE_LENGTH);
    return SyncCrypto.encrypt(
      plaintext,
      passphrase,
      SyncCrypto.objectAAD(prefix, path),
      salt,
      nonce,
      DEFAULT_ITERATIONS
    );
  }

  static async decrypt(
    object: Uint8Array,
    passphrase: string,
    prefix: string,
    path: string
  ): Promise<Uint8Array> {
    return SyncCrypto.decryptWithAAD(object, passphrase, SyncCrypto.objectAAD(prefix, path));
  }

  static async decryptWithAAD(object: Uint8Array, passphrase: string, aad: string): Promise<Uint8Array> {
    const envelope: Envelope = SyncCrypto.parse(object);
    const keyBytes: Uint8Array = await SyncCrypto.deriveKey(passphrase, envelope.salt, envelope.iterations);
    const bodyStart: number = HEADER_LENGTH + SALT_LENGTH + NONCE_LENGTH;
    const sealed: Uint8Array = object.slice(bodyStart);
    if (sealed.length < TAG_LENGTH) {
      throw new SyncCryptoError('decryption_failed', '对象被截断');
    }
    const ciphertext: Uint8Array = sealed.slice(0, sealed.length - TAG_LENGTH);
    const tag: Uint8Array = sealed.slice(sealed.length - TAG_LENGTH);

    const generator: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('AES256');
    const key: cryptoFramework.SymKey = await generator.convertKey({ data: keyBytes });
    const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
    const params: cryptoFramework.GcmParamsSpec = {
      algName: 'GcmParamsSpec',
      iv: { data: envelope.nonce },
      aad: { data: utf8(aad) },
      authTag: { data: tag }
    };
    try {
      await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, key, params);
      const opened: cryptoFramework.DataBlob = await cipher.doFinal({ data: ciphertext });
      return opened.data;
    } catch (error) {
      throw new SyncCryptoError('decryption_failed', '同步口令错误或远端对象被篡改');
    }
  }
}

/** In-memory derived-key cache, mirroring the macOS implementation. */
export class DerivedKeyCache {
  private static readonly LIMIT: number = 64;
  private static entries: Map<string, Uint8Array> = new Map<string, Uint8Array>();

  static async get(passphrase: string, salt: Uint8Array, iterations: number): Promise<Uint8Array> {
    const key: string = `${iterations}|${bytesToHex(salt)}|${await SyncCrypto.sha256Hex(utf8(passphrase))}`;
    const cached: Uint8Array | undefined = DerivedKeyCache.entries.get(key);
    if (cached !== undefined) {
      return cached;
    }
    const derived: Uint8Array = await SyncCrypto.deriveKeyRaw(passphrase, salt, iterations);
    if (DerivedKeyCache.entries.size >= DerivedKeyCache.LIMIT) {
      DerivedKeyCache.entries.clear();
    }
    DerivedKeyCache.entries.set(key, derived);
    return derived;
  }
}
