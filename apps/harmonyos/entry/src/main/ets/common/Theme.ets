/**
 * Design tokens. Colors follow HarmonyOS semantic system tokens so light/dark
 * mode and the user's accent color are handled by the platform; the brand
 * purple is the one deliberate exception (it identifies Veyora).
 */
export const ACCENT: string = '#6F5AE7';
export const ACCENT_SOFT: string = '#EFEBFF';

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

export function statusColor(status: string): string {
  switch (status) {
    case 'playing': return '#5B45D6';
    case 'completed': return '#1F7A4D';
    case 'paused': return '#8A6400';
    case 'dropped': return '#A33B3B';
    default: return '#5F5C6B';
  }
}

export function statusBackground(status: string): string {
  switch (status) {
    case 'playing': return '#EFEBFF';
    case 'completed': return '#E4F5EB';
    case 'paused': return '#FBF1DC';
    case 'dropped': return '#FBE7E7';
    default: return '#EFEDF3';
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
