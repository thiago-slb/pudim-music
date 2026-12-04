import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../audio/player.dart';
import 'session.dart';
import '../diag/diag.dart';

/// Keeps the Android home-screen widget in sync with the player (song, artist, playing, cover).
final androidWidgetProvider = Provider<void>((ref) {
  if (!Platform.isAndroid) return;
  const channel = MethodChannel('pudim/widget');
  String? lastKey;
  String? coverFor;
  String? coverPath;
  final dio = Dio(
    BaseOptions(
      responseType: ResponseType.bytes,
      receiveTimeout: const Duration(seconds: 20),
    ),
  );

  Future<String?> cover(String? imageId) async {
    if (imageId == null) return null;
    if (coverFor == imageId) return coverPath;
    final url = ref.read(apiProvider).imageUrl(imageId, size: 300);
    if (url == null) return null;
    try {
      final r = await dio.get<List<int>>(url);
      final dir = await getApplicationSupportDirectory();
      final f = File('${dir.path}/widget_cover.jpg');
      await f.writeAsBytes(r.data!, flush: true);
      coverFor = imageId;
      coverPath = f.path;
      return f.path;
    } catch (e) {
      Diag.changed('widget:cover', DiagLevel.warn, 'widget', 'cover failed', e);
      return null;
    }
  }

  Future<void> push(QueueState q) async {
    final c = q.current;
    final key = '${c?.id}|${q.playing}';
    if (key == lastKey) return;
    lastKey = key;
    try {
      await channel.invokeMethod('update', {
        'title': c?.name ?? '',
        'artist': c?.artistLine ?? '',
        'playing': q.playing,
        'cover': await cover(c?.imageItemId),
      });
    } catch (e) {
      Diag.changed(
        'widget:update',
        DiagLevel.warn,
        'widget',
        'update failed',
        e,
      );
    }
  }

  ref.listen<QueueState>(
    playerProvider,
    (_, q) => unawaited(push(q)),
    fireImmediately: true,
  );
});
