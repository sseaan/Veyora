/**
 * Design tokens. Colors follow HarmonyOS semantic system tokens so light/dark
 * mode and the user's accent color are handled by the platform; the brand
 * purple is the one deliberate exception (it identifies Veyora).
 */
export const ACCENT: string = '#6F5AE7';
export const ACCENT_SOFT: string = '#EFEBFF';

/** Theme-aware surfaces. Every one has a dark variant in resources/dark. */
export const CHIP_BG: ResourceColor = $r('app.color.chip_bg');
export const CARD_ALT_BG: ResourceColor = $r('app.color.card_alt_bg');
export const ACCENT_SOFT_BG: ResourceColor = $r('app.color.accent_soft_bg');
export const ACCENT_SOFT_BORDER: ResourceColor = $r('app.color.accent_soft_border');
export const ON_ACCENT: ResourceColor = $r('app.color.on_accent');
export const DANGER_TEXT: ResourceColor = $r('app.color.danger_text');
export const DANGER_SOFT_BG: ResourceColor = $r('app.color.danger_soft_bg');
export const SUCCESS_TEXT: ResourceColor = $r('app.color.success_text');
export const SUCCESS_SOFT_BG: ResourceColor = $r('app.color.success_soft_bg');
export const WARNING_TEXT: ResourceColor = $r('app.color.warning_text');
export const WARNING_SOFT_BG: ResourceColor = $r('app.color.warning_soft_bg');
export const NEUTRAL_TEXT: ResourceColor = $r('app.color.neutral_text');
export const NEUTRAL_SOFT_BG: ResourceColor = $r('app.color.neutral_soft_bg');
export const STAR_COLOR: ResourceColor = $r('app.color.star');
export const HEAT_0: ResourceColor = $r('app.color.heat_0');
export const HEAT_1: ResourceColor = $r('app.color.heat_1');
export const HEAT_2: ResourceColor = $r('app.color.heat_2');
export const HEAT_3: ResourceColor = $r('app.color.heat_3');
export const HEAT_4: ResourceColor = $r('app.color.heat_4');
export const SCRIM_LIGHT: ResourceColor = $r('app.color.scrim_light');
export const SHEET_BG: ResourceColor = $r('app.color.sheet_bg');
export const SHEET_CARD_BG: ResourceColor = $r('app.color.sheet_card_bg');
export const SHEET_RADIUS: number = 32;

export const TEXT_PRIMARY: ResourceColor = $r('sys.color.font_primary');
export const TEXT_SECONDARY: ResourceColor = $r('sys.color.font_secondary');
export const TEXT_TERTIARY: ResourceColor = $r('sys.color.font_tertiary');
export const PAGE_BG: ResourceColor = $r('sys.color.ohos_id_color_sub_background');
export const CARD_BG: ResourceColor = $r('sys.color.ohos_id_color_card_bg');
export const DIVIDER: ResourceColor = $r('sys.color.ohos_id_color_list_separator');

export const SPACE_XS: number = 4;
export const SPACE_SM: number = 8;
export const SPACE_MD: number = 12;
export const SPACE_LG: number = 16;
export const SPACE_XL: number = 24;
export const CARD_RADIUS: number = 20;
export const CONTENT_BOTTOM_INSET: number = 104;

export function cardShadow(): ShadowOptions {
  return { radius: 18, color: '#14000000', offsetX: 0, offsetY: 6 };
}

export function statusColor(status: string): ResourceColor {
  switch (status) {
    case 'playing': return ACCENT;
    case 'completed': return SUCCESS_TEXT;
    case 'paused': return WARNING_TEXT;
    case 'dropped': return DANGER_TEXT;
    default: return NEUTRAL_TEXT;
  }
}

export function statusBackground(status: string): ResourceColor {
  switch (status) {
    case 'playing': return ACCENT_SOFT_BG;
    case 'completed': return SUCCESS_SOFT_BG;
    case 'paused': return WARNING_SOFT_BG;
    case 'dropped': return DANGER_SOFT_BG;
    default: return NEUTRAL_SOFT_BG;
  }
}

function hslToHex(hue: number, saturation: number, lightness: number): string {
  const s: number = saturation / 100;
  const l: number = lightness / 100;
  const c: number = (1 - Math.abs(2 * l - 1)) * s;
  const h: number = (hue % 360) / 60;
  const x: number = c * (1 - Math.abs((h % 2) - 1));
  let r: number = 0;
  let g: number = 0;
  let b: number = 0;
  if (h < 1) {
    r = c;
    g = x;
  } else if (h < 2) {
    r = x;
    g = c;
  } else if (h < 3) {
    g = c;
    b = x;
  } else if (h < 4) {
    g = x;
    b = c;
  } else if (h < 5) {
    r = x;
    b = c;
  } else {
    r = c;
    b = x;
  }
  const m: number = l - c / 2;
  const toHex = (value: number): string => {
    const scaled: number = Math.round((value + m) * 255);
    const clamped: number = Math.max(0, Math.min(255, scaled));
    return clamped < 16 ? `0${clamped.toString(16)}` : clamped.toString(16);
  };
  return `#${toHex(r)}${toHex(g)}${toHex(b)}`;
}

export function coverColors(title: string): [string, number][] {
  let hash: number = 0;
  for (let i = 0; i < title.length; i++) {
    hash = (hash * 31 + title.charCodeAt(i)) & 0xFFFF;
  }
  const hue: number = hash % 360;
  const colors: [string, number][] = [
    [hslToHex(hue, 52, 64), 0],
    [hslToHex((hue + 40) % 360, 62, 42), 1]
  ];
  return colors;
}
