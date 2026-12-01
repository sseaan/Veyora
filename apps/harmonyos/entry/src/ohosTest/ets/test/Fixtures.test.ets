import { describe, it, expect } from '@ohos/hypium';
import { util } from '@kit.ArkTS';
import { MergeEngine } from '../../../main/ets/domain/MergeEngine';
import { ConflictRecord, EntityRecord, WireOperation } from '../../../main/ets/domain/Models';
import { fromWireOperation } from '../../../main/ets/services/sync/Wire';
import { CivilDate } from '../../../main/ets/domain/CivilDate';
import { Statistics, StatsDataset } from '../../../main/ets/domain/Statistics';
import { TestContext } from './TestContext';

interface Counts {
  total?: number;
  live?: number;
}

interface Scenario {
  operations: WireOperation[];
  expected: ScenarioExpected;
}

interface ScenarioExpected {
  games?: Counts;
  sessions?: Counts;
  conflictCount?: number;
  fields?: Record<string, Record<string, Object>>;
}

interface StatsExpected {
  summary: StatsSummaryExpected;
}

interface StatsSummaryExpected {
  gameCount: number;
  sessionCount: number;
  totalLocalSeconds: number;
  totalImportedSeconds: number;
  totalSeconds: number;
  activeDays: number;
  completedCount: number;
  backlogCount: number;
}

function readRaw(path: string): string {
  const context = TestContext.context;
  if (context === null) {
    return '{}';
  }
  const bytes: Uint8Array = context.resourceManager.getRawFileContentSync(path);
  return new util.TextDecoder('utf-8').decodeToString(bytes);
}

function replay(path: string): Map<string, EntityRecord> {
  const scenario: Scenario = JSON.parse(readRaw(path)) as Scenario;
  const records: Map<string, EntityRecord> = new Map<string, EntityRecord>();
  const conflicts: ConflictRecord[] = [];
  for (let i = 0; i < scenario.operations.length; i++) {
    const operation = fromWireOperation(scenario.operations[i]);
    const existing: EntityRecord | null = records.has(operation.entityId) ? records.get(operation.entityId) as EntityRecord : null;
    const outcome = MergeEngine.apply(operation, existing);
    records.set(operation.entityId, outcome.record);
    for (let j = 0; j < outcome.conflicts.length; j++) {
      conflicts.push(outcome.conflicts[j]);
    }
  }
  if (scenario.expected.conflictCount !== undefined) {
    expect(conflicts.length).assertEqual(scenario.expected.conflictCount);
  }
  if (scenario.expected.games !== undefined && scenario.expected.games.total !== undefined) {
    let games: number = 0;
    records.forEach((record: EntityRecord) => {
      if (record.type === 'game') {
        games += 1;
      }
    });
    expect(games).assertEqual(scenario.expected.games.total);
  }
  if (scenario.expected.sessions !== undefined && scenario.expected.sessions.total !== undefined) {
    let sessions: number = 0;
    records.forEach((record: EntityRecord) => {
      if (record.type === 'playSession') {
        sessions += 1;
      }
    });
    expect(sessions).assertEqual(scenario.expected.sessions.total);
  }
  if (scenario.expected.fields !== undefined) {
    const fields: Record<string, Record<string, Object>> = scenario.expected.fields;
    const ids: string[] = Object.keys(fields);
    for (let i = 0; i < ids.length; i++) {
      const record: EntityRecord | undefined = records.get(ids[i]);
      expect(record !== undefined).assertTrue();
      if (record === undefined) {
        continue;
      }
      const expectations: Record<string, Object> = fields[ids[i]];
      const title: Object | undefined = expectations['title'];
      if (title !== undefined) {
        expect(MergeEngine.recordToGame(record).title).assertEqual(title as string);
      }
      const deleted: Object | undefined = expectations['deleted'];
      if (deleted !== undefined) {
        const isDeleted: boolean = record.fields['deletedAt'] !== undefined && record.fields['deletedAt'] !== 'null';
        expect(isDeleted).assertEqual(deleted as boolean);
      }
    }
  }
  return records;
}

export default function fixturesTest() {
  describe('VeyoraFixtures', () => {
    it('civilDateArithmetic', 0, () => {
      expect(CivilDate.addDays('2026-02-28', 1)).assertEqual('2026-03-01');
      expect(CivilDate.addMonths('2026-01-31', 1)).assertEqual('2026-02-28');
      expect(CivilDate.startOfWeek('2026-01-03', 1)).assertEqual('2025-12-29');
      expect(CivilDate.isValid('2026-02-30')).assertFalse();
    });

    it('offlineSessionsMerge', 0, () => {
      const records = replay('fixtures/sync/two-device-offline-sessions.json');
      expect(records.size).assertEqual(3);
    });

    it('concurrentFieldConflict', 0, () => {
      replay('fixtures/sync/concurrent-same-field.json');
    });

    it('differentFieldsMergeWithoutConflict', 0, () => {
      replay('fixtures/sync/concurrent-different-fields.json');
    });

    it('deleteIsNotResurrected', 0, () => {
      replay('fixtures/sync/delete-not-resurrected.json');
    });

    it('restoreAfterDelete', 0, () => {
      replay('fixtures/sync/restore-after-delete.json');
    });

    it('statisticsSummaryMatchesGo', 0, () => {
      const dataset: StatsDataset = JSON.parse(readRaw('fixtures/stats/dataset.json')) as StatsDataset;
      const expected: StatsExpected = JSON.parse(readRaw('fixtures/stats/expected.json')) as StatsExpected;
      const summary = Statistics.summarize(dataset);
      expect(summary.gameCount).assertEqual(expected.summary.gameCount);
      expect(summary.sessionCount).assertEqual(expected.summary.sessionCount);
      expect(summary.totalLocalSeconds).assertEqual(expected.summary.totalLocalSeconds);
      expect(summary.totalImportedSeconds).assertEqual(expected.summary.totalImportedSeconds);
      expect(summary.totalSeconds).assertEqual(expected.summary.totalSeconds);
      expect(summary.activeDays).assertEqual(expected.summary.activeDays);
      expect(summary.completedCount).assertEqual(expected.summary.completedCount);
      expect(summary.backlogCount).assertEqual(expected.summary.backlogCount);
    });
  });
}
