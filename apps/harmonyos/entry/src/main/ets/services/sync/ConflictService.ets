import { common } from '@kit.AbilityKit';
import { ConflictRecord, Game, PlaySession } from '../../domain/Models';
import { applyGameField, applySessionField } from '../../domain/FieldApply';
import { GameStore } from '../../data/GameStore';
import { SessionStore } from '../../data/SessionStore';
import { SyncStore } from '../../data/SyncStore';
import { SyncService } from './SyncService';

/** Resolves a detected field conflict by re-applying the chosen value as a new local edit. */
export class ConflictService {
  static async resolve(
    context: common.Context,
    conflict: ConflictRecord,
    keepRemote: boolean
  ): Promise<void> {
    const value: string = keepRemote ? conflict.remoteValue : conflict.localValue;
    if (conflict.entityType === 'game') {
      await GameStore.update(context, conflict.entityId, (game: Game) => {
        applyGameField(game, conflict.field, value);
      });
    } else {
      await SessionStore.update(context, conflict.entityId, (session: PlaySession) => {
        applySessionField(session, conflict.field, value);
      });
    }
    await SyncStore.markResolved(context, conflict.id, keepRemote ? 'keptRemote' : 'keptLocal');
    SyncService.bumpLibrary();
    SyncService.requestSync(context, 0);
    await SyncService.refreshCounts(context);
  }

  static async markResolved(context: common.Context, id: string): Promise<void> {
    await SyncStore.markResolved(context, id, 'merged');
    SyncService.bumpLibrary();
    await SyncService.refreshCounts(context);
  }
}
