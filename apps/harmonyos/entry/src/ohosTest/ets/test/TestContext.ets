import { common } from '@kit.AbilityKit';

/** The test ability publishes its context here so fixtures can be read. */
export class TestContext {
  static context: common.Context | null = null;
}
