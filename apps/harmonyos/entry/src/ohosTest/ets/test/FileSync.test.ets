import { describe, it, expect } from '@ohos/hypium';
import { util } from '@kit.ArkTS';
import {
  SyncCrypto, SyncCryptoError, DEFAULT_ITERATIONS, bytesToHex, hexToBytes, utf8, fromUtf8
} from '../../../main/ets/services/sync/file/Crypto';
import {
  FileManifest, FileManifestCodec, FileSnapshot, ManifestError, SyncPaths
} from '../../../main/ets/services/sync/file/Manifest';
import {
  MemoryObjectStore, SyncObjectStore, WriteCondition, ifAbsent
} from '../../../main/ets/services/sync/file/ObjectStore';
import { FileTransport } from '../../../main/ets/services/sync/file/FileTransport';
import {
  Device, PushRequestWire, PushResponseWire, PullRequestWire, PullResponseWire, WireOperation, SCHEMA_VERSION
} from '../../../main/ets/domain/Models';
import { VersionStamp } from '../../../main/ets/domain/VersionStamp';
import { nowIso } from '../../../main/ets/domain/Time';
import { SyncException } from '../../../main/ets/services/sync/HttpTransport';
import { TestContext } from './TestContext';

interface EnvelopeVector {
  name: string;
  passphrase: string;
  prefix: string;
  path: string;
  iterations: number;
  saltHex: string;
  nonceHex: string;
  plaintext: string;
  plaintextSha256: string;
  envelopeHex: string;
  tamperedEnvelopeHex: string;
}

interface VectorFile {
  format: string;
  kdf: string;
  aead: string;
  manifestChecksum: string;
  manifestPath: string;
  cases: EnvelopeVector[];
}

const DEVICE_A: string = '11111111-1111-4111-8111-111111111111';
const DEVICE_B: string = '22222222-2222-4222-8222-222222222222';
const PASSPHRASE: string = 'correct horse battery staple';
const PREFIX: string = 'veyora-sync';

function readRaw(path: string): string {
  const context = TestContext.context;
  if (context === null) {
    return '{}';
  }
  const bytes: Uint8Array = context.resourceManager.getRawFileContentSync(path);
  return new util.TextDecoder('utf-8').decodeToString(bytes);
}

function vectors(): VectorFile {
  return JSON.parse(readRaw('fixtures/file-sync/vectors.json')) as VectorFile;
}

function makeOperation(deviceId: string, sequence: number, title: string): WireOperation {
  const stamp: VersionStamp = { deviceId: deviceId, counter: sequence };
  const versions: Record<string, VersionStamp> = {};
  versions['title'] = stamp;
  versions['source'] = stamp;
  versions['status'] = stamp;
  versions['platformNames'] = stamp;
  const payload: Record<string, Object> = {
    'title': title,
    'source': 'local',
    'status': 'backlog',
    'platformNames': ['Steam']
  };
  return {
    opId: util.generateRandomUUID(true),
    deviceId: deviceId,
    sequence: sequence,
    entityType: 'game',
    entityId: util.generateRandomUUID(true),
    operation: 'create',
    payload: payload,
    fieldVersions: versions,
    createdAt: nowIso(),
    schemaVersion: SCHEMA_VERSION
  };
}

function device(deviceId: string): Device {
  return { deviceId: deviceId, displayName: `Device ${deviceId.substring(0, 4)}`, platform: 'harmonyos', lastSeenAt: nowIso() };
}

function pushRequest(deviceId: string, operations: WireOperation[]): PushRequestWire {
  return {
    schemaVersion: SCHEMA_VERSION,
    deviceId: deviceId,
    operations: operations,
    device: device(deviceId)
  };
}

function pullRequest(deviceId: string, cursor: Record<string, number>, limit: number = 500): PullRequestWire {
  return {
    schemaVersion: SCHEMA_VERSION,
    deviceId: deviceId,
    cursor: cursor,
    limit: limit,
    includeOwn: false
  };
}

function makeTransport(store: SyncObjectStore, passphrase: string = PASSPHRASE,
  snapshotProvider: (() => Promise<FileSnapshot>) | null = null): FileTransport {
  return new FileTransport(store, PREFIX, passphrase, 500, 20, 3, snapshotProvider);
}

export default function fileSyncTest() {
  describe('fileSyncCrypto', () => {
    it('reproduces the shared envelope vectors byte for byte', 0, async () => {
      const file: VectorFile = vectors();
      expect(file.format).assertEqual('sync-v1');
      expect(file.kdf).assertEqual('PBKDF2-HMAC-SHA256');
      expect(file.aead).assertEqual('AES-256-GCM');
      for (let i = 0; i < file.cases.length; i++) {
        const vector: EnvelopeVector = file.cases[i];
        const salt: Uint8Array = hexToBytes(vector.saltHex);
        const nonce: Uint8Array = hexToBytes(vector.nonceHex);
        const aad: string = SyncCrypto.objectAAD(vector.prefix, vector.path);
        const object: Uint8Array = await SyncCrypto.encrypt(
          utf8(vector.plaintext),
          vector.passphrase,
          aad,
          salt,
          nonce,
          vector.iterations
        );
        expect(bytesToHex(object)).assertEqual(vector.envelopeHex);
        const plaintext: Uint8Array = await SyncCrypto.decryptWithAAD(object, vector.passphrase, aad);
        expect(fromUtf8(plaintext)).assertEqual(vector.plaintext);
        expect(await SyncCrypto.sha256Hex(plaintext)).assertEqual(vector.plaintextSha256);
      }
    });

    it('rejects tampered objects and moved paths', 0, async () => {
      const file: VectorFile = vectors();
      for (let i = 0; i < file.cases.length; i++) {
        const vector: EnvelopeVector = file.cases[i];
        const aad: string = SyncCrypto.objectAAD(vector.prefix, vector.path);
        let code: string = '';
        try {
          await SyncCrypto.decryptWithAAD(hexToBytes(vector.tamperedEnvelopeHex), vector.passphrase, aad);
        } catch (error) {
          code = (error as SyncCryptoError).code;
        }
        expect(code).assertEqual('decryption_failed');
      }
      const object: Uint8Array = await SyncCrypto.encryptWithFreshSalt(utf8('payload'), PASSPHRASE, PREFIX,
        'manifest.v1.enc');
      let wrongPassphrase: string = '';
      try {
        await SyncCrypto.decrypt(object, 'wrong passphrase', PREFIX, 'manifest.v1.enc');
      } catch (error) {
        wrongPassphrase = (error as SyncCryptoError).code;
      }
      expect(wrongPassphrase).assertEqual('decryption_failed');

      let movedPath: string = '';
      try {
        await SyncCrypto.decrypt(object, PASSPHRASE, PREFIX, 'manifest.v1.bak');
      } catch (error) {
        movedPath = (error as SyncCryptoError).code;
      }
      expect(movedPath).assertEqual('decryption_failed');
    });

    it('rejects unsupported envelope headers', 0, async () => {
      const object: Uint8Array = await SyncCrypto.encryptWithFreshSalt(utf8('x'), PASSPHRASE, PREFIX,
        'manifest.v1.enc');
      const future: Uint8Array = object.slice();
      future[0] = 2;
      let code: string = '';
      try {
        SyncCrypto.parse(future);
      } catch (error) {
        code = (error as SyncCryptoError).code;
      }
      expect(code).assertEqual('schema_unsupported');
    });
  });

  describe('fileSyncManifest', () => {
    it('verifies the checked-in manifest fixture and its shared checksum', 0, async () => {
      const text: string = readRaw('fixtures/file-sync/manifest.json');
      const manifest: FileManifest = FileManifestCodec.decode(text);
      await FileManifestCodec.verify(manifest);
      expect(manifest.checksum).assertEqual(vectors().manifestChecksum);
      expect(FileManifestCodec.cursor(manifest)[DEVICE_A]).assertEqual(3);
      expect(FileManifestCodec.operationCount(manifest)).assertEqual(3);
      expect(manifest.devices.length).assertEqual(2);
      const latest = FileManifestCodec.latestSnapshot(manifest);
      expect(latest === null).assertFalse();
      if (latest !== null) {
        expect(latest.upTo[DEVICE_B]).assertEqual(1);
      }
      // Re-encoding the canonical form must still verify: this is what a rewrite
      // uploads.
      const rewritten: FileManifest = FileManifestCodec.decode(FileManifestCodec.encodedObject(manifest));
      await FileManifestCodec.verify(rewritten);
      expect(rewritten.checksum).assertEqual(manifest.checksum);
    });

    it('rejects a tampered manifest', 0, async () => {
      const manifest: FileManifest = FileManifestCodec.decode(readRaw('fixtures/file-sync/manifest.tampered.json'));
      let code: string = '';
      try {
        await FileManifestCodec.verify(manifest);
      } catch (error) {
        code = (error as ManifestError).code;
      }
      expect(code).assertEqual('integrity_failed');
    });

    it('decodes the snapshot fixture with tombstones', 0, () => {
      const snapshot: FileSnapshot = JSON.parse(readRaw('fixtures/file-sync/snapshot.json')) as FileSnapshot;
      expect(snapshot.games.length).assertEqual(1);
      expect(snapshot.sessions.length).assertEqual(2);
      let tombstones: number = 0;
      for (let i = 0; i < snapshot.sessions.length; i++) {
        if (snapshot.sessions[i].deletedAt !== null) {
          tombstones += 1;
        }
      }
      expect(tombstones).assertEqual(1);
      expect(snapshot.cursor[DEVICE_A]).assertEqual(3);
    });
  });

  describe('fileSyncTransport', () => {
    it('pushes and pulls encrypted chunks between devices', 0, async () => {
      const store: MemoryObjectStore = new MemoryObjectStore();
      const a: FileTransport = makeTransport(store);
      const b: FileTransport = makeTransport(store);
      const operations: WireOperation[] = [
        makeOperation(DEVICE_A, 1, 'Hades'),
        makeOperation(DEVICE_A, 2, 'Celeste')
      ];
      const pushed: PushResponseWire = await a.push(pushRequest(DEVICE_A, operations));
      expect(pushed.accepted.length).assertEqual(2);
      expect(pushed.cursor[DEVICE_A]).assertEqual(2);

      const paths: string[] = store.paths();
      expect(paths.indexOf('manifest.v1.enc') >= 0).assertTrue();
      expect(paths.indexOf(SyncPaths.chunk(DEVICE_A, 1, 2)) >= 0).assertTrue();

      const pulled: PullResponseWire = await b.pull(pullRequest(DEVICE_B, {}));
      expect(pulled.operations.length).assertEqual(2);
      expect(pulled.operations[0].sequence).assertEqual(1);
      expect(pulled.cursor[DEVICE_A]).assertEqual(2);
      expect(pulled.hasMore).assertFalse();
    });

    it('is idempotent and excludes own operations', 0, async () => {
      const store: MemoryObjectStore = new MemoryObjectStore();
      const a: FileTransport = makeTransport(store);
      const operations: WireOperation[] = [makeOperation(DEVICE_A, 1, 'Hades')];
      await a.push(pushRequest(DEVICE_A, operations));
      const second: PushResponseWire = await a.push(pushRequest(DEVICE_A, operations));
      expect(second.accepted.length).assertEqual(0);
      expect(second.duplicates.length).assertEqual(1);

      const own: PullResponseWire = await a.pull(pullRequest(DEVICE_A, {}));
      expect(own.operations.length).assertEqual(0);
    });

    it('pages with hasMore and resumes from the cursor', 0, async () => {
      const store: MemoryObjectStore = new MemoryObjectStore();
      const a: FileTransport = makeTransport(store);
      const b: FileTransport = makeTransport(store);
      const operations: WireOperation[] = [];
      for (let i = 1; i <= 5; i++) {
        operations.push(makeOperation(DEVICE_A, i, `Game ${i}`));
      }
      await a.push(pushRequest(DEVICE_A, operations));

      let cursor: Record<string, number> = {};
      let received: number = 0;
      for (let page = 0; page < 10; page++) {
        const response: PullResponseWire = await b.pull(pullRequest(DEVICE_B, cursor, 2));
        received += response.operations.length;
        cursor = response.cursor;
        if (!response.hasMore) {
          break;
        }
      }
      expect(received).assertEqual(5);
      expect(cursor[DEVICE_A]).assertEqual(5);
    });

    it('rejects a wrong passphrase and a corrupted chunk', 0, async () => {
      const store: MemoryObjectStore = new MemoryObjectStore();
      const a: FileTransport = makeTransport(store);
      await a.push(pushRequest(DEVICE_A, [makeOperation(DEVICE_A, 1, 'Hades')]));

      const wrong: FileTransport = makeTransport(store, 'not the passphrase');
      let wrongCode: string = '';
      try {
        await wrong.pull(pullRequest(DEVICE_B, {}));
      } catch (error) {
        wrongCode = (error as SyncException).code;
      }
      expect(wrongCode).assertEqual('decryption_failed');

      const good: FileTransport = makeTransport(store);
      store.corrupt(SyncPaths.chunk(DEVICE_A, 1, 1));
      let corruptCode: string = '';
      try {
        await good.pull(pullRequest(DEVICE_B, {}));
      } catch (error) {
        corruptCode = (error as SyncException).code;
      }
      expect(corruptCode).assertEqual('decryption_failed');
    });

    it('writes a snapshot and bootstraps a new device from it', 0, async () => {
      const store: MemoryObjectStore = new MemoryObjectStore();
      const snapshot: FileSnapshot = {
        schemaVersion: 1,
        format: 'sync-v1',
        snapshotId: '5f0f2b1c-9f4e-4f0a-9b2c-3d4e5f607182',
        createdAt: nowIso(),
        deviceId: DEVICE_A,
        cursor: {},
        games: [],
        sessions: []
      };
      const provider = (): Promise<FileSnapshot> => Promise.resolve(snapshot);
      const a: FileTransport = new FileTransport(store, PREFIX, PASSPHRASE, 500, 1, 3, provider);
      await a.push(pushRequest(DEVICE_A, [makeOperation(DEVICE_A, 1, 'Hades')]));

      const b: FileTransport = makeTransport(store);
      const loaded: FileSnapshot | null = await b.latestSnapshot();
      expect(loaded === null).assertFalse();
      if (loaded !== null) {
        expect(loaded.snapshotId).assertEqual('5f0f2b1c-9f4e-4f0a-9b2c-3d4e5f607182');
      }

      const manifestObject: Uint8Array | null = store.objectAt('manifest.v1.enc');
      expect(manifestObject === null).assertFalse();
    });

    it('survives a lost manifest because chunks are immutable', 0, async () => {
      const store: MemoryObjectStore = new MemoryObjectStore();
      const a: FileTransport = makeTransport(store);
      const operations: WireOperation[] = [makeOperation(DEVICE_A, 1, 'Hades')];
      await a.push(pushRequest(DEVICE_A, operations));
      store.remove('manifest.v1.enc');

      const retried: PushResponseWire = await a.push(pushRequest(DEVICE_A, operations));
      expect(retried.accepted.length).assertEqual(1);
      const pulled: PullResponseWire = await a.pull(pullRequest(DEVICE_B, {}));
      expect(pulled.operations.length).assertEqual(1);
    });

    it('uses the default iteration count for new objects', 0, async () => {
      const store: MemoryObjectStore = new MemoryObjectStore();
      const a: FileTransport = makeTransport(store);
      await a.push(pushRequest(DEVICE_A, [makeOperation(DEVICE_A, 1, 'Hades')]));
      const object: Uint8Array | null = store.objectAt('manifest.v1.enc');
      expect(object === null).assertFalse();
      if (object !== null) {
        const envelope = SyncCrypto.parse(object);
        expect(envelope.iterations).assertEqual(DEFAULT_ITERATIONS);
      }
    });
  });
}
