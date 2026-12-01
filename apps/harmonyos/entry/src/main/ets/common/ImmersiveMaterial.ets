import { hdsMaterial } from '@kit.UIDesignKit';

/**
 * Immersive material policy, following GDUT-Helper: use IMMERSIVE when the
 * device reports it, otherwise degrade to ADAPTIVE instead of requesting an
 * unsupported effect.
 */
export class ImmersiveMaterial {
  static supported(): boolean {
    try {
      const types: hdsMaterial.MaterialType[] = hdsMaterial.getSystemMaterialTypes();
      for (let i = 0; i < types.length; i++) {
        if (types[i] === hdsMaterial.MaterialType.IMMERSIVE) {
          return true;
        }
      }
      return false;
    } catch (error) {
      return false;
    }
  }

  static type(): hdsMaterial.MaterialType {
    return ImmersiveMaterial.supported()
      ? hdsMaterial.MaterialType.IMMERSIVE
      : hdsMaterial.MaterialType.ADAPTIVE;
  }

  static level(): hdsMaterial.MaterialLevel {
    return ImmersiveMaterial.supported()
      ? hdsMaterial.MaterialLevel.EXQUISITE
      : hdsMaterial.MaterialLevel.SMOOTH;
  }
}
