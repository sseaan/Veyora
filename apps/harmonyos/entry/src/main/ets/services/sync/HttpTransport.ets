import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  Device, HealthWire, PullRequestWire, PullResponseWire, PushRequestWire, PushResponseWire
} from '../../domain/Models';
import { SyncTransport } from './Transport';
import { FileSnapshot } from './file/Manifest';

export class SyncException extends Error {
  code: string;
  retryable: boolean;
  offline: boolean;

  constructor(code: string, message: string, retryable: boolean = false, offline: boolean = false) {
    super(message);
    this.code = code;
    this.retryable = retryable;
    this.offline = offline;
  }
}

interface ServerErrorBody {
  code: string;
  message: string;
}

interface RegisterBody {
  deviceId: string;
  displayName: string;
  platform: string;
}

/** JSON over HTTP against the self-hosted Go service. */
export class HttpTransport implements SyncTransport {
  private baseURL: string;
  private token: string;

  constructor(baseURL: string, token: string) {
    let normalized: string = baseURL.trim();
    while (normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    this.baseURL = normalized;
    this.token = token;
  }

  async health(): Promise<HealthWire> {
    return this.request<HealthWire>('/v1/health', http.RequestMethod.GET, null, false);
  }

  async register(device: Device): Promise<Device> {
    const body: RegisterBody = {
      deviceId: device.deviceId,
      displayName: device.displayName,
      platform: device.platform
    };
    return this.request<Device>('/v1/devices/register', http.RequestMethod.POST, body, true);
  }

  async push(request: PushRequestWire): Promise<PushResponseWire> {
    return this.request<PushResponseWire>('/v1/sync/push', http.RequestMethod.POST, request, true);
  }

  async pull(request: PullRequestWire): Promise<PullResponseWire> {
    return this.request<PullResponseWire>('/v1/sync/pull', http.RequestMethod.POST, request, true);
  }

  /** HTTP backends are chunk-free, so there is never a snapshot to bootstrap. */
  async latestSnapshot(): Promise<FileSnapshot | null> {
    return null;
  }

  private async request<T>(
    path: string,
    method: http.RequestMethod,
    body: Object | null,
    authenticated: boolean
  ): Promise<T> {
    const client: http.HttpRequest = http.createHttp();
    try {
      const headers: Record<string, string> = { 'Accept': 'application/json' };
      if (authenticated) {
        headers['Authorization'] = `Bearer ${this.token}`;
      }
      if (body !== null) {
        headers['Content-Type'] = 'application/json; charset=utf-8';
      }
      const options: http.HttpRequestOptions = {
        method: method,
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 30000
      };
      if (body !== null) {
        options.extraData = JSON.stringify(body);
      }

      const response: http.HttpResponse = await client.request(this.baseURL + path, options);
      const status: number = response.responseCode;
      const text: string = typeof response.result === 'string'
        ? response.result as string
        : JSON.stringify(response.result);

      if (status < 200 || status >= 300) {
        throw HttpTransport.mapError(status, text);
      }
      try {
        return JSON.parse(text) as T;
      } catch (error) {
        throw new SyncException('decoding_failed', '服务器响应无法解析', false);
      }
    } catch (error) {
      if (error instanceof SyncException) {
        throw error;
      }
      const failure: BusinessError = error as BusinessError;
      throw new SyncException('offline', `网络不可用：${failure.message}`, true, true);
    } finally {
      client.destroy();
    }
  }

  private static mapError(status: number, text: string): SyncException {
    let code: string = 'http_error';
    let message: string = `HTTP ${status}`;
    try {
      const body: ServerErrorBody = JSON.parse(text) as ServerErrorBody;
      if (body.code !== undefined && body.code.length > 0) {
        code = body.code;
      }
      if (body.message !== undefined && body.message.length > 0) {
        message = body.message;
      }
    } catch (error) {
      if (text.length > 0) {
        message = text;
      }
    }
    if (status === 401) {
      return new SyncException('unauthorized', '同步令牌无效或已被撤销', false);
    }
    if (status === 403) {
      return new SyncException('forbidden', `服务器拒绝访问：${message}`, false);
    }
    if (status === 409) {
      return new SyncException('conflict', `同步冲突：${message}`, false);
    }
    if (status === 413 || status === 422) {
      return new SyncException('validation_failed', `服务器拒绝了数据：${message}`, false);
    }
    if (status === 429) {
      return new SyncException('rate_limited', '请求过于频繁，请稍后重试', true);
    }
    if (status === 400) {
      return new SyncException('validation_failed', `服务器拒绝了请求：${message}`, false);
    }
    if (status >= 500) {
      return new SyncException('unavailable', `同步服务错误：${message}`, true);
    }
    return new SyncException(code, message, false);
  }
}
