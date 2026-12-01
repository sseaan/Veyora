import { BlurStrategy, ScrollEffectType } from '@kit.UIDesignKit';
import { ImmersiveMaterial } from './ImmersiveMaterial';

/** HDS immersive title bar: gradient blur scroll effect + system material. */
export function immersiveTitleBar(
  mainTitle: ResourceStr,
  actions: Record<string, Object>[] = []
): Record<string, Object> {
  const title: Record<string, Object> = { 'mainTitle': mainTitle };
  const menu: Record<string, Object> = {
    'value': actions,
    'maxCount': actions.length > 0 ? actions.length : 1
  };
  const content: Record<string, Object> = {
    'title': title,
    'menu': menu
  };
  const material: Record<string, Object> = {
    'materialType': ImmersiveMaterial.type(),
    'materialLevel': ImmersiveMaterial.level()
  };
  const scroll: Record<string, Object> = {
    'enableScrollEffect': true,
    'scrollEffectType': ScrollEffectType.GRADIENT_BLUR
  };
  const style: Record<string, Object> = {
    'blurStrategy': BlurStrategy.ENABLE,
    'systemMaterialEffect': material,
    'scrollEffectOpts': scroll
  };
  return {
    'avoidLayoutSafeArea': true,
    'enableComponentSafeArea': false,
    'content': content,
    'style': style
  };
}

export function titleBarAction(
  label: ResourceStr,
  icon: Resource,
  action: () => void
): Record<string, Object> {
  const item: Record<string, Object> = {
    'label': label,
    'icon': icon,
    'isEnabled': true,
    'action': action
  };
  return { 'content': item };
}
