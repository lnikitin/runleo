import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../i18n.dart';
import 'common.dart';

enum ThemeKind { color, light, picture }

/// What a list looks like: a solid color, a light shade or a picture.
class ListTheme {
  const ListTheme(this.name, this.accent, {this.light, this.picture});
  final String name; // a key of the translation table

  /// Color of check marks, stars and the icon in the menu. It is readable on white.
  final Color accent;
  final Color? light;

  /// Name of the picture in assets/themes, drawn by design/themes/draw.py.
  final String? picture;

  ThemeKind get kind => picture != null ? ThemeKind.picture : light != null ? ThemeKind.light : ThemeKind.color;

  Color background(Brightness b) => switch (kind) {
        ThemeKind.light => b == Brightness.dark ? const Color(0xFF1B2220) : light!,
        _ => b == Brightness.dark ? Color.lerp(accent, Colors.black, .62)! : accent,
      };

  /// Titles and icons that stand right on the background.
  Color foreground(Brightness b) =>
      kind != ThemeKind.light ? Colors.white : b == Brightness.dark ? Color.lerp(accent, Colors.white, .6)! : accent;

  /// Backing of texts in the middle of the screen, where a picture may be bright.
  Color? plate(Brightness b) => kind == ThemeKind.picture ? Colors.black.withValues(alpha: .5) : null;
}

/// Keys are stored in lists.color and views.color, so they must not change.
const listThemes = <String, ListTheme>{
  'philippines': ListTheme('Philippines', Color(0xFFB4452F), picture: 'philippines'),
  'uzbekistan': ListTheme('Uzbekistan', Color(0xFF0F7280), picture: 'uzbekistan'),
  'russia': ListTheme('Russia', Color(0xFF335F99), picture: 'russia'),
  'mountains': ListTheme('Mountains', Color(0xFF2A6A8C), picture: 'mountains'),
  'forest': ListTheme('Forest', Color(0xFF26694F), picture: 'forest'),
  'autumn': ListTheme('Autumn', Color(0xFFA9501C), picture: 'autumn'),
  'ocean': ListTheme('Ocean', Color(0xFF0D658F), picture: 'ocean'),
  'space': ListTheme('Space', Color(0xFF6A3FA3), picture: 'space'),
  'desert': ListTheme('Desert', Color(0xFFB03A48), picture: 'desert'),
  'city': ListTheme('Night city', Color(0xFF434C9C), picture: 'city'),
  'teal': ListTheme('Teal', Color(0xFF0F766E)),
  'blue': ListTheme('Blue', Color(0xFF4A6FB5)),
  'purple': ListTheme('Purple', Color(0xFF7A5DA8)),
  'pink': ListTheme('Pink', Color(0xFFB34D78)),
  'red': ListTheme('Red', Color(0xFFB4483C)),
  'orange': ListTheme('Orange', Color(0xFFAF5F21)),
  'green': ListTheme('Green', Color(0xFF3F7D46)),
  'grey': ListTheme('Grey', Color(0xFF5B6673)),
  'light_teal': ListTheme('Light teal', Color(0xFF0B5F58), light: Color(0xFFD3EDE9)),
  'light_blue': ListTheme('Light blue', Color(0xFF35568F), light: Color(0xFFDCE7F8)),
  'light_purple': ListTheme('Light purple', Color(0xFF61458D), light: Color(0xFFE9E0F6)),
  'light_pink': ListTheme('Light pink', Color(0xFF93355E), light: Color(0xFFF9DFE9)),
  'light_red': ListTheme('Light red', Color(0xFF96352A), light: Color(0xFFFADFDA)),
  'light_orange': ListTheme('Light orange', Color(0xFF874512), light: Color(0xFFFBE5D0)),
  'light_green': ListTheme('Light green', Color(0xFF2D6334), light: Color(0xFFDDF0DD)),
  'light_grey': ListTheme('Light grey', Color(0xFF46505B), light: Color(0xFFE4E8EC)),
};

/// Background of the task area. Widgets above it take their colors from here.
class Backdrop extends InheritedWidget {
  Backdrop({super.key, required this.theme, required this.brightness, required Widget child})
      : super(child: _paint(theme, brightness, child));
  final ListTheme theme;
  final Brightness brightness;

  static Backdrop of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<Backdrop>()!;
  Color get foreground => theme.foreground(brightness);
  Color? get plate => theme.plate(brightness);

  static Widget _paint(ListTheme theme, Brightness b, Widget child) => ColoredBox(
        color: theme.background(b),
        child: theme.picture == null
            ? child
            : Stack(fit: StackFit.expand, children: [
                LayoutBuilder(
                  builder: (_, size) => ThemePicture(theme, wide: size.maxWidth > size.maxHeight * .75),
                ),
                // The title stays readable on any crop of the picture; the dark mode dims all of it.
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0, .3],
                      colors: [
                        Colors.black.withValues(alpha: b == Brightness.dark ? .6 : .3),
                        Colors.black.withValues(alpha: b == Brightness.dark ? .45 : 0),
                      ],
                    ),
                  ),
                ),
                child,
              ]),
      );

  @override
  bool updateShouldNotify(Backdrop old) => theme != old.theme || brightness != old.brightness;
}

class ThemePicture extends StatelessWidget {
  const ThemePicture(this.theme, {super.key, this.wide = true, this.cacheHeight});
  final ListTheme theme;
  final bool wide;
  final int? cacheHeight;
  @override
  Widget build(BuildContext context) => Image.asset(
        'assets/themes/${theme.picture}_${wide ? 'wide' : 'tall'}.webp',
        fit: BoxFit.cover,
        alignment: Alignment.bottomCenter,
        excludeFromSemantics: true,
        gaplessPlayback: true,
        cacheHeight: cacheHeight,
      );
}

/// Theme choice at the bottom of the screen. The list above it changes at once.
Future<void> chooseTheme(BuildContext context, ViewRef view) {
  final store = Scope.read(context);
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    barrierColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: _sheetWidth),
    elevation: 12,
    builder: (ctx) => ListenableBuilder(
      listenable: store,
      builder: (ctx, _) {
        final current = view.themeKey(store);
        final selected = listThemes.containsKey(current) ? current : (view.kind == 'list' ? 'teal' : null);
        Widget group(ThemeKind kind, String title) {
          final keys = [
            if (kind == ThemeKind.color && view.kind != 'list') null, // the original color of the view
            for (final e in listThemes.entries)
              if (e.value.kind == kind) e.key,
          ];
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
            _Swatches(selected: keys.indexOf(selected), extent: kind == ThemeKind.picture ? _Swatch.picture.width + 12 : 52, children: [
              for (final k in keys)
                _Swatch(k == null ? view.defaultTheme() : listThemes[k]!,
                    selected: selected == k, onTap: () => view.setTheme(store, k)),
            ]),
            const SizedBox(height: 8),
          ]);
        }

        return SafeArea(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(tr('Theme for “{0}”', [view.title(store)]),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600))),
              group(ThemeKind.picture, tr('Pictures')),
              group(ThemeKind.color, tr('Colors')),
              group(ThemeKind.light, tr('Light shades')),
            ]),
          ),
        );
      },
    ),
  );
}

/// Five pictures in a row on a computer.
const _sheetWidth = 660.0;

/// Samples in one line that is dragged sideways, or in several lines when there is room for them.
class _Swatches extends StatefulWidget {
  const _Swatches({required this.selected, required this.extent, required this.children});
  final int selected;
  final double extent;
  final List<Widget> children;
  @override
  State<_Swatches> createState() => _SwatchesState();
}

class _SwatchesState extends State<_Swatches> {
  // The chosen sample is visible at once, with a part of the previous one.
  late final scroll = ScrollController(initialScrollOffset: widget.selected < 2 ? 0 : (widget.selected - .5) * widget.extent);

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, size) => size.maxWidth >= _sheetWidth
            ? Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14), child: Wrap(children: widget.children))
            : ScrollConfiguration(
                behavior: ScrollConfiguration.of(context).copyWith(dragDevices: PointerDeviceKind.values.toSet(), scrollbars: false),
                child: SingleChildScrollView(
                  controller: scroll,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(children: widget.children),
                ),
              ),
      );
}

class _Swatch extends StatelessWidget {
  const _Swatch(this.theme, {required this.selected, required this.onTap});
  final ListTheme theme;
  final bool selected;
  final VoidCallback onTap;
  static const picture = Size(114, 70);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final picture = theme.picture != null;
    final radius = BorderRadius.circular(picture ? 10 : 24);
    final sample = Container(
      width: picture ? _Swatch.picture.width : 40,
      height: picture ? _Swatch.picture.height : 40,
      foregroundDecoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: selected ? scheme.onSurface : scheme.outlineVariant, width: selected ? 2.5 : 1)),
      decoration: BoxDecoration(color: theme.light ?? theme.accent, borderRadius: radius),
      clipBehavior: Clip.antiAlias,
      child: Stack(fit: StackFit.expand, children: [
        if (picture) ThemePicture(theme, cacheHeight: 250),
        if (selected)
          Center(
              child: picture
                  ? const CircleAvatar(radius: 14, backgroundColor: Colors.black54, child: Icon(Icons.check, size: 18, color: Colors.white))
                  : Icon(Icons.check, size: 20, color: theme.light == null ? Colors.white : theme.accent)),
      ]),
    );
    return Semantics(
      button: true,
      selected: selected,
      child: Tooltip(
        message: tr(theme.name),
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              sample,
              if (picture)
                ExcludeSemantics(
                    child: Padding(padding: const EdgeInsets.only(top: 3), child: Text(tr(theme.name), style: const TextStyle(fontSize: 12)))),
            ]),
          ),
        ),
      ),
    );
  }
}
