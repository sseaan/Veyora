import fixturesTest from './Fixtures.test';
import fileSyncTest from './FileSync.test';
import steamTest from './Steam.test';
import dashboardTest from './Dashboard.test';

export default function testsuite() {
  fixturesTest();
  fileSyncTest();
  steamTest();
  dashboardTest();
}
