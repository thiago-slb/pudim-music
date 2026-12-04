// What a screen reader (TalkBack, VoiceOver) gets from the main controls: names, on/off and
// selected states, the seek bar's value and the actions that stand in for swipes and menus.
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pudim_music/ui/mobile/mobile_shell.dart';
import 'package:pudim_music/ui/mobile/now_playing_page.dart';
import 'package:pudim_music/ui/widgets/common.dart';

import 'support/stub_player.dart';

SemanticsNode _node(String label) =>
    find.semantics.byLabel(label).evaluate().single;

void main() {
  testWidgets('the tabs say which one is selected and where they are', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var tapped = -1;
    await pumpWithPlayer(
      tester,
      Scaffold(
        bottomNavigationBar: MobileNavBar(
          index: 1,
          tabs: const ['/', '/search', '/library'],
          onTap: (i) => tapped = i,
        ),
      ),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Search')),
      isSemantics(
        label: 'Search',
        hint: 'Tab 2 of 3',
        isButton: true,
        isSelected: true,
        hasTapAction: true,
      ),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Home')),
      isSemantics(label: 'Home', isButton: true, isSelected: false),
    );
    tester.semantics.tap(find.semantics.byLabel('Your Library'));
    expect(tapped, 2);
    await closePlayerScreen(tester);
    semantics.dispose();
  });

  testWidgets('Now Playing: toggles read their state, the seek bar its time', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final player = await pumpWithPlayer(tester, const NowPlayingPage());

    expect(
      tester.getSemantics(find.bySemanticsLabel('Shuffle')),
      isSemantics(
        isButton: true,
        hasToggledState: true,
        isToggled: false,
        hasTapAction: true,
      ),
    );
    tester.semantics.tap(find.semantics.byLabel('Shuffle'));
    await tester.pump();
    expect(player.calls, contains('toggleShuffle'));
    expect(
      tester.getSemantics(find.bySemanticsLabel('Shuffle')),
      isSemantics(hasToggledState: true, isToggled: true),
    );

    // The repeat mode is in the name, so "one" is heard, not only "on".
    expect(find.bySemanticsLabel('Repeat: off'), findsOneWidget);
    tester.semantics.tap(find.semantics.byLabel('Repeat: off'));
    await tester.pump();
    expect(
      tester.getSemantics(find.bySemanticsLabel('Repeat: all')),
      isSemantics(hasToggledState: true, isToggled: true),
    );

    expect(
      tester.getSemantics(find.bySemanticsLabel('Like')),
      isSemantics(hasToggledState: true, isButton: true),
    );

    final seek = _node('Track position');
    final data = seek.getSemanticsData();
    expect(data.flagsCollection.isSlider, isTrue);
    expect(data.value, '1:23 of 3:45');
    expect(data.increasedValue, '1:33 of 3:45');
    expect(data.decreasedValue, '1:13 of 3:45');
    tester.semantics.increase(find.semantics.byLabel('Track position'));
    tester.semantics.decrease(find.semantics.byLabel('Track position'));
    expect(player.calls, containsAll(['seek 93', 'seek 73']));

    await closePlayerScreen(tester);
    semantics.dispose();
  });

  testWidgets('the mini player is one node with the swipes as actions', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final player = await pumpWithPlayer(
      tester,
      const Scaffold(
        body: Align(alignment: Alignment.bottomCenter, child: MiniPlayer()),
      ),
    );
    final mini = find.semantics.byLabel('Now playing: Song 2, Artist Name');
    final data = mini.evaluate().single.getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    tester.semantics.customAction(mini, CustomSemanticsAction(label: 'Next'));
    tester.semantics.customAction(
      mini,
      CustomSemanticsAction(label: 'Previous'),
    );
    expect(player.calls, containsAll(['next', 'previous']));
    await closePlayerScreen(tester);
    semantics.dispose();
  });

  testWidgets('queue rows: one clean label, play by tap, reorder by actions', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final player = await pumpWithPlayer(tester, const QueuePage());

    expect(
      tester.getSemantics(
        find.bySemanticsLabel('Song 2, Artist Name, 3:45, playing now'),
      ),
      isSemantics(isButton: true, isSelected: true),
    );

    final row = find.semantics.byLabel('Song 4, Artist Name, 3:45');
    final data = row.evaluate().single.getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue);
    final actions = [
      for (final id in data.customSemanticsActionIds ?? const <int>[])
        CustomSemanticsAction.getAction(id)!.label,
    ];
    expect(
      actions,
      containsAll([
        'More options',
        'Move up',
        'Move down',
        'Remove from queue',
      ]),
    );
    tester.semantics.customAction(row, CustomSemanticsAction(label: 'Move up'));
    tester.semantics.customAction(
      row,
      CustomSemanticsAction(label: 'Move down'),
    );
    expect(player.calls, containsAll(['moveTo 4 3', 'moveTo 4 5']));

    tester.semantics.tap(row);
    expect(player.calls, contains('jumpTo 4'));

    await closePlayerScreen(tester);
    semantics.dispose();
  });

  testWidgets('filter pills read as selected buttons', (tester) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    await pumpWithPlayer(
      tester,
      Scaffold(
        body: Row(
          children: [
            Chip2('Rock', selected: true, onTap: () => taps++),
            Chip2('Jazz', selected: false, onTap: () => taps++),
          ],
        ),
      ),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Rock')),
      isSemantics(isButton: true, isSelected: true, hasTapAction: true),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Jazz')),
      isSemantics(isButton: true, isSelected: false),
    );
    tester.semantics.tap(find.semantics.byLabel('Jazz'));
    expect(taps, 1);
    await closePlayerScreen(tester);
    semantics.dispose();
  });
}
