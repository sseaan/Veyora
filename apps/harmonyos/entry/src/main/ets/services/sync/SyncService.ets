import { common } from '@kit.AbilityKit';
import {
  ChangeOperation, PullRequestWire, PushRequestWire, SCHEMA_VERSION
} from '../../domain/Models';
import { DeviceIdentity } from '../../data/DeviceIdentity';
import { SyncStore } from '../../data/SyncStore';
import { SyncException, HttpTransport } from './HttpTransport';
import { Credentials } from './Credentials';
import { fromWireOperation, mergeCursor, toWireOperation } from './Wire';

/**
 * Local-first sync orchestration. Every failure only records a message: the
 * outbox and local library stay fully usable and the next attempt resumes from
 * the stored cursor.
 */
export class SyncService {
  private static context: common.Context | null = null;
  private static transport: HttpTransport | null = null;
  private static syncing: boolean = false;
  private static debounceTimer: number = -1;

  static async initialize(context: common.Context): Promise<void> {
    SyncService.context = context;
    const url: string = await SyncStore.serverURL(context);
    const token: string | null = await Credentials.loadToken();
    if (url.length > 0 && token !== null) {
      SyncService.transport = new HttpTransport(url, token);
      SyncService.publish('idle', '');
    } else {
      SyncService.transport = null;
      SyncService.publish('disabled', '');
    }
    await SyncService.refreshCounts(context);
    if (SyncService.transport !== null) {
      SyncService.requestSync(context, 0);
    }
  }

  static isConfigured(): boolean {
    return SyncService.transport !== null;
  }

  static async connect(context: common.Context, rawURL: string, token: string): Promise<void> {
    const trimmedToken: string = token.trim();
    if (trimmedToken.length === 0) {
      throw new SyncException('invalid_configuration', '请填写同步令牌');
    }
    const url: string = SyncService.normalizeURL(rawURL);
    const candidate: HttpTransport = new HttpTransport(url, trimmedToken);
    await candidate.health();
    await candidate.register(DeviceIdentity.current());

    await Credentials.saveToken(trimmedToken);
    await SyncStore.setServerURL(context, url);
    await SyncStore.setRegistered(context, true);
    SyncService.context = context;
    SyncService.transport = candidate;
    SyncService.publish('idle', '');
    await SyncService.syncNow(context);
  }

  static async disconnect(context: common.Context): Promise<void> {
    if (SyncService.debounceTimer >= 0) {
      clearTimeout(SyncService.debounceTimer);
      SyncService.debounceTimer = -1;
    }
    await Credentials.clear();
    await SyncStore.setServerURL(context, null);
    await SyncStore.setResumeToken(context, '');
    await SyncStore.setRegistered(context, false);
    SyncService.transport = null;
    SyncService.publish('disabled', '');
    await SyncService.refreshCounts(context);
  }

  static requestSync(context: common.Context, delayMs: number = 2000): void {
    if (SyncService.transport === null || SyncService.context === null) {
      return;
    }
    if (SyncService.debounceTimer >= 0) {
      clearTimeout(SyncService.debounceTimer);
    }
    SyncService.debounceTimer = setTimeout(() => {
      SyncService.debounceTimer = -1;
      if (SyncService.context !== null) {
        SyncService.syncNow(SyncService.context);
      }
    }, delayMs);
  }

  static async syncNow(context: common.Context): Promise<void> {
    const transport: HttpTransport | null = SyncService.transport;
    if (transport === null) {
      SyncService.publish('disabled', '');
      return;
    }
    if (SyncService.syncing) {
      return;
    }
    SyncService.syncing = true;
    SyncService.context = context;
    SyncService.publish('syncing', '');
    let changed: boolean = false;
    try {
      if (!await SyncStore.isRegistered(context)) {
        await transport.register(DeviceIdentity.current());
        await SyncStore.setRegistered(context, true);
      }
      await SyncService.pushPending(context, transport);
      changed = await SyncService.pullAll(context, transport);
      await SyncStore.recordSuccess(context);
      SyncService.publish('idle', '');
    } catch (error) {
      const failure: SyncException = error as SyncException;
      const message: string = failure.message !== undefined ? failure.message : '同步失败';
      await SyncStore.recordFailure(context, message);
      SyncService.publish(failure.offline === true ? 'offline' : 'failed', message);
    } finally {
      SyncService.syncing = false;
      await SyncService.refreshCounts(context);
      if (changed) {
        SyncService.bumpLibrary();
      }
    }
  }

  private static async pushPending(context: common.Context, transport: HttpTransport): Promise<void> {
    const pageSize: number = 200;
    for (let page = 0; page < 1000; page++) {
      const operations: ChangeOperation[] = await SyncStore.pendingOperations(context, pageSize);
      if (operations.length === 0) {
        return;
      }
      const request: PushRequestWire = {
        schemaVersion: SCHEMA_VERSION,
        deviceId: DeviceIdentity.deviceId(),
        operations: operations.map(toWireOperation),
        device: DeviceIdentity.current()
      };
      const response = await transport.push(request);
      const rejections: Record<string, string> = {};
      for (let i = 0; i < response.rejected.length; i++) {
        rejections[response.rejected[i].opId] = `${response.rejected[i].code}: ${response.rejected[i].message}`;
      }
      const handled: string[] = [];
      for (let i = 0; i < response.accepted.length; i++) {
        handled.push(response.accepted[i].opId);
      }
      for (let i = 0; i < response.duplicates.length; i++) {
        handled.push(response.duplicates[i]);
      }
      for (let i = 0; i < response.rejected.length; i++) {
        handled.push(response.rejected[i].opId);
      }
      if (handled.length === 0) {
        return;
      }
      await SyncStore.markUploaded(context, handled, rejections);
      if (operations.length < pageSize) {
        return;
      }
    }
  }

  private static async pullAll(context: common.Context, transport: HttpTransport): Promise<boolean> {
    let cursor: Record<string, number> = await SyncStore.cursor(context);
    let resume: string = await SyncStore.resumeToken(context);
    let changed: boolean = false;

    for (let page = 0; page < 1000; page++) {
      const request: PullRequestWire = {
        schemaVersion: SCHEMA_VERSION,
        deviceId: DeviceIdentity.deviceId(),
        cursor: cursor,
        limit: 500,
        includeOwn: false
      };
      if (resume.length > 0) {
        request.resume = resume;
      }
      const response = await transport.pull(request);
      for (let i = 0; i < response.operations.length; i++) {
        const outcome = await SyncStore.applyRemote(context, fromWireOperation(response.operations[i]));
        if (outcome !== null) {
          changed = true;
        }
      }
      cursor = mergeCursor(cursor, response.cursor);
      await SyncStore.setCursor(context, cursor);
      await SyncStore.setResumeToken(context, response.resume);
      resume = response.resume;
      if (!response.hasMore) {
        break;
      }
    }
    return changed;
  }

  static async refreshCounts(context: common.Context): Promise<void> {
    const pending: number = await SyncStore.pendingCount(context);
    const conflicts: number = await SyncStore.unresolvedConflictCount(context);
    const lastSync: string | null = await SyncStore.lastSyncAt(context);
    const error: string | null = await SyncStore.lastError(context);
    AppStorage.setOrCreate('sync.pending', pending);
    AppStorage.setOrCreate('sync.conflicts', conflicts);
    AppStorage.setOrCreate('sync.lastSyncAt', lastSync === null ? '' : lastSync);
    if (error !== null) {
      AppStorage.setOrCreate('sync.error', error);
    }
  }

  static bumpLibrary(): void {
    const current: number | undefined = AppStorage.get<number>('library.revision');
    AppStorage.setOrCreate('library.revision', (current === undefined ? 0 : current) + 1);
  }

  private static publish(phase: string, message: string): void {
    AppStorage.setOrCreate('sync.phase', phase);
    AppStorage.setOrCreate('sync.error', message);
  }

  static normalizeURL(raw: string): string {
    let text: string = raw.trim();
    if (text.length === 0) {
      throw new SyncException('invalid_configuration', '请填写同步服务地址');
    }
    if (text.indexOf('://') < 0) {
      const local: boolean = text.startsWith('localhost') || text.startsWith('127.') || text.startsWith('[::1]');
      text = (local ? 'http://' : 'https://') + text;
    }
    while (text.endsWith('/')) {
      text = text.substring(0, text.length - 1);
    }
    if (!text.startsWith('https://') && !text.startsWith('http://')) {
      throw new SyncException('invalid_configuration', '同步服务地址格式不正确');
    }
    if (text.startsWith('http://')) {
      const hostPart: string = text.substring(7);
      const slash: number = hostPart.indexOf('/');
      const host: string = slash < 0 ? hostPart : hostPart.substring(0, slash);
      const local: boolean = host.startsWith('localhost') || host.startsWith('127.0.0.1') ||
        host.startsWith('[::1]') || host.startsWith('192.168.') || host.startsWith('10.') || host.startsWith('172.');
      if (!local) {
        throw new SyncException('invalid_configuration', '远程地址必须使用 HTTPS');
      }
    }
    return text;
  }
}
