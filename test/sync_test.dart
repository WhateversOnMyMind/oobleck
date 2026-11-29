import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:oobleck/core/storage/app_db.dart';
import 'package:oobleck/core/storage/manga_records.dart';
import 'package:oobleck/core/storage/records.dart';
import 'package:oobleck/core/sync/manga_sync.dart';
import 'package:oobleck/core/sync/sync_api.dart';
import 'package:oobleck/core/sync/sync_crypto.dart';
import 'package:oobleck/core/sync/sync_engine.dart';
import 'package:oobleck/core/sync/sync_merge.dart';
import 'package:oobleck/features/sync/sync_section.dart';

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

HistoryEntry h(String slug, String ep, int pos, int at, {int dur = 1440000}) =>
    HistoryEntry(slug: slug, episode: ep, positionMs: pos, durationMs: dur, updatedAt: at);

/// Answers every round with [reply]; [during] runs while the request is "in flight".
class _FakeApi extends SyncApi {
  _FakeApi(this.reply) : super(Dio(), 'https://sync.test');
  SyncPull Function() reply;
  Future<void> Function()? during;
  final sinces = <int>[];
  final mangaSinces = <int>[];
  final pushedManga = <SyncManga>[];
  final pushedChapters = <ChapterState>[];

  @override
  Future<SyncPull> sync(
    String token, {
    required int since,
    required List<HistoryEntry> history,
    required List<SyncShow> shows,
    required List<SyncDeletion> deletions,
    int mangaSince = 0,
    List<SyncManga> manga = const [],
    List<ChapterState> chapters = const [],
  }) async {
    sinces.add(since);
    mangaSinces.add(mangaSince);
    pushedManga.addAll(manga);
    pushedChapters.addAll(chapters);
    await during?.call();
    return reply();
  }
}

void main() {
  group('PBKDF2', () {
    test('RFC 7914 / RFC 6070-style SHA-256 vectors', () {
      final p = utf8.encode('password');
      final s = utf8.encode('salt');
      expect(hex(pbkdf2Sha256(p, s, 1)), '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b');
      expect(hex(pbkdf2Sha256(p, s, 2)), 'ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43');
      expect(hex(pbkdf2Sha256(p, s, 4096)), 'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a');
    });

    test('login key matches Node crypto.pbkdf2Sync and ignores user ID case', () async {
      // node -e "crypto.pbkdf2Sync('hunter2-evangelion','oobleck-sync:asuka',100000,32,'sha256')"
      const expected = '264eef3cd1646a3834b6ea41df2985f8d8f9d8cceb600f412effb6dcde0ed63d';
      expect(await deriveLoginKey(' Asuka ', 'hunter2-evangelion'), expected);
    });
  });

  group('mergeRemote', () {
    test('newer remote wins, older is ignored', () {
      final local = {for (final e in [h('eva', '1', 100, 10), h('eva', '2', 100, 50)]) e.key: e};
      final r = mergeRemote(local: local, remote: [h('eva', '1', 900, 20), h('eva', '2', 1, 40), h('eva', '3', 5, 60)], deletions: const []);
      expect(r.put.map((e) => '${e.episode}:${e.positionMs}'), ['1:900', '3:5']);
      expect(r.remove, isEmpty);
    });

    test('a clear removes what was watched before it, keeps what came after', () {
      final local = {for (final e in [h('eva', '1', 1, 10), h('eva', '2', 1, 300), h('frieren', '1', 1, 10)]) e.key: e};
      final r = mergeRemote(local: local, remote: [h('eva', '5', 1, 100)], deletions: [SyncDeletion('eva', 200)]);
      expect(r.remove, ['eva|1']);
      expect(r.put, isEmpty); // eva 5 was cleared too
      final all = mergeRemote(local: local, remote: const [], deletions: [SyncDeletion('*', 400)]);
      expect(all.remove.toSet(), {'eva|1', 'eva|2', 'frieren|1'});
    });
  });

  group('SyncEngine bookkeeping', () {
    late Directory dir;
    late AppDb db;
    setUp(() async {
      dir = Directory.systemTemp.createTempSync('sync_engine');
      db = await AppDb.open(dir.path);
      await db.setMisc(AppDb.syncTokenKey, 't1');
    });
    tearDown(() async {
      await db.close();
      dir.deleteSync(recursive: true);
    });

    test('the next pull overlaps the last one so slow writes elsewhere are not skipped', () async {
      final api = _FakeApi(() => SyncPull(now: 1000000, history: const [], shows: const [], deletions: const []));
      await SyncEngine(db, api).run('t1');
      await SyncEngine(db, api).run('t1');
      expect(api.sinces, [0, 1000000 - SyncEngine.overlapMs]);
    });

    test('a clear made while the request is in flight is not undone by the reply', () async {
      await db.saveProgress('eva', '1', 500, 1000, now: 10);
      final api = _FakeApi(() => SyncPull(now: 50, history: [h('eva', '1', 500, 10, dur: 1000)], shows: const [], deletions: const []));
      api.during = () => db.clearShowHistory('eva', now: 20);
      await SyncEngine(db, api).run('t1');
      expect(db.historyFor('eva', '1'), isNull);
      expect(db.misc<List>(AppDb.syncPendingDeletionsKey), hasLength(1), reason: 'still sent next round');
    });

    test('signing into another account mid-round drops that round', () async {
      await db.saveProgress('eva', '1', 500, 1000, now: 10);
      final api = _FakeApi(() => SyncPull(now: 5000000, history: [h('other', '1', 1, 1)], shows: const [], deletions: const []));
      api.during = () => db.setMisc(AppDb.syncTokenKey, 't2');
      await SyncEngine(db, api).run('t1');
      expect(db.misc<int>(SyncEngine.sinceKey), isNull);
      expect(db.misc<int>(SyncEngine.pushedAtKey), isNull);
      expect(db.historyFor('other', '1'), isNull);
    });

    MangaRecord series(String id, String title) => MangaRecord(sourceId: 'toon11', mangaId: id, title: title);

    test('manga: library and reading place go up; newer remote state comes down', () async {
      await db.putManga(series('2', 'Solo Leveling'));
      await db.setInLibrary('toon11:2', true, now: 100);
      await db.putManga(series('9', 'Only opened'));
      await db.saveReading('toon11:2', '101', page: 30, pageCount: 31, finished: true, now: 200);
      await db.saveReading('toon11:2', '102', page: 3, pageCount: 28, now: 300);

      final api = _FakeApi(() => SyncPull(
            now: 900000,
            history: const [],
            shows: const [],
            deletions: const [],
            manga: [
              SyncManga(source: 'toon11', mangaId: '5', title: 'Tower', cover: 'https://c/5.jpg', inLibrary: true, categories: ['Fantasy'], addedAt: 50, updatedAt: 60),
              // Older than the local library change: ignored.
              SyncManga(source: 'toon11', mangaId: '2', title: 'Solo Leveling', inLibrary: false, updatedAt: 90),
            ],
            chapters: [
              ChapterState(mangaKey: 'toon11:2', chapterId: '102', page: 20, pageCount: 28, readAt: 400, updatedAt: 400),
              ChapterState(mangaKey: 'toon11:2', chapterId: '101', page: 1, pageCount: 31, readAt: 150, updatedAt: 150),
              ChapterState(mangaKey: 'toon11:5', chapterId: '7', read: true, readAt: 500, updatedAt: 500),
            ],
          ));
      await SyncEngine(db, api, clock: () => 1000).run('t1');

      expect(api.mangaSinces, [0]);
      expect(api.pushedManga.map((m) => m.mangaId), ['2'], reason: 'unchanged series without reading state stay local');
      expect(api.pushedChapters.map((s) => s.chapterId).toSet(), {'101', '102'});

      expect(db.manga('toon11:2')!.inLibrary, isTrue);
      final tower = db.manga('toon11:5')!;
      expect([tower.title, tower.inLibrary, tower.categories], ['Tower', true, ['Fantasy']]);
      expect(db.mangaCategories(), ['Fantasy']);
      expect(db.chapterState('toon11:2', '102')!.page, 20);
      expect(db.chapterState('toon11:2', '101')!.read, isTrue, reason: 'the local copy is newer');
      expect(db.mangaHistory().map((e) => e.$1.mangaId), ['5', '2']);
      expect(db.misc<int>(SyncEngine.mangaSinceKey), 900000 - SyncEngine.overlapMs);

      // The next round only sends what changed since.
      api.pushedManga.clear();
      api.pushedChapters.clear();
      await db.removeMangaHistory('toon11:2', now: 2000);
      await SyncEngine(db, api, clock: () => 3000).run('t1');
      expect(api.pushedChapters.map((s) => (s.chapterId, s.readAt)).toSet(), {('101', null), ('102', null)});
      expect(api.pushedManga.map((m) => m.mangaId), ['2']);
    });

    test('manga: a server without manga sync leaves the manga bookkeeping alone', () async {
      await db.putManga(series('2', 'Solo Leveling'));
      await db.setInLibrary('toon11:2', true, now: 100);
      final api = _FakeApi(() => SyncPull(now: 900000, history: const [], shows: const [], deletions: const []));
      await SyncEngine(db, api, clock: () => 1000).run('t1');
      await SyncEngine(db, api, clock: () => 2000).run('t1');
      expect(db.misc<int>(SyncEngine.mangaPushedAtKey), isNull);
      expect(api.mangaSinces, [0, 0]);
      expect(api.pushedManga, hasLength(2), reason: 'sent again until a server keeps it');
    });
  });

  test('sign-in form checks', () {
    String? v({String user = 'asuka', String pw = 'longenough', String? confirm, bool create = false, String server = 'https://x.workers.dev'}) =>
        validateSyncForm(user: user, password: pw, confirm: confirm, create: create, server: server);
    expect(v(), isNull);
    expect(v(user: 'Asuka_02'), isNull);
    expect(v(user: 'as'), isNotNull);
    expect(v(user: 'has space'), isNotNull);
    expect(v(pw: 'short'), isNotNull);
    expect(v(create: true, confirm: 'other-one'), "Passwords don't match.");
    expect(v(create: true, confirm: 'longenough'), isNull);
    expect(v(server: ''), isNotNull);
    expect(v(server: 'oobleck.workers.dev'), isNotNull);
    expect(v(server: 'http://sync.example.com'), isNotNull, reason: 'the login key would travel in clear text');
    expect(v(server: 'http://127.0.0.1:8787'), isNull);
    expect(syncedAgo(null, DateTime(2026)), 'Not synced yet');
    expect(syncedAgo(DateTime(2026, 1, 1, 10), DateTime(2026, 1, 1, 10, 5)), 'Synced 5 min ago');
  });

  group('end to end against the Worker (node server/test/dev_server.js)', () {
    Process? server;
    late String url;
    final dirs = <Directory>[];

    setUpAll(() async {
      try {
        server = await Process.start('node', ['--no-warnings', 'server/test/dev_server.js', '0']);
      } on ProcessException {
        return; // no Node: skipped below
      }
      final ready = Completer<String>();
      server!.stdout.transform(utf8.decoder).listen((l) {
        final m = RegExp(r'listening (\d+)').firstMatch(l);
        if (m != null && !ready.isCompleted) ready.complete(m.group(1));
      });
      final err = StringBuffer();
      server!.stderr.transform(utf8.decoder).listen(err.write);
      unawaited(server!.exitCode.then((_) {
        if (!ready.isCompleted) ready.completeError(err.toString());
      }));
      try {
        url = 'http://127.0.0.1:${await ready.future.timeout(const Duration(seconds: 20))}';
      } catch (_) {
        server!.kill();
        server = null; // Node without node:sqlite (< 22.5)
      }
    });

    tearDownAll(() async {
      server?.kill();
      await Hive.close();
      for (final d in dirs) {
        try {
          d.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    Future<AppDb> device(String name) async {
      final d = Directory.systemTemp.createTempSync('sync_$name');
      dirs.add(d);
      // One device at a time: Hive is process-wide, so each step closes it.
      return AppDb.open('${d.path}/db');
    }

    test('two devices share progress, shows and clears', () async {
      if (server == null) return markTestSkipped('needs Node 22.5+ on PATH');
      final api = SyncApi(Dio(), url);
      final key = await deriveLoginKey('shinji', 'get-in-the-robot');
      final acc = await api.register('Shinji', key);
      expect(acc.username, 'shinji');
      await expectLater(api.register('shinji', key), throwsA(isA<SyncException>().having((e) => e.message, 'msg', 'That user ID is taken')));
      await expectLater(api.login('shinji', await deriveLoginKey('shinji', 'wrong-password')), throwsA(isA<SyncException>()));
      final acc2 = await api.login('SHINJI', key);

      // Device A (one Hive at a time: sync, close, then device B).
      var db = await device('a');
      await db.putShow(ShowRecord(slug: 'eva', title: 'Neon Genesis Evangelion', poster: 'https://p/eva.jpg', malId: '30'));
      await db.saveProgress('eva', '1', 1440000, 1440000, now: 1000);
      await db.saveProgress('eva', '2', 600000, 1440000, now: 2000);
      await db.setMisc(AppDb.syncTokenKey, acc.token);
      var t = 0; // same clock as the saveProgress times below
      await SyncEngine(db, api, clock: () => t++).run(acc.token);
      await Hive.close();

      // Device B gets them, keeps watching episode 2.
      db = await device('b');
      await db.setMisc(AppDb.syncTokenKey, acc2.token);
      await SyncEngine(db, api, clock: () => t++).run(acc2.token);
      expect(db.show('eva')?.title, 'Neon Genesis Evangelion');
      expect(db.historyFor('eva', '2')?.positionMs, 600000);
      await db.saveProgress('eva', '2', 900000, 1440000, now: 3000);
      await db.saveProgress('frieren', '1', 60000, 1440000, now: 3100);
      await SyncEngine(db, api, clock: () => t++).run(acc2.token);
      // Then clears Evangelion.
      await db.clearShowHistory('eva', now: 4000);
      await SyncEngine(db, api, clock: () => t++).run(acc2.token);
      expect(db.misc<List>(AppDb.syncPendingDeletionsKey), isNull);
      await Hive.close();

      // Back on A: Evangelion is gone (both episodes), Frieren arrived.
      db = await AppDb.open('${dirs.first.path}/db');
      await SyncEngine(db, api, clock: () => t++).run(acc.token);
      expect(db.historyFor('eva', '1'), isNull);
      expect(db.historyFor('eva', '2'), isNull);
      expect(db.historyFor('frieren', '1')?.positionMs, 60000);

      // Signed out elsewhere: the engine reports it.
      await api.logout(acc.token);
      await expectLater(
        SyncEngine(db, api).run(acc.token),
        throwsA(isA<SyncException>().having((e) => e.signedOut, 'signedOut', isTrue)),
      );
      await Hive.close();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('two devices share the manga library, reading place and history removal', () async {
      if (server == null) return markTestSkipped('needs Node 22.5+ on PATH');
      final api = SyncApi(Dio(), url);
      final key = await deriveLoginKey('rei', 'first-children');
      final a = await api.register('rei', key);
      final b = await api.login('rei', key);
      var t = 0;

      var db = await device('manga_a');
      final pcDir = dirs.last;
      await db.putManga(MangaRecord(sourceId: 'toon11', mangaId: '2', title: 'Solo Leveling', cover: 'https://c/2.jpg'));
      await db.setInLibrary('toon11:2', true, now: 1000);
      await db.setMangaCategories(['Action']);
      await db.setCategoriesOf('toon11:2', ['Action'], now: 1100);
      await db.saveReading('toon11:2', '101', page: 30, pageCount: 31, finished: true, now: 1200);
      await db.saveReading('toon11:2', '102', page: 4, pageCount: 28, offset: 0.5, now: 1300);
      await db.setMisc(AppDb.syncTokenKey, a.token);
      await SyncEngine(db, api, clock: () => t++).run(a.token);
      await Hive.close();

      // The phone gets the series in its library and the place in chapter 102.
      db = await device('manga_b');
      await db.setMisc(AppDb.syncTokenKey, b.token);
      await SyncEngine(db, api, clock: () => t++).run(b.token);
      final m = db.manga('toon11:2')!;
      expect([m.title, m.cover, m.inLibrary, m.categories], ['Solo Leveling', 'https://c/2.jpg', true, ['Action']]);
      expect(db.mangaCategories(), ['Action']);
      expect(db.chapterState('toon11:2', '101')!.read, isTrue);
      final place = db.chapterState('toon11:2', '102')!;
      expect([place.page, place.pageCount, place.offset, place.readAt], [4, 28, 0.5, 1300]);
      expect(db.mangaHistory().single.$2.chapterId, '102');

      // It reads on, then takes the series out of the library and history.
      await db.saveReading('toon11:2', '102', page: 27, pageCount: 28, finished: true, now: 2000);
      await db.setInLibrary('toon11:2', false, now: 2100);
      await db.removeMangaHistory('toon11:2', now: 2200);
      await SyncEngine(db, api, clock: () => t++).run(b.token);
      await Hive.close();

      // Back on the PC.
      db = await AppDb.open('${pcDir.path}/db');
      await SyncEngine(db, api, clock: () => t++).run(a.token);
      expect(db.manga('toon11:2')!.inLibrary, isFalse);
      expect(db.chapterState('toon11:2', '102')!.read, isTrue);
      expect(db.mangaHistory(), isEmpty);
      await Hive.close();
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
