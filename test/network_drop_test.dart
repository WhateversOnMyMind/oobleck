// The connection drops in the middle of a stream and comes back (Wi-Fi to
// mobile data). Playback has to carry on by itself. Needs libmpv + ffmpeg, so it
// only runs with OOBLECK_PLAYBACK=1.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:oobleck/app/settings.dart';
import 'package:oobleck/core/http.dart';
import 'package:oobleck/core/models.dart';
import 'package:oobleck/core/sources/source.dart';
import 'package:oobleck/core/storage/app_db.dart';
import 'package:oobleck/core/storage/records.dart';
import 'package:oobleck/features/player/play_request.dart';
import 'package:oobleck/features/player/player_session.dart';

class _LocalSource implements Source {
  _LocalSource(this.url);
  final String url;

  @override
  Stream<StreamSource> resolveStreams(EpisodeInfo episode, AudioType type) =>
      Stream.value(StreamSource(url: url, serverName: 'HD-1', type: type, headers: const {}));

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

/// Serves [dir] at roughly playback speed, so the player cannot buffer the
/// whole video before the drop.
Future<HttpServer> _serve(Directory dir, int port) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port, shared: true);
  server.listen((req) async {
    try {
      final file = File('${dir.path}${req.uri.path}');
      if (req.uri.path.endsWith('.ts')) await Future<void>.delayed(const Duration(milliseconds: 1200));
      req.response.add(await file.readAsBytes());
      await req.response.close();
    } catch (_) {
      // The connection was cut on purpose.
    }
  });
  return server;
}

void main() {
  final enabled = Platform.environment['OOBLECK_PLAYBACK'] == '1';

  test('playback recovers after the network is gone for a while', () async {
    MediaKit.ensureInitialized();
    final tmp = Directory.systemTemp.createTempSync('oobleck_drop');
    final gen = Process.runSync('ffmpeg', [
      '-y', '-loglevel', 'error', '-f', 'lavfi', '-i', 'testsrc=duration=90:size=160x90:rate=10',
      '-f', 'lavfi', '-i', 'sine=duration=90', '-c:v', 'mpeg2video', '-g', '20', '-c:a', 'mp2',
      '-f', 'hls', '-hls_time', '2', '-hls_playlist_type', 'vod', '${tmp.path}/index.m3u8',
    ]);
    expect(gen.exitCode, 0, reason: '${gen.stderr}');

    var server = await _serve(tmp, 0);
    final port = server.port;
    final db = await AppDb.open('${tmp.path}/db');
    await db.putShow(ShowRecord(slug: 'demo', title: 'Demo'));
    final session = PlayerSession(
      request: const PlayRequest(slug: 'demo', showTitle: 'Demo', episode: '1'),
      db: db,
      source: _LocalSource('http://127.0.0.1:$port/index.m3u8'),
      dio: buildDio(),
      settings: () => const AppSettings(autoKoreanSubs: false),
      supportDir: tmp.path,
      loadEpisodes: (_) async => [EpisodeRecord(number: '1', serverKey: 'x')],
      headless: true,
    );
    addTearDown(() async {
      session.dispose();
      await server.close(force: true);
      await db.close();
      tmp.deleteSync(recursive: true);
    });

    Future<void> reach(Duration at, Duration within) async {
      final end = DateTime.now().add(within);
      while (session.player.state.position < at) {
        if (DateTime.now().isAfter(end)) {
          fail('stuck at ${session.player.state.position} (${session.phase}), wanted $at');
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }

    await session.start();
    await reach(const Duration(seconds: 5), const Duration(seconds: 30));

    final droppedAt = session.player.state.position;
    await server.close(force: true);
    await Future<void>.delayed(const Duration(seconds: 30));
    server = await _serve(tmp, port);

    await reach(droppedAt + const Duration(seconds: 8), const Duration(seconds: 60));
    expect(session.phase, SessionPhase.ready);
    session.saveProgress();
    expect(db.historyFor('demo', '1')!.positionMs, greaterThan(droppedAt.inMilliseconds));
  }, skip: enabled ? false : 'set OOBLECK_PLAYBACK=1 (needs libmpv + ffmpeg)', timeout: const Timeout(Duration(minutes: 3)));
}
