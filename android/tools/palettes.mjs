// Material color schemes for the tints of the list themes. The result is app/src/main/kotlin/…/ui/Palettes.kt.
//   npm install @material/material-color-utilities esbuild && npx esbuild palettes.mjs --bundle --platform=node | node
import { Hct, SchemeTonalSpot, argbFromHex, hexFromArgb } from '@material/material-color-utilities';

// Themes in ios/Shared/Themes.swift, and the color of My Day without a theme.
const tints = {
  philippines: 'B4452F', uzbekistan: '0F7280', russia: '335F99', mountains: '2A6A8C', forest: '26694F', autumn: 'A9501C',
  ocean: '0D658F', space: '6A3FA3', desert: 'B03A48', city: '434C9C',
  teal: '0F766E', blue: '4A6FB5', purple: '7A5DA8', pink: 'B34D78', red: 'B4483C', orange: 'AF5F21', green: '3F7D46', grey: '5B6673',
  light_teal: '0B5F58', light_blue: '35568F', light_purple: '61458D', light_pink: '93355E', light_red: '96352A', light_orange: '874512',
  light_green: '2D6334', light_grey: '46505B', myday: '3E6A8A',
};
// The order is the same as in schemeOf() in Theme.kt.
const roles = ['primary', 'onPrimary', 'primaryContainer', 'onPrimaryContainer', 'inversePrimary', 'secondary', 'onSecondary',
  'secondaryContainer', 'onSecondaryContainer', 'tertiary', 'onTertiary', 'tertiaryContainer', 'onTertiaryContainer', 'surface',
  'onSurface', 'surfaceVariant', 'onSurfaceVariant', 'inverseSurface', 'inverseOnSurface', 'error', 'onError', 'errorContainer',
  'onErrorContainer', 'outline', 'outlineVariant', 'surfaceBright', 'surfaceDim', 'surfaceContainer', 'surfaceContainerHigh',
  'surfaceContainerHighest', 'surfaceContainerLow', 'surfaceContainerLowest'];

const lines = [];
for (const [name, tint] of Object.entries(tints)) for (const dark of [false, true]) {
  const scheme = new SchemeTonalSpot(Hct.fromInt(argbFromHex('#' + tint)), dark, 0);
  const text = roles.map((r) => { if (scheme[r] === undefined) throw r; return hexFromArgb(scheme[r]).slice(1); }).join('');
  const half = text.length / 2;
  lines.push(`    "${name}${dark ? '-dark' : ''}" to "${text.slice(0, half)}" +\n        "${text.slice(half)}",`);
}
console.log(`package io.github.lnikitin.asterleo.ui

/** Made by android/tools/palettes.mjs: ${roles.length} colors in a row for every theme, light and dark. */
internal val palettes = mapOf(
${lines.join('\n')}
)`);
