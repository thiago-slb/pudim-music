// "Recommended radios" on Home: a tap opens the radio's page (songs + play button) instead of
// starting playback; the page's title is the playback context, so the card shows it as playing.
import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/api/models.dart';
import 'package:pudim_music/audio/player.dart';
import 'package:pudim_music/features/playlist/radio_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_app.dart';

void main() {
  test('radio route keeps the id and encodes the name', () {
    const a = Item(
      id: 'ar 1',
      name: 'Simon & Garfunkel/Live',
      kind: ItemKind.artist,
    );
    final uri = Uri.parse(radioRoute(a));
    expect(uri.pathSegments, ['radio', 'ar 1']);
    expect(uri.queryParameters['name'], 'Simon & Garfunkel/Live');
  });

  testWidgets('tapping a recommended radio opens its page and does not play', (
    tester,
  ) async {
    final router = await pumpFakeApp(tester);
    await openSection(tester, router, '/');
    final card = find.text('RADIO');
    await tester.scrollUntilVisible(
      card.first,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    // Bring it to the middle of the screen, clear of the mini player and the tab bar.
    await Scrollable.ensureVisible(tester.element(card.first), alignment: 0.4);
    await tester.pump();
    await tester.tap(card.first);
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    final page = tester.widget<RadioPage>(find.byType(RadioPage));
    expect(page.artistId, 'ar1');
    expect(page.name, 'Artist Name');
    // The page lists the radio's songs under the context title; nothing started playing.
    expect(find.text('Artist Name Radio'), findsWidgets);
    expect(find.text('Song 0'), findsWidgets);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
    expect(container.read(playerProvider).current, isNull);
    await closeFakeApp(tester);
  });
}
