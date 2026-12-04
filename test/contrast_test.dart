import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pudim_music/ui/theme.dart';

/// WCAG contrast ratio between two opaque colors.
double contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

/// Secondary text (#12): every theme's muted and subdued text reach WCAG AA for small text
/// (4.5:1) on each surface it is drawn on: the page, cards, highlighted rows and menus.
void main() {
  for (final t in appThemes) {
    test('secondary text is readable in ${t.id}', () {
      final menu = buildTheme(t).popupMenuTheme.color!;
      final surfaces = {
        'black': t.black,
        'base': t.base,
        'elevated': t.elevated,
        'highlight': t.highlight,
        'menu': menu,
      };
      for (final (name, color) in [
        ('text', t.text),
        ('subdued', t.subdued),
        ('muted', t.muted),
      ]) {
        for (final s in surfaces.entries) {
          expect(
            contrast(color, s.value),
            greaterThanOrEqualTo(4.5),
            reason: '${t.id} $name on ${s.key}',
          );
        }
      }
      // Still a step below subdued, so the hierarchy stays.
      expect(
        t.muted.computeLuminance(),
        lessThan(t.subdued.computeLuminance()),
      );
    });
  }
}
