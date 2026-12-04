import 'dart:async';

/// Checks whether a server address answers within [timeout].
typedef ServerProbe = Future<bool> Function(String url, Duration timeout);

/// Probes the local ([lan]) and outside ([wan]) addresses at the same time and returns the first
/// that answers, without waiting for the other. Null when neither answers (or, with [budget],
/// when neither answered in time).
///
/// The race keeps going after it returns. [onLate] reports a better address found afterwards:
/// - the LAN answered after the WAN had already won (the local network is faster and does not go
///   through the tunnel), or
/// - something answered after the [budget] ran out with no address (the app opened offline).
///
/// Empty addresses are skipped. A probe that throws counts as "no answer".
Future<String?> raceServers({
  required String lan,
  required String wan,
  required ServerProbe probe,
  Duration lanTimeout = const Duration(seconds: 3),
  Duration wanTimeout = const Duration(seconds: 10),
  Duration? budget,
  void Function(String url)? onLate,
}) {
  final result = Completer<String?>();
  String? current;
  var pending = 0;
  Timer? giveUp;

  void finish(String? url) {
    if (result.isCompleted) return;
    giveUp?.cancel();
    current = url;
    result.complete(url);
  }

  void answered(String url) {
    if (!result.isCompleted) return finish(url);
    // Already returned: only report an improvement.
    final better = url == lan ? current != lan : current == null;
    if (!better) return;
    current = url;
    onLate?.call(url);
  }

  void start(String url, Duration timeout) {
    pending++;
    Future<bool>.sync(() => probe(url, timeout))
        .catchError((Object _) => false)
        .then((ok) {
          pending--;
          if (ok) {
            answered(url);
          } else if (pending == 0) {
            finish(null);
          }
        });
  }

  if (lan.isNotEmpty) start(lan, lanTimeout);
  if (wan.isNotEmpty && wan != lan) start(wan, wanTimeout);
  if (pending == 0) return Future.value(null);
  if (budget != null) giveUp = Timer(budget, () => finish(null));
  return result.future;
}
