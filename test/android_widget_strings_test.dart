import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/l10n/l10n.dart';

/// The home screen widget (#9): its texts come from Android string resources, English by default
/// and translated into every app language, never typed into the layout or the code.
void main() {
  const res = 'android/app/src/main/res';
  Map<String, String> strings(String dir) {
    final xml = File('$res/$dir/strings.xml').readAsStringSync();
    return {
      for (final m in RegExp(
        r'<string name="([^"]+)">([^<]*)</string>',
      ).allMatches(xml))
        m.group(1)!: m.group(2)!,
    };
  }

  test('every app language has every widget string', () {
    final base = strings('values');
    expect(base.keys, containsAll(['widget_description', 'widget_play']));
    expect(base['widget_tap_to_open'], 'Tap to open');
    for (final code in appLanguages) {
      final s = strings('values-$code');
      expect(s.keys.toSet(), base.keys.toSet(), reason: code);
      expect(s.values.every((v) => v.trim().isNotEmpty), isTrue, reason: code);
    }
    expect(strings('values-pt')['widget_tap_to_open'], 'Toque para abrir');
  });

  test('the layout and the code use the resources', () {
    final layout = File('$res/layout/pudim_widget.xml').readAsStringSync();
    for (final m in RegExp(
      r'android:(text|contentDescription)="([^"]*)"',
    ).allMatches(layout)) {
      final v = m.group(2)!;
      // The app name is a proper noun, the same in every language.
      if (v == 'Pudim') continue;
      expect(v, startsWith('@string/'), reason: m.group(0));
    }
    final kt = File(
      'android/app/src/main/kotlin/io/github/thiagoslb/pudim/PudimWidget.kt',
    ).readAsStringSync();
    expect(kt, isNot(contains('Toque para abrir')));
    expect(kt, contains('R.string.widget_pause'));
  });
}
