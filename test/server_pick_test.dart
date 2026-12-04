import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/state/server_pick.dart';

const lan = 'http://lan.test';
const wan = 'https://wan.test';

/// Fake probe: each address answers [ok] after [after] (or throws when [ok] is null).
class FakeProbes {
  FakeProbes(this.plan);
  final Map<String, (Duration after, bool? ok)> plan;
  final calls = <String, Duration>{};

  Future<bool> call(String url, Duration timeout) async {
    calls[url] = timeout;
    final (after, ok) = plan[url]!;
    await Future<void>.delayed(after);
    if (ok == null) throw StateError('probe crashed');
    return ok;
  }
}

Duration ms(int n) => Duration(milliseconds: n);

void main() {
  test('a fast LAN answer does not wait for the slow WAN probe', () async {
    final p = FakeProbes({lan: (ms(10), true), wan: (ms(2000), true)});
    final sw = Stopwatch()..start();
    expect(await raceServers(lan: lan, wan: wan, probe: p.call), lan);
    expect(sw.elapsedMilliseconds, lessThan(500));
  });

  test('a fast WAN answer does not wait for the LAN probe', () async {
    final p = FakeProbes({lan: (ms(2000), false), wan: (ms(10), true)});
    final sw = Stopwatch()..start();
    expect(await raceServers(lan: lan, wan: wan, probe: p.call), wan);
    expect(sw.elapsedMilliseconds, lessThan(500));
  });

  test('the LAN answering after the WAN won is reported as better', () async {
    final p = FakeProbes({lan: (ms(150), true), wan: (ms(10), true)});
    final late = <String>[];
    expect(
      await raceServers(lan: lan, wan: wan, probe: p.call, onLate: late.add),
      wan,
    );
    expect(late, isEmpty);
    await Future<void>.delayed(ms(300));
    expect(late, [lan]);
  });

  test('the WAN answering after the LAN won is not reported', () async {
    final p = FakeProbes({lan: (ms(10), true), wan: (ms(100), true)});
    final late = <String>[];
    expect(
      await raceServers(lan: lan, wan: wan, probe: p.call, onLate: late.add),
      lan,
    );
    await Future<void>.delayed(ms(250));
    expect(late, isEmpty);
  });

  test('falls back to the WAN when the LAN fails', () async {
    final p = FakeProbes({lan: (ms(5), false), wan: (ms(80), true)});
    expect(await raceServers(lan: lan, wan: wan, probe: p.call), wan);
  });

  test('falls back to the LAN when the WAN fails first', () async {
    final p = FakeProbes({lan: (ms(80), true), wan: (ms(5), false)});
    expect(await raceServers(lan: lan, wan: wan, probe: p.call), lan);
  });

  test('null as soon as both fail (no extra wait)', () async {
    final p = FakeProbes({lan: (ms(10), false), wan: (ms(30), false)});
    final sw = Stopwatch()..start();
    expect(await raceServers(lan: lan, wan: wan, probe: p.call), isNull);
    expect(sw.elapsedMilliseconds, lessThan(500));
  });

  test('a probe that throws counts as no answer', () async {
    final p = FakeProbes({lan: (ms(5), null), wan: (ms(30), true)});
    expect(await raceServers(lan: lan, wan: wan, probe: p.call), wan);
    final both = FakeProbes({lan: (ms(5), null), wan: (ms(5), null)});
    expect(await raceServers(lan: lan, wan: wan, probe: both.call), isNull);
  });

  test('empty addresses are not probed', () async {
    final p = FakeProbes({wan: (ms(5), true)});
    expect(await raceServers(lan: '', wan: wan, probe: p.call), wan);
    expect(p.calls.keys, [wan]);

    final none = FakeProbes({});
    expect(await raceServers(lan: '', wan: '', probe: none.call), isNull);
    expect(none.calls, isEmpty);
  });

  test('the same address in both fields is probed once', () async {
    final p = FakeProbes({wan: (ms(5), true)});
    expect(await raceServers(lan: wan, wan: wan, probe: p.call), wan);
    expect(p.calls.length, 1);
  });

  test('each address gets its own timeout', () async {
    final p = FakeProbes({lan: (ms(5), false), wan: (ms(5), false)});
    await raceServers(
      lan: lan,
      wan: wan,
      probe: p.call,
      lanTimeout: const Duration(seconds: 2),
      wanTimeout: const Duration(seconds: 9),
    );
    expect(p.calls[lan], const Duration(seconds: 2));
    expect(p.calls[wan], const Duration(seconds: 9));
  });

  test('with a budget, gives up (offline) and reports late answers', () async {
    final p = FakeProbes({lan: (ms(400), true), wan: (ms(200), true)});
    final late = <String>[];
    final sw = Stopwatch()..start();
    final got = await raceServers(
      lan: lan,
      wan: wan,
      probe: p.call,
      budget: ms(50),
      onLate: late.add,
    );
    expect(got, isNull);
    expect(sw.elapsedMilliseconds, lessThan(190));
    await Future<void>.delayed(ms(300));
    expect(late, [wan]);
    await Future<void>.delayed(ms(250));
    expect(late, [wan, lan]);
  });

  test('a budget does not delay an early answer', () async {
    final p = FakeProbes({lan: (ms(10), true), wan: (ms(1000), true)});
    final sw = Stopwatch()..start();
    expect(
      await raceServers(
        lan: lan,
        wan: wan,
        probe: p.call,
        budget: const Duration(seconds: 4),
      ),
      lan,
    );
    expect(sw.elapsedMilliseconds, lessThan(500));
  });

  test('a budget with everything failing early still returns null', () async {
    final p = FakeProbes({lan: (ms(5), false), wan: (ms(5), false)});
    final late = <String>[];
    expect(
      await raceServers(
        lan: lan,
        wan: wan,
        probe: p.call,
        budget: ms(500),
        onLate: late.add,
      ),
      isNull,
    );
    await Future<void>.delayed(ms(50));
    expect(late, isEmpty);
  });
}
