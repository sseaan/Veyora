import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { SyncException } from '../HttpTransport';

/** Binary-friendly HTTP response used by the object stores. */
export interface RawResponse {
  status: number;
  data: Uint8Array;
  etag: string | null;
  contentLength: number | null;
}

export function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, ms);
  });
}

function headerValue(header: Object | null, name: string): string | null {
  if (header === null || header === undefined) {
    return null;
  }
  const record: Record<string, Object> = header as Record<string, Object>;
  const keys: string[] = Object.keys(record);
  const target: string = name.toLowerCase();
  for (let i = 0; i < keys.length; i++) {
    if (keys[i].toLowerCase() === target) {
      const value: Object = record[keys[i]];
      if (value === null || value === undefined) {
        return null;
      }
      return value as string;
    }
  }
  return null;
}

function toBytes(result: Object | null): Uint8Array {
  if (result === null || result === undefined) {
    return new Uint8Array(0);
  }
  if (typeof result === 'string') {
    return new Uint8Array(0);
  }
  if (result instanceof ArrayBuffer) {
    return new Uint8Array(result as ArrayBuffer);
  }
  return new Uint8Array(0);
}

function bodyBuffer(body: Uint8Array): ArrayBuffer {
  const copy: Uint8Array = new Uint8Array(body.length);
  copy.set(body, 0);
  return copy.buffer as ArrayBuffer;
}

function mapNetworkError(error: Object): SyncException {
  const failure: BusinessError = error as BusinessError;
  const message: string = failure.message === undefined ? '网络不可用' : failure.message;
  return new SyncException('offline', `网络不可用：${message}`, true, true);
}

/**
 * Sends one request and retries transient failures (network errors, 429, 5xx)
 * with exponential backoff. The caller maps the final status code.
 */
export async function sendRaw(
  url: string,
  method: http.RequestMethod,
  headers: Record<string, string>,
  body: Uint8Array | null,
  readTimeout: number = 60000
): Promise<RawResponse> {
  let attempt: number = 0;
  while (true) {
    attempt += 1;
    const client: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: method,
        header: headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: readTimeout
      };
      if (body !== null) {
        options.extraData = bodyBuffer(body);
      }
      const response: http.HttpResponse = await client.request(url, options);
      const status: number = response.responseCode;
      const data: Uint8Array = toBytes(response.result);
      if ((status === 429 || status >= 500) && attempt < 3) {
        await sleep(400 * Math.pow(3, attempt - 1) + Math.floor(Math.random() * 150));
        continue;
      }
      const etag: string | null = headerValue(response.header, 'etag');
      let length: number | null = null;
      const rawLength: string | null = headerValue(response.header, 'content-length');
      if (rawLength !== null) {
        const parsed: number = Number(rawLength);
        if (!Number.isNaN(parsed)) {
          length = parsed;
        }
      }
      return { status: status, data: data, etag: etag, contentLength: length };
    } catch (error) {
      if (attempt < 3) {
        await sleep(400 * Math.pow(3, attempt - 1) + Math.floor(Math.random() * 150));
        continue;
      }
      throw mapNetworkError(error as Object);
    } finally {
      client.destroy();
    }
  }
}

export function mapStatus(status: number, body: Uint8Array, code: string): SyncException {
  if (status === 401 || status === 403) {
    return new SyncException('unauthorized', '同步凭据无效或已被拒绝', false);
  }
  let message: string = `HTTP ${status}`;
  if (body.length > 0) {
    try {
      message = new util.TextDecoder('utf-8').decodeToString(body);
    } catch (error) {
      message = `HTTP ${status}`;
    }
  }
  if (status === 412) {
    return new SyncException('precondition_failed', `条件写入失败：${message}`, true);
  }
  if (status === 404) {
    return new SyncException('not_found', `对象不存在：${message}`, false);
  }
  if (status >= 500 || status === 429) {
    return new SyncException('unavailable', `远端服务错误：${message}`, true);
  }
  return new SyncException(code, message, false);
}
