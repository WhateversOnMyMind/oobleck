import '../storage/app_db.dart';
import '../storage/records.dart';
import 'manga_sync.dart';
import 'sync_api.dart';
import 'sync_merge.dart';

/// One sync round: push what changed here, pull what changed elsewhere.
///
/// Bookkeeping lives in the misc box: `sync:since` (server clock of the last
/// pull), `sync:pushedAt` (local clock of the last push) and the queue of
/// "clear history" actions written by [AppDb.clearHistory]. Manga keeps its
/// own `sync:mangaSince` / `sync:mangaPushedAt`, so a device that synced
/// before manga sync existed still pushes and pulls the whole manga state once.
class SyncEngine {
  SyncEngine(this.db, this.api, {int Function()? clock}) : _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);
  final AppDb db;
  final SyncApi api;
  final int Function() _clock;

  static const sinceKey = 'sync:since';
  static const pushedAtKey = 'sync:pushedAt';
  static const lastSyncKey = 'sync:lastSync';
  static const mangaSinceKey = 'sync:mangaSince';
  static const mangaPushedAtKey = 'sync:mangaPushedAt';

  /// The server accepts up to 5000 items per list per request.
  static const chunk = 4000;

  /// The next pull starts this far before the last one. Another device's
  /// rows carry the server time its request started, which can be earlier
  /// than our pull when its writes take a while; re-applying rows is harmless.
  static const overlapMs = 120000;

  Future<void> run(String token) async {
    final since = db.misc<int>(sinceKey) ?? 0;
    final pushedAt = db.misc<int>(pushedAtKey) ?? 0;
    final start = _clock();
    final pending = [
      for (final d in (db.misc<List>(AppDb.syncPendingDeletionsKey) ?? const [])) SyncDeletion.fromJson(d as Map),
    ];
    final changed = db.allHistory().where((h) => h.updatedAt >= pushedAt).toList();
    final shows = <SyncShow>[
      for (final slug in changed.map((h) => h.slug).toSet())
        if (db.show(slug) case final s? when s.title.isNotEmpty) SyncShow.fromRecord(s),
    ];
    final mangaSince = db.misc<int>(mangaSinceKey) ?? 0;
    final mangaPushedAt = db.misc<int>(mangaPushedAtKey) ?? 0;
    final chapters = db.allChapterStates().where((s) => s.updatedAt >= mangaPushedAt).toList();
    // Series whose library state changed, and every series with changed
    // chapters (another device needs its title and cover to show them).
    final withChapters = chapters.map((s) => s.mangaKey).toSet();
    final manga = <SyncManga>[
      for (final m in db.allManga())
        if (m.title.isNotEmpty && ((m.updatedAt > 0 && m.updatedAt >= mangaPushedAt) || withChapters.contains(m.key)))
          SyncManga.fromRecord(m),
    ];

    SyncPull? pull;
    var i = 0;
    do {
      pull = await api.sync(
        token,
        since: since,
        history: changed.skip(i).take(chunk).toList(),
        shows: shows.skip(i).take(chunk).toList(),
        deletions: i == 0 ? pending : const [],
        mangaSince: mangaSince,
        manga: manga.skip(i).take(chunk).toList(),
        chapters: chapters.skip(i).take(chunk).toList(),
      );
      i += chunk;
    } while (i < changed.length || i < shows.length || i < manga.length || i < chapters.length);

    // Shows first: Continue watching redraws on the history write and needs them.
    for (final s in pull.shows) {
      if (db.show(s.slug) == null) {
        await db.putShow(ShowRecord(
          slug: s.slug,
          title: s.title,
          poster: s.poster,
          url: s.url ?? '',
          siteId: s.siteId ?? '',
          malId: s.malId,
        ));
      }
    }
    // Signed out or into another account meanwhile: drop this round.
    if (db.misc<String>(AppDb.syncTokenKey) != token) return;
    final local = {for (final e in db.allHistory()) e.key: e};
    // Clears made here while the request was in flight count too, so the
    // server's copy of what we pushed does not bring cleared entries back.
    final queued = [
      for (final d in (db.misc<List>(AppDb.syncPendingDeletionsKey) ?? const [])) SyncDeletion.fromJson(d as Map),
    ];
    final merged = mergeRemote(local: local, remote: pull.history, deletions: [...pull.deletions, ...queued]);
    if (merged.remove.isNotEmpty) await db.deleteHistory(merged.remove);
    if (merged.put.isNotEmpty) await db.putHistory(merged.put);
    if (pull.manga != null) await _applyManga(pull);

    // Clears queued while this round was in flight stay queued.
    final now = db.misc<List>(AppDb.syncPendingDeletionsKey) ?? const [];
    await db.setMisc(AppDb.syncPendingDeletionsKey, now.length > pending.length ? now.sublist(pending.length) : null);
    await db.setMisc(sinceKey, pull.now > overlapMs ? pull.now - overlapMs : 0);
    await db.setMisc(pushedAtKey, start);
    if (pull.manga != null) await db.setMisc(mangaPushedAtKey, start);
    await db.setMisc(lastSyncKey, _clock());
  }

  /// Series first: the history list only shows chapters of known series.
  Future<void> _applyManga(SyncPull pull) async {
    final names = db.mangaCategories();
    final newNames = <String>{};
    for (final r in pull.manga!) {
      final m = mergeManga(db.manga(r.key), r);
      if (m == null) continue;
      await db.putManga(m);
      newNames.addAll(m.categories.where((c) => !names.contains(c)));
    }
    if (newNames.isNotEmpty) await db.setMangaCategories([...names, ...newNames]);
    final local = {for (final s in db.allChapterStates()) s.key: s};
    final newer = newerChapterStates(local, pull.chapters);
    if (newer.isNotEmpty) await db.putChapterStates(newer);
    await db.setMisc(mangaSinceKey, pull.now > overlapMs ? pull.now - overlapMs : 0);
  }

  /// Forget sync bookkeeping (on sign in / sign out) so the next round pushes
  /// everything and pulls everything.
  Future<void> reset() async {
    for (final k in [sinceKey, pushedAtKey, lastSyncKey, mangaSinceKey, mangaPushedAtKey, AppDb.syncPendingDeletionsKey]) {
      await db.setMisc(k, null);
    }
  }
}
