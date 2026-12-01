import fixturesTest from './Fixtures.test';
import fileSyncTest from './FileSync.test';
import steamTest from './Steam.test';

export default function testsuite() {
  fixturesTest();
  fileSyncTest();
  steamTest();
}
