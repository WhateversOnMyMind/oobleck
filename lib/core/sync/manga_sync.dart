import '../storage/manga_records.dart';

/// A series as the sync server stores it: enough to show it in the library or
/// history on another device, plus its library state.
class SyncManga {
  SyncManga({
    required this.source,
    required this.mangaId,
    required this.title,
    this.cover,
    this.url,
    this.inLibrary = false,
    this.categories = const [],
    this.addedAt = 0,
    this.updatedAt = 0,
  });

  final String source;
  final String mangaId;
  final String title;
  final String? cover;
  final String? url;
  final bool inLibrary;
  final List<String> categories;
  final int addedAt;
  final int updatedAt;

  String get key => mangaKeyOf(source, mangaId);

  factory SyncManga.fromRecord(MangaRecord m) => SyncManga(
        source: m.sourceId,
        mangaId: m.mangaId,
        title: m.title,
        cover: m.cover,
        url: m.url.isEmpty ? null : m.url,
        inLibrary: m.inLibrary,
        categories: m.categories,
        addedAt: m.addedAt,
        updatedAt: m.updatedAt,
      );

  Map<String, dynamic> toJson() => {
        'source': source,
        'mangaId': mangaId,
        'title': title,
        'cover': cover,
        'url': url,
        'inLibrary': inLibrary,
        'categories': categories,
        'addedAt': addedAt,
        'updatedAt': updatedAt,
      };

  factory SyncManga.fromJson(Map<dynamic, dynamic> m) => SyncManga(
        source: m['source'] as String,
        mangaId: m['mangaId'] as String,
        title: m['title'] as String,
        cover: m['cover'] as String?,
        url: m['url'] as String?,
        inLibrary: m['inLibrary'] as bool? ?? false,
        categories: (m['categories'] as List?)?.cast<String>() ?? const [],
        addedAt: (m['addedAt'] as num?)?.toInt() ?? 0,
        updatedAt: (m['updatedAt'] as num?)?.toInt() ?? 0,
      );
}

/// [ChapterState] on the wire: the series key is split into source and id.
Map<String, dynamic> chapterStateToJson(ChapterState s) {
  final i = s.mangaKey.indexOf(':');
  return {
    'source': s.mangaKey.substring(0, i),
    'mangaId': s.mangaKey.substring(i + 1),
    'chapter': s.chapterId,
    'read': s.read,
    'bookmarked': s.bookmarked,
    'page': s.page,
    'pageCount': s.pageCount,
    'offset': s.offset,
    'readAt': s.readAt,
    'updatedAt': s.updatedAt,
  };
}

ChapterState chapterStateFromJson(Map<dynamic, dynamic> m) => ChapterState(
      mangaKey: mangaKeyOf(m['source'] as String, m['mangaId'] as String),
      chapterId: m['chapter'] as String,
      read: m['read'] as bool? ?? false,
      bookmarked: m['bookmarked'] as bool? ?? false,
      page: (m['page'] as num?)?.toInt() ?? 0,
      pageCount: (m['pageCount'] as num?)?.toInt() ?? 0,
      offset: (m['offset'] as num?)?.toDouble() ?? 0,
      readAt: (m['readAt'] as num?)?.toInt(),
      updatedAt: (m['updatedAt'] as num?)?.toInt() ?? 0,
    );

/// The local record after applying [remote], or null when nothing changes.
/// An unknown series is created; a known one takes the library state only
/// when the remote change is newer.
MangaRecord? mergeManga(MangaRecord? local, SyncManga remote) {
  if (local == null) {
    return MangaRecord(
      sourceId: remote.source,
      mangaId: remote.mangaId,
      title: remote.title,
      cover: remote.cover,
      url: remote.url ?? '',
      inLibrary: remote.inLibrary,
      categories: remote.categories,
      addedAt: remote.addedAt,
      updatedAt: remote.updatedAt,
    );
  }
  if (remote.updatedAt <= local.updatedAt) return null;
  return local.copyWith(
    inLibrary: remote.inLibrary,
    categories: remote.categories,
    addedAt: remote.addedAt,
    updatedAt: remote.updatedAt,
  );
}

/// Remote chapter states that are newer than the local copies.
List<ChapterState> newerChapterStates(Map<String, ChapterState> local, Iterable<ChapterState> remote) => [
      for (final r in remote)
        if (r.updatedAt > (local[r.key]?.updatedAt ?? -1)) r,
    ];
