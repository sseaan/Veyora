import {
  AcceptedOperation, Device, HealthWire, PullRequestWire, PullResponseWire, PushRequestWire,
  PushResponseWire, RejectedOperation, SCHEMA_VERSION, WireOperation
} from '../../../domain/Models';
import { nowIso } from '../../../domain/Time';
import { SyncException } from '../HttpTransport';
import { SyncTransport } from '../Transport';
import {
  FileManifest, FileManifestCodec, FileSnapshot, ManifestChunk, ManifestError, ManifestSnapshotIndex, SnapshotCodec,
  SyncPaths
} from './Manifest';
import { ObjectInfo, SyncObjectStore, ifAbsent, ifMatch } from './ObjectStore';
import { SyncCrypto, SyncCryptoError, fromUtf8, utf8 } from './Crypto';
import { sleep } from './Http';

interface ManifestRead {
  manifest: FileManifest;
  etag: string | null;
}

interface ChunkBatch {
  schemaVersion: number;
  deviceId: string;
  operations: WireOperation[];
}

function cloneCursor(source: Record<string, number>): Record<string, number> {
  const result: Record<string, number> = {};
  const keys: string[] = Object.keys(source);
  for (let i = 0; i < keys.length; i++) {
    result[keys[i]] = source[keys[i]];
  }
  return result;
}

function cursorSequence(cursor: Record<string, number>, deviceId: string): number {
  const value: number = cursor[deviceId];
  return value === undefined ? 0 : value;
}

function advanceCursor(cursor: Record<string, number>, deviceId: string, sequence: number): void {
  if (sequence > cursorSequence(cursor, deviceId)) {
    cursor[deviceId] = sequence;
  }
}

function asSyncException(error: Object): SyncException {
  if (error instanceof SyncException) {
    return error as SyncException;
  }
  if (error instanceof SyncCryptoError) {
    const cryptoError: SyncCryptoError = error as SyncCryptoError;
    return new SyncException(cryptoError.code, cryptoError.message, false);
  }
  if (error instanceof ManifestError) {
    const manifestError: ManifestError = error as ManifestError;
    return new SyncException(manifestError.code, manifestError.message, false);
  }
  const generic: Error = error as Error;
  return new SyncException('unexpected', generic.message === undefined ? '同步失败' : generic.message, false);
}

/**
 * `SyncTransport` over an encrypted object store. The Go service has its own
 * transport; this one implements the S3/WebDAV half of the contract:
 * encrypted immutable chunks + one conditionally-written manifest.
 */
export class FileTransport implements SyncTransport {
  private store: SyncObjectStore;
  private passphrase: string;
  private prefix: string;
  private chunkSize: number;
  private snapshotInterval: number;
  private snapshotRetention: number;
  private snapshotProvider: (() => Promise<FileSnapshot>) | null;

  constructor(
    store: SyncObjectStore,
    prefix: string,
    passphrase: string,
    chunkSize: number = 500,
    snapshotInterval: number = 20,
    snapshotRetention: number = 3,
    snapshotProvider: (() => Promise<FileSnapshot>) | null = null
  ) {
    this.store = store;
    this.prefix = prefix;
    this.passphrase = passphrase;
    this.chunkSize = chunkSize;
    this.snapshotInterval = snapshotInterval;
    this.snapshotRetention = snapshotRetention;
    this.snapshotProvider = snapshotProvider;
  }

  // MARK: - SyncTransport

  async health(): Promise<HealthWire> {
    const manifest: FileManifest = await this.readOrCreateManifest();
    return {
      status: 'ok',
      schemaVersion: SCHEMA_VERSION,
      serverTime: manifest.updatedAt
    };
  }

  async register(device: Device): Promise<Device> {
    await this.mutateManifest((manifest: FileManifest): void => {
      FileManifestCodec.upsertDevice(manifest, device.deviceId, device.displayName, device.platform, nowIso());
    });
    return device;
  }

  async push(request: PushRequestWire): Promise<PushResponseWire> {
    const operations: WireOperation[] = request.operations.slice();
    operations.sort((left: WireOperation, right: WireOperation): number => left.sequence - right.sequence);

    let manifest: FileManifest = await this.readOrCreateManifest();
    const remoteCursor: Record<string, number> = FileManifestCodec.cursor(manifest);

    const pending: WireOperation[] = [];
    const duplicates: string[] = [];
    const rejected: RejectedOperation[] = [];
    for (let i = 0; i < operations.length; i++) {
      const operation: WireOperation = operations[i];
      if (operation.deviceId !== request.deviceId) {
        rejected.push({
          opId: operation.opId,
          code: 'validation_failed',
          message: '操作作者与推送设备不一致'
        });
        continue;
      }
      if (operation.sequence <= cursorSequence(remoteCursor, operation.deviceId)) {
        duplicates.push(operation.opId);
      } else {
        pending.push(operation);
      }
    }

    const accepted: AcceptedOperation[] = [];
    const chunks: ManifestChunk[] = [];
    const runs: WireOperation[][] = this.contiguousRuns(pending);
    for (let r = 0; r < runs.length; r++) {
      const slices: WireOperation[][] = this.split(runs[r], this.chunkSize);
      for (let s = 0; s < slices.length; s++) {
        const slice: WireOperation[] = slices[s];
        if (slice.length === 0) {
          continue;
        }
        const first: WireOperation = slice[0];
        const last: WireOperation = slice[slice.length - 1];
        const path: string = SyncPaths.chunk(request.deviceId, first.sequence, last.sequence);
        const batch: ChunkBatch = {
          schemaVersion: SCHEMA_VERSION,
          deviceId: request.deviceId,
          operations: slice
        };
        const plaintext: string = JSON.stringify(batch);
        const sha256: string = await this.putImmutable(path, plaintext);
        chunks.push({
          deviceId: request.deviceId.toLowerCase(),
          start: first.sequence,
          end: last.sequence,
          path: path,
          operationCount: slice.length,
          maxSequence: last.sequence,
          sha256: sha256
        });
        for (let i = 0; i < slice.length; i++) {
          accepted.push({ opId: slice[i].opId, sequence: slice[i].sequence });
        }
      }
    }

    let deviceIsNew: boolean = true;
    for (let i = 0; i < manifest.devices.length; i++) {
      if (manifest.devices[i].deviceId === request.device.deviceId.toLowerCase()) {
        deviceIsNew = false;
        break;
      }
    }
    if (chunks.length > 0 || deviceIsNew) {
      manifest = await this.mutateManifest((current: FileManifest): void => {
        FileManifestCodec.upsertDevice(
          current,
          request.device.deviceId,
          request.device.displayName,
          request.device.platform,
          nowIso()
        );
        FileManifestCodec.addChunks(current, chunks, nowIso());
      });
    }

    manifest = await this.createSnapshotIfNeeded(manifest);

    return {
      accepted: accepted,
      duplicates: duplicates,
      rejected: rejected,
      cursor: FileManifestCodec.cursor(manifest)
    };
  }

  async pull(request: PullRequestWire): Promise<PullResponseWire> {
    const read: ManifestRead | null = await this.readManifestRetrying();
    if (read === null) {
      return {
        operations: [],
        cursor: cloneCursor(request.cursor),
        resume: '',
        hasMore: false,
        devices: []
      };
    }
    const manifest: FileManifest = read.manifest;
    const limit: number = request.limit === undefined ? 500 : request.limit;
    const cursor: Record<string, number> = cloneCursor(request.cursor);
    const operations: WireOperation[] = [];

    const deviceIds: string[] = [];
    for (let i = 0; i < manifest.chunks.length; i++) {
      if (deviceIds.indexOf(manifest.chunks[i].deviceId) < 0) {
        deviceIds.push(manifest.chunks[i].deviceId);
      }
    }
    deviceIds.sort();

    let stopped: boolean = false;
    for (let d = 0; d < deviceIds.length && !stopped; d++) {
      const deviceId: string = deviceIds[d];
      if (deviceId === request.deviceId.toLowerCase() && !request.includeOwn) {
        continue;
      }
      const chunks: ManifestChunk[] = FileManifestCodec.chunksFor(manifest, deviceId);
      for (let c = 0; c < chunks.length; c++) {
        const chunk: ManifestChunk = chunks[c];
        if (chunk.end <= cursorSequence(cursor, deviceId)) {
          continue;
        }
        const batch: ChunkBatch = await this.readChunk(chunk);
        for (let i = 0; i < batch.operations.length; i++) {
          const operation: WireOperation = batch.operations[i];
          if (operation.sequence <= cursorSequence(cursor, deviceId)) {
            continue;
          }
          operations.push(operation);
          advanceCursor(cursor, deviceId, operation.sequence);
          if (operations.length >= limit) {
            stopped = true;
            break;
          }
        }
        if (stopped) {
          break;
        }
      }
    }

    let hasMore: boolean = false;
    for (let d = 0; d < deviceIds.length; d++) {
      const deviceId: string = deviceIds[d];
      if (deviceId === request.deviceId.toLowerCase() && !request.includeOwn) {
        continue;
      }
      const chunks: ManifestChunk[] = FileManifestCodec.chunksFor(manifest, deviceId);
      for (let c = 0; c < chunks.length; c++) {
        if (chunks[c].end > cursorSequence(cursor, deviceId)) {
          hasMore = true;
          break;
        }
      }
      if (hasMore) {
        break;
      }
    }

    const devices: Device[] = manifest.devices.map((entry): Device => {
      return {
        deviceId: entry.deviceId,
        displayName: entry.displayName,
        platform: entry.platform,
        lastSeenAt: entry.lastSeenAt
      };
    });

    return {
      operations: operations,
      cursor: cursor,
      resume: '',
      hasMore: hasMore,
      devices: devices
    };
  }

  async latestSnapshot(): Promise<FileSnapshot | null> {
    const read: ManifestRead | null = await this.readManifestRetrying();
    if (read === null) {
      return null;
    }
    const index: ManifestSnapshotIndex | null = FileManifestCodec.latestSnapshot(read.manifest);
    if (index === null) {
      return null;
    }
    try {
      const object = await this.store.read(index.path);
      if (object === null) {
        return null;
      }
      const text: string = await this.decrypt(object.data, index.path);
      const digest: string = await SyncCrypto.sha256Hex(utf8(text));
      if (digest !== index.sha256.toLowerCase()) {
        return null;
      }
      return SnapshotCodec.decode(text);
    } catch (error) {
      // A corrupt snapshot is an optimisation loss, never a data loss: chunks
      // remain authoritative.
      return null;
    }
  }

  // MARK: - Manifest plumbing

  private async readOrCreateManifest(): Promise<FileManifest> {
    const read: ManifestRead | null = await this.readManifestRetrying();
    if (read !== null) {
      return read.manifest;
    }
    return this.mutateManifest((manifest: FileManifest): void => {
      manifest.updatedAt = nowIso();
    });
  }

  private async readManifestRetrying(): Promise<ManifestRead | null> {
    try {
      return await this.readManifest();
    } catch (error) {
      const failure: SyncException = asSyncException(error as Object);
      if (failure.code !== 'integrity_failed') {
        throw failure;
      }
      await sleep(150);
      return this.readManifest();
    }
  }

  private async readManifest(): Promise<ManifestRead | null> {
    const object = await this.store.read(SyncPaths.MANIFEST);
    if (object === null) {
      return null;
    }
    const text: string = await this.decrypt(object.data, SyncPaths.MANIFEST);
    const manifest: FileManifest = FileManifestCodec.decode(text);
    await FileManifestCodec.verify(manifest);
    if (manifest.prefix !== this.prefix) {
      throw new SyncException('invalid_configuration', '远端 manifest 的 prefix 与配置不一致', false);
    }
    return { manifest: manifest, etag: object.etag };
  }

  private async mutateManifest(mutate: (manifest: FileManifest) => void): Promise<FileManifest> {
    let lastError: SyncException = new SyncException('precondition_failed', 'manifest 连续冲突', true);
    for (let attempt = 0; attempt < 5; attempt++) {
      try {
        const existing: ManifestRead | null = await this.readManifest();
        const manifest: FileManifest = existing === null
          ? FileManifestCodec.fresh(this.prefix, nowIso())
          : existing.manifest;
        mutate(manifest);
        manifest.revision = (existing === null ? 0 : existing.manifest.revision) + 1;
        manifest.updatedAt = nowIso();
        await FileManifestCodec.seal(manifest);
        const data: Uint8Array = await this.encryptObject(FileManifestCodec.encodedObject(manifest), SyncPaths.MANIFEST);
        const condition = existing === null || existing.etag === null
          ? ifAbsent()
          : ifMatch(existing.etag);
        await this.store.write(SyncPaths.MANIFEST, data, condition);

        // Read-back verification also protects servers without conditional writes.
        const written = await this.store.read(SyncPaths.MANIFEST);
        if (written !== null) {
          const current: FileManifest = FileManifestCodec.decode(
            await this.decrypt(written.data, SyncPaths.MANIFEST)
          );
          if (current.revision !== manifest.revision) {
            throw new SyncException('precondition_failed', 'manifest 被其他设备更新', true);
          }
        }
        return manifest;
      } catch (error) {
        const failure: SyncException = asSyncException(error as Object);
        if (failure.code !== 'precondition_failed' && failure.code !== 'integrity_failed') {
          throw failure;
        }
        lastError = failure;
        await sleep(120 * (attempt + 1));
      }
    }
    throw lastError;
  }

  private async createSnapshotIfNeeded(manifest: FileManifest): Promise<FileManifest> {
    if (this.snapshotProvider === null) {
      return manifest;
    }
    const latest: ManifestSnapshotIndex | null = FileManifestCodec.latestSnapshot(manifest);
    let newChunks: number = 0;
    for (let i = 0; i < manifest.chunks.length; i++) {
      const chunk: ManifestChunk = manifest.chunks[i];
      const upTo: number = latest === null ? 0 : (latest.upTo[chunk.deviceId] === undefined
        ? 0 : latest.upTo[chunk.deviceId]);
      if (chunk.end > upTo) {
        newChunks += 1;
      }
    }
    if (latest !== null && newChunks < this.snapshotInterval) {
      return manifest;
    }
    try {
      const snapshot: FileSnapshot = await this.snapshotProvider();
      const text: string = SnapshotCodec.encode(snapshot);
      const sha256: string = await this.putImmutable(SyncPaths.snapshot(snapshot.snapshotId), text);
      return await this.mutateManifest((current: FileManifest): void => {
        const index: ManifestSnapshotIndex = {
          id: snapshot.snapshotId,
          path: SyncPaths.snapshot(snapshot.snapshotId),
          upTo: FileManifestCodec.cursor(current),
          createdAt: snapshot.createdAt,
          sha256: sha256
        };
        FileManifestCodec.addSnapshot(current, index, this.snapshotRetention, nowIso());
      });
    } catch (error) {
      // Snapshots only shorten a first sync; failure must not fail the push.
      return manifest;
    }
  }

  // MARK: - Objects

  private async putImmutable(path: string, plaintext: string): Promise<string> {
    const sha256: string = await SyncCrypto.sha256Hex(utf8(plaintext));
    const data: Uint8Array = await this.encryptObject(plaintext, path);
    try {
      await this.store.write(path, data, ifAbsent());
    } catch (error) {
      const failure: SyncException = asSyncException(error as Object);
      if (failure.code !== 'precondition_failed') {
        throw failure;
      }
      const existing = await this.store.read(path);
      if (existing !== null) {
        let existingText: string = '';
        try {
          existingText = await this.decrypt(existing.data, path);
        } catch (decryptError) {
          throw new SyncException(
            'conflict',
            `远端块无法解密，可能是另一组口令写入的数据：${path}`,
            false
          );
        }
        if ((await SyncCrypto.sha256Hex(utf8(existingText))) !== sha256) {
          throw new SyncException('conflict', `远端块内容不一致：${path}`, false);
        }
      }
    }
    const info: ObjectInfo | null = await this.store.head(path);
    if (info !== null && info.size !== data.length) {
      throw new SyncException('integrity_failed', `对象长度不符：${path}`, true);
    }
    return sha256;
  }

  private async readChunk(chunk: ManifestChunk): Promise<ChunkBatch> {
    const object = await this.store.read(chunk.path);
    if (object === null) {
      throw new SyncException('not_found', `缺少变更块：${chunk.path}`, false);
    }
    const text: string = await this.decrypt(object.data, chunk.path);
    const digest: string = await SyncCrypto.sha256Hex(utf8(text));
    if (digest !== chunk.sha256.toLowerCase()) {
      throw new SyncException('integrity_failed', `变更块校验失败：${chunk.path}`, true);
    }
    const batch: ChunkBatch = JSON.parse(text) as ChunkBatch;
    if (batch.deviceId.toLowerCase() !== chunk.deviceId) {
      throw new SyncException('integrity_failed', `变更块设备不匹配：${chunk.path}`, true);
    }
    if (batch.operations.length === 0 ||
      batch.operations[0].sequence !== chunk.start ||
      batch.operations[batch.operations.length - 1].sequence !== chunk.end) {
      throw new SyncException('integrity_failed', `变更块与索引区间不一致：${chunk.path}`, true);
    }
    return batch;
  }

  private async encryptObject(plaintext: string, path: string): Promise<Uint8Array> {
    return SyncCrypto.encryptWithFreshSalt(utf8(plaintext), this.passphrase, this.prefix, path);
  }

  private async decrypt(data: Uint8Array, path: string): Promise<string> {
    return fromUtf8(await SyncCrypto.decrypt(data, this.passphrase, this.prefix, path));
  }

  // MARK: - Ranges

  private contiguousRuns(operations: WireOperation[]): WireOperation[][] {
    const runs: WireOperation[][] = [];
    let current: WireOperation[] = [];
    for (let i = 0; i < operations.length; i++) {
      if (current.length > 0 && operations[i].sequence !== current[current.length - 1].sequence + 1) {
        runs.push(current);
        current = [];
      }
      current.push(operations[i]);
    }
    if (current.length > 0) {
      runs.push(current);
    }
    return runs;
  }

  private split(operations: WireOperation[], size: number): WireOperation[][] {
    if (size <= 0) {
      return operations.length === 0 ? [] : [operations];
    }
    const slices: WireOperation[][] = [];
    for (let i = 0; i < operations.length; i += size) {
      slices.push(operations.slice(i, Math.min(i + size, operations.length)));
    }
    return slices;
  }

}
