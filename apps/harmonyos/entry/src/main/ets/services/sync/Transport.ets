import { HealthWire, PullRequestWire, PullResponseWire, PushRequestWire, PushResponseWire, Device } from '../../domain/Models';
import { FileSnapshot } from './file/Manifest';

/**
 * The logical transport interface. The Go service, S3 and WebDAV all implement
 * the same operations so the sync engine never branches on a backend.
 */
export interface SyncTransport {
  health(): Promise<HealthWire>;

  register(device: Device): Promise<Device>;

  push(request: PushRequestWire): Promise<PushResponseWire>;

  pull(request: PullRequestWire): Promise<PullResponseWire>;

  /**
   * File backends can bootstrap a brand-new device from a materialized
   * snapshot; HTTP backends return null. Returning null is always safe.
   */
  latestSnapshot(): Promise<FileSnapshot | null>;
}
