import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

import '../../app/settings.dart';
import '../../app/strings.dart';
import '../../app/strings_ui.dart';
import '../../core/downloads/hls.dart';
import '../../core/log.dart';
import '../../core/models.dart';
import '../../core/player/anime4k.dart';
import '../../core/sources/source.dart';
import '../../core/storage/app_db.dart';
import '../../core/subtitles/auto_sync.dart';
import '../../core/subtitles/korean_lookup.dart';
import '../../core/subtitles/subtitle_import.dart';
import '../../core/subtitles/text_decode.dart';
import '../../core/storage/records.dart';
import '../../ui/layout.dart';
import 'play_request.dart';
import 'resume_seek.dart';
import 'video_fit.dart';

class QualityOption {
  QualityOption(this.label, this.url);
  final String label;
  final String? url; // null = automatic (master playlist)
}

enum SessionPhase { loading, ready, error }

/// All player logic: resolving the stream, resume, progress saving, tracks,
/// quality/server switching, skip ranges and mpv tuning. The widgets only
/// render it ([PlayerScreen], [PlayerControls]).
class PlayerSession extends ChangeNotifier {
  PlayerSession({
    required this.request,
    required this.db,
    required this.source,
    required this.dio,
    required this.settings,
    required this.supportDir,
    required this.loadEpisodes,
    this.headless = false,
  }) {
    player = Player(
      configuration: PlayerConfiguration(
        title: 'Oobleck',
        // Phones draw subtitles in Flutter (system fonts cover CJK).
        libass: !isMobile,
        bufferSize: 64 * 1024 * 1024,
        // Warnings include shader compile errors (Anime4K), which mpv otherwise drops silently.
        logLevel: MPVLogLevel.warn,
      ),
    );
    _subs.add(player.stream.log.listen((l) => Log.d('mpv', '${l.prefix}: ${l.text.trim()}')));
    if (headless) unawaited(_setProp('ao', 'null'));
    _subs.add(player.stream.completed.listen((c) {
      if (c) _onCompleted();
    }));
    _subs.add(player.stream.playing.listen((p) {
      if (!p) saveProgress();
    }));
    _subs.add(player.stream.error.listen(_onPlayerError));
    _subs.add(player.stream.buffering.listen(_onBuffering));
    // A dead connection (Wi-Fi to mobile data) must not hold the player for a
    // minute. ffmpeg's reconnect flags were tried: they also reconnect after a
    // normal end of file, which slows every load.
    unawaited(_setProp('network-timeout', '15'));
    _subs.add(player.stream.position.listen(_onPosition));
    _ticker = Timer.periodic(const Duration(seconds: 5), (_) {
      if (player.state.playing) saveProgress();
    });
    _applySubtitleStyle();
  }

  PlayRequest request;
  final AppDb db;
  final Source source;
  final Dio dio;
  final AppSettings Function() settings;
  final String supportDir;

  /// Episode metadata for the show (cache first, network if needed).
  final Future<List<EpisodeRecord>> Function(String slug) loadEpisodes;

  late final Player player;

  /// Created on first use (the widget tree), so tests can run the session
  /// without a rendering surface.
  late final VideoController controller = VideoController(
    player,
    configuration: VideoControllerConfiguration(
      // Shaders need the GPU video output; on Android decode must copy
      // frames back for them to be applied.
      hwdec: Platform.isAndroid ? 'mediacodec-copy' : null,
    ),
  );

  /// Tests: no audio device, no video output.
  final bool headless;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _ticker;
  Timer? _serverTimer;
  StreamSubscription<StreamSource>? _resolveSub;
  bool _disposed = false;
  int _loadId = 0;

  // ---- observable state ------------------------------------------------------
  SessionPhase phase = SessionPhase.loading;
  String? errorMessage;
  String toast = '';
  String? toastAction;
  VoidCallback? toastCallback;
  int toastSerial = 0;

  bool offline = false;
  List<StreamSource> servers = [];
  StreamSource? current;
  List<QualityOption> qualities = [];
  QualityOption? quality;
  List<SubtitleTrackInfo> subtitleTracks = [];
  SubtitleTrackInfo? subtitle;
  double subtitleOffset = 0;

  /// Fit / zoom / stretch, remembered per show (`fit:<slug>`).
  final ValueNotifier<VideoFit> videoFit = ValueNotifier(VideoFit.fit);
  SkipRange? intro;
  SkipRange? outro;
  String? nextEpisode;
  String anime4kPreset = 'off';
  double speed = 1.0;

  /// All subtitle tracks selectable for the current episode.
  List<SubtitleTrackInfo> get allSubtitleTracks => subtitleTracks;

  /// UI text in the user's language (toasts and error messages).
  Strings get strings => Strings.forCode(settings().language);

  String get title => request.showTitle;
  String get episode => request.episode;
  AudioType get type => request.type;

  // ---- loading -----------------------------------------------------------------
  Future<void> start() => _load(request, resume: true);

  Future<void> _load(PlayRequest req, {required bool resume, StreamSource? forced}) async {
    final id = ++_loadId;
    request = req;
    phase = SessionPhase.loading;
    errorMessage = null;
    _failedResume = null;
    servers = [];
    current = null;
    qualities = [];
    quality = null;
    subtitleTracks = [];
    subtitle = null;
    _userPickedSubtitle = false;
    _synced.clear();
    _syncTried.clear();
    koreanSearching = false;
    intro = null;
    outro = null;
    _serverTimer?.cancel();
    _stallTimer?.cancel();
    _reloadTimer?.cancel();
    _reloads = 0;
    _recoverAt = null;
    unawaited(_resolveSub?.cancel());
    notifyListeners();
    try {
      unawaited(_computeNext());
      subtitleOffset = (db.misc<num>('subOffset:${req.slug}') ?? 0).toDouble();
      videoFit.value = VideoFit.parse(db.misc<String>('fit:${req.slug}'));
      final saved = db.historyFor(req.slug, req.episode);
      final startAt = resume && saved != null && saved.isPartial ? Duration(milliseconds: saved.positionMs) : Duration.zero;

      final local = req.preferOffline ? _localCopy(req) : null;
      if (local != null) {
        offline = true;
        await _playLocal(local, startAt, id);
        return;
      }
      offline = false;
      await _playRemote(req, startAt, id, forced: forced);
    } catch (e, st) {
      if (id != _loadId || _disposed) return;
      Log.d('player', 'load failed: $e\n$st');
      phase = SessionPhase.error;
      errorMessage = e is SourceException ? e.message : strings.errStart;
      notifyListeners();
    }
  }

  DownloadRecord? _localCopy(PlayRequest req) {
    final copies = db
        .allDownloads()
        .where((d) => d.slug == req.slug && d.episode == req.episode && d.isDone && File(d.filePath!).existsSync())
        .toList();
    if (copies.isEmpty) return null;
    copies.sort((a, b) => (a.type == req.type ? 0 : 1).compareTo(b.type == req.type ? 0 : 1));
    return copies.first;
  }

  Future<void> _playLocal(DownloadRecord d, Duration startAt, int id) async {
    // Keep the audio type of the file we actually play.
    request = request.copyWith(type: d.type);
    subtitleTracks = [
      for (final s in d.subs)
        if (File(s.path).existsSync()) SubtitleTrackInfo(url: s.path, label: s.label)
    ];
    subtitleTracks.addAll(_importedTracks());
    await player.open(Media(d.filePath!), play: true);
    if (id != _loadId || _disposed) return;
    phase = SessionPhase.ready;
    _afterOpen(startAt, id);
    unawaited(_loadSkipTimes());
  }

  Future<void> _playRemote(PlayRequest req, Duration startAt, int id, {StreamSource? forced}) async {
    final eps = await loadEpisodes(req.slug);
    final ep = eps.where((e) => e.number == req.episode).firstOrNull;
    if (ep == null) throw SourceException(strings.errEpisodeNotFound);
    final info = ep.toInfo();
    final order = settings().serverOrder.map((e) => e.toLowerCase()).toList();
    int rank(StreamSource s) {
      final i = order.indexOf(s.serverName.toLowerCase());
      return i < 0 ? 999 : i;
    }

    final completer = Completer<void>();
    var started = false;
    Future<void> startWith(StreamSource s) async {
      if (started || id != _loadId) return;
      started = true;
      try {
        await _open(s, startAt, id);
        if (!completer.isCompleted) completer.complete();
      } catch (e) {
        if (!completer.isCompleted) completer.completeError(e);
      }
    }

    if (forced != null) {
      servers = [forced];
      await startWith(forced);
      return completer.future;
    }

    final arrived = <StreamSource>[];
    _resolveSub = source.resolveStreams(info, req.type).listen((s) {
      if (id != _loadId) return;
      arrived.add(s);
      servers = [...arrived]..sort((a, b) => rank(a).compareTo(rank(b)));
      if (started) {
        notifyListeners();
        return;
      }
      if (rank(s) == 0) {
        unawaited(startWith(s));
      } else {
        _serverTimer ??= Timer(const Duration(milliseconds: 900), () {
          final best = [...arrived]..sort((a, b) => rank(a).compareTo(rank(b)));
          unawaited(startWith(best.first));
        });
      }
    }, onError: (Object e) {
      if (!started && !completer.isCompleted) completer.completeError(e);
    }, onDone: () {
      if (!started) {
        if (arrived.isEmpty) {
          if (!completer.isCompleted) completer.completeError(SourceException(strings.errNoServer));
        } else {
          final best = [...arrived]..sort((a, b) => rank(a).compareTo(rank(b)));
          unawaited(startWith(best.first));
        }
      }
    });
    return completer.future;
  }

  Future<void> _open(StreamSource s, Duration startAt, int id, {String? urlOverride, bool announce = true}) async {
    current = s;
    subtitleTracks = [...s.subtitles, ..._importedTracks()];
    intro = s.intro;
    outro = s.outro;
    final url = urlOverride ?? s.signed(s.url);
    await player.open(Media(url, httpHeaders: s.headers), play: true);
    if (id != _loadId || _disposed) return;
    phase = SessionPhase.ready;
    _afterOpen(startAt, id, announce: announce);
    unawaited(_loadQualities(s));
    unawaited(_loadSkipTimes());
  }

  /// Position playback should reach once the stream is ready (a resume, or a
  /// reload after an error). Kept until the seek is confirmed, so a reload
  /// during start-up does not fall back to 0:00.
  Duration? _pendingSeek;

  /// A resume that did not land. Until playback is past [_keepSavedFor], the
  /// saved position is left alone so it is not replaced with ~0:00.
  Duration? _failedResume;
  static const _keepSavedFor = Duration(seconds: 60);

  int _resumeRun = 0;

  /// Seeks to [at] once mpv can seek, and confirms it (see [seekWhenReady]).
  Future<void> _resumeAt(Duration at, int id, {bool announce = false}) async {
    _pendingSeek = at;
    final run = ++_resumeRun;
    final ok = await seekWhenReady(
      target: at,
      duration: () => player.state.duration,
      durationChanges: player.stream.duration,
      position: () => player.state.position,
      seek: player.seek,
      cancelled: () => id != _loadId || _disposed || run != _resumeRun,
    );
    // A later reload took over: its own seek decides how this ends.
    if (run != _resumeRun) return;
    _pendingSeek = null;
    if (id != _loadId || _disposed) return;
    if (!ok) {
      Log.d('player', 'resume: seek to $at did not stick (now at ${player.state.position})');
      _failedResume = at;
      return;
    }
    _failedResume = null;
    _recoverAt = null;
    if (announce) {
      showToast(strings.resumedAt(_fmt(at)), action: strings.startOver, onAction: () {
        unawaited(player.seek(Duration.zero));
      });
    }
  }

  void _afterOpen(Duration startAt, int id, {bool announce = true}) {
    _applySubtitleStyle();
    _pickDefaultSubtitle();
    unawaited(_applyOffset());
    unawaited(_autoKorean(_loadId));
    unawaited(applyAnime4K(settings().anime4k));
    boosted = false;
    unawaited(player.setRate(speed));
    if (startAt > const Duration(seconds: 5)) {
      // The toast appears only once the position is really there.
      unawaited(_resumeAt(startAt, id, announce: announce));
    } else {
      _pendingSeek = null;
    }
    notifyListeners();
  }

  // ---- subtitles ----------------------------------------------------------------
  List<SubtitleTrackInfo> _importedTracks() {
    final list = db.misc<List>('subs:${request.slug}|${request.episode}') ?? const [];
    return [
      for (final m in list.cast<Map>())
        if (File(m['path'] as String).existsSync()) SubtitleTrackInfo(url: m['path'] as String, label: m['label'] as String)
    ];
  }

  /// Adds an imported/downloaded subtitle file for this episode and selects it.
  Future<void> addExternalSubtitle(String path, String label, {bool user = true}) async {
    final key = 'subs:${request.slug}|${request.episode}';
    final list = [...(db.misc<List>(key) ?? const []).cast<Map>()];
    list.removeWhere((m) => m['path'] == path);
    list.add({'path': path, 'label': label});
    await db.setMisc(key, list);
    final t = SubtitleTrackInfo(url: path, label: label);
    subtitleTracks = [...subtitleTracks.where((x) => x.url != path), t];
    if (!user && _userPickedSubtitle) {
      notifyListeners();
      return;
    }
    await selectSubtitle(t, user: user);
  }

  void _pickDefaultSubtitle() {
    if (subtitleTracks.isEmpty) return;
    final lang = settings().autoKoreanSubs ? 'ko' : settings().subtitleLanguage;
    final pick = subtitleTracks.where((t) => t.language == lang).firstOrNull ??
        subtitleTracks.where((t) => t.language == settings().subtitleLanguage).firstOrNull ??
        subtitleTracks.where((t) => t.isDefault).firstOrNull;
    if (pick != null) unawaited(selectSubtitle(pick, user: false));
  }

  /// True once the viewer picks a track themselves; automatic Korean
  /// subtitles never replace that choice.
  bool _userPickedSubtitle = false;

  Future<void> selectSubtitle(SubtitleTrackInfo? t, {bool user = true}) async {
    if (user) _userPickedSubtitle = true;
    subtitle = t;
    notifyListeners();
    if (t == null) {
      await player.setSubtitleTrack(SubtitleTrack.no());
    } else {
      final synced = _synced[t.url];
      await player.setSubtitleTrack(SubtitleTrack.uri(synced ?? t.url, title: t.label, language: t.language));
    }
    _loadOffset();
    await _applyOffset();
    if (t != null && _synced[t.url] == null && isFansubTrack(t)) unawaited(_autoSync(t, _loadId));
  }

  // ---- automatic sync -------------------------------------------------------------
  /// Original subtitle path -> the copy re-timed against the English track.
  final Map<String, String> _synced = {};
  final Set<String> _syncTried = {};

  String get _trimKey => 'subTrim:${request.slug}|${request.episode}';
  String get _noSyncKey => 'noAutoSync:${request.slug}|${request.episode}';

  /// A re-timed track needs no season-wide offset, only this episode's nudge.
  bool get _isSynced => _synced.containsKey(subtitle?.url);

  void _loadOffset() {
    subtitleOffset = (db.misc<num>(_isSynced ? _trimKey : 'subOffset:${request.slug}') ?? 0).toDouble();
  }

  /// Lines a Korean or imported subtitle up with the stream's English one (or
  /// the one saved with a download). Does nothing when they do not clearly match.
  Future<void> _autoSync(SubtitleTrackInfo t, int id) async {
    if (db.misc<bool>(_noSyncKey) == true || !_syncTried.add(t.url)) return;
    try {
      final references = subtitleTracks.where((x) => x.language == 'en' && !isFansubTrack(x)).toList();
      if (references.isEmpty) return;
      final target = decodeSubtitleBytes(await File(t.url).readAsBytes());
      for (final ref in references) {
        final String text;
        if (ref.url.startsWith('http')) {
          final r = await dio.get<List<int>>(ref.url,
              options: Options(headers: current?.headers, responseType: ResponseType.bytes));
          text = decodeSubtitleBytes(r.data ?? const []);
        } else {
          text = decodeSubtitleBytes(await File(ref.url).readAsBytes());
        }
        if (id != _loadId || _disposed) return;
        final result = autoSync(text, target);
        if (result == null) continue;
        Log.d('autosync', 'shifts ${result.shiftsMs} ms, confidence ${result.confidence.toStringAsFixed(2)}');
        if (!result.changed) return;
        final file = File(p.join(supportDir, 'subs', 'synced', '${request.slug}_${request.episode}_${p.basename(t.url)}'));
        await file.create(recursive: true);
        await file.writeAsString(result.text);
        if (id != _loadId || _disposed) return;
        _synced[t.url] = file.path;
        if (subtitle?.url != t.url) return;
        await selectSubtitle(subtitle, user: false);
        showToast(strings.autoSynced, action: strings.undo, onAction: () => unawaited(_undoSync(t)));
        return;
      }
      Log.d('autosync', 'no confident match for ${t.label}');
    } catch (e) {
      Log.d('autosync', 'failed: $e');
    }
  }

  Future<void> _undoSync(SubtitleTrackInfo t) async {
    _synced.remove(t.url);
    await db.setMisc(_noSyncKey, true);
    if (subtitle?.url == t.url) await selectSubtitle(subtitle, user: false);
  }

  // ---- sync offset ----------------------------------------------------------------
  /// Fansub timing differs from the stream by a fixed amount for a whole
  /// season, so the offset is saved per show (each season is its own show) and
  /// applies to Korean/imported tracks in every episode. The site's own tracks
  /// are already in sync and always play with no offset.
  bool isFansubTrack(SubtitleTrackInfo? t) {
    if (t == null) return false;
    if (t.language == 'ko' || t.label.startsWith('Korean')) return true;
    return _importedTracks().any((x) => x.url == t.url);
  }

  int get subtitleOffsetMs => (subtitleOffset * 1000).round();

  Future<void> _applyOffset() async {
    final d = isFansubTrack(subtitle) ? subtitleOffset : 0.0;
    await _setProp('sub-delay', d.toStringAsFixed(3));
  }

  Future<void> setSubtitleOffsetMs(int ms) async {
    subtitleOffset = ms.clamp(-600000, 600000) / 1000;
    notifyListeners();
    await _applyOffset();
    await db.setMisc(_isSynced ? _trimKey : 'subOffset:${request.slug}', subtitleOffset);
  }

  Future<VideoFit> cycleVideoFit() async {
    final next = videoFit.value.next;
    videoFit.value = next;
    await db.setMisc('fit:${request.slug}', next.name);
    return next;
  }

  Future<void> setSubtitleOffset(double seconds) => setSubtitleOffsetMs((seconds * 1000).round());

  // ---- automatic Korean subtitles -------------------------------------------------
  bool koreanSearching = false;

  Future<void> _autoKorean(int id) async {
    if (!settings().autoKoreanSubs) return;
    final existing = subtitleTracks.where((t) => t.language == 'ko').firstOrNull;
    if (existing != null) {
      if (!_userPickedSubtitle && subtitle != existing) await selectSubtitle(existing, user: false);
      return;
    }
    final slug = request.slug;
    final episode = request.episode;
    koreanSearching = true;
    notifyListeners();
    try {
      final found = await lookupKoreanSub(dio: dio, db: db, slug: slug, malId: malId, episode: episode);
      if (id != _loadId || _disposed) return;
      if (found == null) {
        if (!_userPickedSubtitle) showToast(strings.noKoreanFor(episode));
        return;
      }
      final path = await saveSubtitle(found.subtitle, supportDir, slug, episode);
      await addExternalSubtitle(path, found.label, user: false);
      if (_userPickedSubtitle) return;
      showToast(strings.koreanSubsBy(found.fansubber));
    } catch (e) {
      Log.d('ko-subs', 'auto lookup failed: $e');
    } finally {
      if (id == _loadId && !_disposed) {
        koreanSearching = false;
        notifyListeners();
      }
    }
  }

  void _applySubtitleStyle() {
    final s = settings();
    unawaited(_setProp('sub-font-size', s.subSize.round().toString()));
    unawaited(_setProp('sub-color', '#${s.subColor}'));
    unawaited(_setProp('sub-border-size', s.subOutline.toString()));
    unawaited(_setProp('sub-border-style', s.subBackground ? 'background-box' : 'outline-and-shadow'));
    unawaited(_setProp('sub-back-color', s.subBackground ? '#B0000000' : '#00000000'));
    unawaited(_setProp('sub-pos', s.subPos.round().toString()));
  }

  void refreshSubtitleStyle() => _applySubtitleStyle();

  Future<String?> _getProp(String name) async {
    try {
      final platform = player.platform;
      if (platform != null) return await (platform as dynamic).getProperty(name) as String;
    } catch (e) {
      Log.d('player', 'mpv get $name failed: $e');
    }
    return null;
  }

  Future<void> _setProp(String name, String value) async {
    try {
      final platform = player.platform;
      if (platform != null) await (platform as dynamic).setProperty(name, value);
    } catch (e) {
      Log.d('player', 'mpv $name failed: $e');
    }
  }

  // ---- quality ------------------------------------------------------------------
  Future<void> _loadQualities(StreamSource s) async {
    if (!s.isHls) return;
    try {
      final r = await dio.get<String>(s.signed(s.url),
          options: Options(headers: s.headers, responseType: ResponseType.plain));
      final text = r.data ?? '';
      if (!isMasterPlaylist(text)) return;
      final variants = parseMasterPlaylist(text, Uri.parse(s.url))..sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
      if (_disposed || current != s) return;
      qualities = [QualityOption(strings.auto, null), for (final v in variants) QualityOption(v.label, v.url.toString())];
      quality = qualities.first;
      notifyListeners();
    } catch (e) {
      Log.d('player', 'quality list failed: $e');
    }
  }

  Future<void> selectQuality(QualityOption q) async {
    final s = current;
    if (s == null) return;
    quality = q;
    notifyListeners();
    final pos = _pendingSeek ?? player.state.position;
    final id = _loadId;
    final url = q.url == null ? s.signed(s.url) : s.signed(q.url!);
    await player.open(Media(url, httpHeaders: s.headers), play: true);
    if (id != _loadId || _disposed) return;
    if (pos > const Duration(seconds: 1)) unawaited(_resumeAt(pos, id));
    await selectSubtitle(subtitle, user: false);
  }

  // ---- servers --------------------------------------------------------------------
  Future<void> selectServer(StreamSource s) async {
    if (s == current) return;
    final pos = _pendingSeek ?? player.state.position;
    final id = ++_loadId;
    phase = SessionPhase.loading;
    notifyListeners();
    try {
      await _open(s, pos, id, announce: false);
    } catch (e) {
      phase = SessionPhase.error;
      errorMessage = strings.errServerNoResponse;
      notifyListeners();
    }
  }

  Future<void> switchAudio(AudioType t) async {
    if (t == request.type) return;
    final pos = _pendingSeek ?? player.state.position;
    saveProgress();
    final req = request.copyWith(type: t);
    request = req;
    await _load(req.copyWith(), resume: false);
    // Same as a resume: seek once the new stream can seek, and confirm it.
    if (pos > const Duration(seconds: 3) && phase == SessionPhase.ready) unawaited(_resumeAt(pos, _loadId));
  }

  // ---- playback errors ---------------------------------------------------------------
  int _reloads = 0;
  DateTime _lastReload = DateTime.fromMillisecondsSinceEpoch(0);

  /// Waits before each reload: a network switch takes a few seconds to settle,
  /// and reloading at once just fails again (and used up all three tries).
  static const _reloadDelays = [
    Duration(milliseconds: 800),
    Duration(seconds: 3),
    Duration(seconds: 6),
    Duration(seconds: 10),
    Duration(seconds: 15),
    Duration(seconds: 20),
  ];
  Timer? _stallTimer;
  Timer? _reloadTimer;

  /// Where playback was when the trouble started. A failed reload leaves mpv at
  /// 0:00, so the next one must not take its target from the player.
  Duration? _recoverAt;

  /// Buffering that never ends: after a network switch mpv can sit on a dead
  /// socket without raising an error. Treat 20 s of it as an error.
  void _onBuffering(bool buffering) {
    _stallTimer?.cancel();
    if (!buffering || offline || _disposed || phase != SessionPhase.ready) return;
    _stallTimer = Timer(const Duration(seconds: 20), () {
      if (_disposed || offline || !player.state.buffering) return;
      Log.d('player', 'stalled while buffering, reloading');
      _onPlayerError('stalled');
    });
  }

  void _onPlayerError(String message) {
    if (_disposed || phase != SessionPhase.ready && phase != SessionPhase.loading) return;
    Log.d('player', 'mpv error: $message');
    final s = current;
    if (s == null || offline) {
      phase = SessionPhase.error;
      errorMessage = strings.errCantPlayVideo;
      notifyListeners();
      return;
    }
    if (_reloadTimer?.isActive ?? false) return;
    // Counted over a longer window than before: a bad network can take a minute to come back.
    if (DateTime.now().difference(_lastReload) > const Duration(minutes: 3)) _reloads = 0;
    if (_reloads >= _reloadDelays.length) {
      phase = SessionPhase.error;
      errorMessage = strings.errPlaybackStopped;
      notifyListeners();
      return;
    }
    final delay = _reloadDelays[_reloads++];
    final errorAt = player.state.position;
    final id = _loadId;
    // Before a resume has landed the position is still 0:00: keep the target.
    final pos = _recoverAt ?? _pendingSeek ?? player.state.position;
    if (pos > const Duration(seconds: 1)) _recoverAt = pos;
    _reloadTimer = Timer(delay, () {
      if (_disposed || id != _loadId) return;
      // Still playing: the error was about something else (a subtitle file, one
      // lost segment). If the stream is in fact dead it will stall or fail again.
      final state = player.state;
      if (state.playing && !state.buffering && !state.completed && state.position > errorAt + const Duration(milliseconds: 500)) {
        _reloads--;
        _recoverAt = null;
        return;
      }
      _lastReload = DateTime.now();
      // Re-signed here, not when the error came in: the token lasts ~90 s.
      unawaited(player.open(Media(s.signed(quality?.url ?? s.url), httpHeaders: s.headers), play: true).then((_) {
        if (id != _loadId) return;
        // Reopening drops the external subtitle track.
        if (subtitle != null) unawaited(selectSubtitle(subtitle, user: false));
        if (pos > const Duration(seconds: 1)) unawaited(_resumeAt(pos, id));
      }));
    });
  }

  Future<void> retry() => _load(request, resume: true);

  // ---- progress --------------------------------------------------------------------------
  void saveProgress() {
    // While a resume is on its way the position is still ~0:00.
    if (_pendingSeek != null) return;
    if (_recoverAt != null && player.state.position < _recoverAt!) return;
    final dur = player.state.duration.inMilliseconds;
    final pos = player.state.position.inMilliseconds;
    if (dur <= 0 || phase != SessionPhase.ready) return;
    if (_failedResume != null) {
      if (player.state.position < _keepSavedFor) return;
      _failedResume = null;
    }
    unawaited(db.saveProgress(request.slug, request.episode, pos, dur));
  }

  void _onCompleted() {
    final dur = player.state.duration.inMilliseconds;
    // A dropped stream can look like the end of the file. Marking it watched
    // and moving on would lose the viewer's place.
    if (dur <= 0 || !offline && player.state.position.inMilliseconds < dur * 0.85) {
      _onPlayerError('ended early');
      return;
    }
    if (dur > 0) unawaited(db.saveProgress(request.slug, request.episode, dur, dur));
    if (settings().autoNext && nextEpisode != null) {
      unawaited(playNext());
    }
  }

  Future<void> _computeNext() async {
    final nums = <String>{
      ...db.episodes(request.slug).map((e) => e.number),
      ...db.allDownloads().where((d) => d.slug == request.slug && d.isDone).map((d) => d.episode),
    };
    final cur = double.tryParse(request.episode) ?? 0;
    final later = nums.where((n) => (double.tryParse(n) ?? 0) > cur).toList()
      ..sort((a, b) => (double.tryParse(a) ?? 0).compareTo(double.tryParse(b) ?? 0));
    nextEpisode = later.firstOrNull;
    notifyListeners();
  }

  Future<void> playNext() async {
    final n = nextEpisode;
    if (n == null) return;
    saveProgress();
    await _load(request.copyWith(episode: n), resume: true);
  }

  Future<void> playEpisode(String number) async {
    saveProgress();
    await _load(request.copyWith(episode: number), resume: true);
  }

  // ---- skip intro / outro ------------------------------------------------------------------
  Duration _pos = Duration.zero;
  void _onPosition(Duration p) {
    _pos = p;
    final target = _recoverAt;
    if (target != null && p > target + const Duration(seconds: 5)) _recoverAt = null;
  }

  SkipRange? get activeSkip {
    if (!settings().skipIntroButton) return null;
    final s = _pos.inMilliseconds / 1000;
    if (intro != null && intro!.contains(s)) return intro;
    if (outro != null && outro!.contains(s)) return outro;
    return null;
  }

  bool get activeSkipIsIntro => intro != null && intro!.contains(_pos.inMilliseconds / 1000);

  Future<void> skipActive() async {
    final r = activeSkip;
    if (r != null) await player.seek(Duration(milliseconds: (r.end * 1000).round()));
  }

  /// MyAnimeList id of the current show, from the stored episode or show.
  String? get malId {
    final ep = db.episodes(request.slug).where((e) => e.number == request.episode).firstOrNull;
    final mal = ep?.malId ?? db.show(request.slug)?.malId;
    return mal == null || mal.isEmpty ? null : mal;
  }

  Future<void> _loadSkipTimes() async {
    if (intro != null && outro != null) return;
    final mal = malId;
    final n = int.tryParse(request.episode);
    if (mal == null || mal.isEmpty || n == null) return;
    final id = _loadId;
    try {
      final r = await dio.get<Map<String, dynamic>>('https://api.aniskip.com/v2/skip-times/$mal/$n',
          queryParameters: {'types': ['op', 'ed'], 'episodeLength': 0},
          options: Options(
            listFormat: ListFormat.multi,
            validateStatus: (s) => s != null && s < 500,
            receiveTimeout: const Duration(seconds: 8),
          ));
      if (id != _loadId || _disposed) return;
      for (final x in (r.data?['results'] as List? ?? const [])) {
        final m = x as Map;
        final iv = m['interval'] as Map;
        final range = SkipRange((iv['startTime'] as num).toDouble(), (iv['endTime'] as num).toDouble());
        if (m['skipType'] == 'op') intro ??= range;
        if (m['skipType'] == 'ed') outro ??= range;
      }
      notifyListeners();
    } catch (e) {
      Log.d('player', 'aniskip unavailable: $e');
    }
  }

  // ---- anime4k -----------------------------------------------------------------------------
  Future<void> applyAnime4K(String preset) async {
    anime4kPreset = preset;
    try {
      if (preset == 'off') {
        await _setProp('glsl-shaders', '');
      } else {
        final dir = await Anime4K.install(supportDir);
        if (!Anime4K.available(preset, dir)) {
          showToast(strings.anime4kMissing);
          anime4kPreset = 'off';
        } else {
          if (Platform.isAndroid) {
            await _setProp('hwdec', 'mediacodec-copy');
          }
          await _setProp('glsl-shaders', Anime4K.shaderList(preset, dir));
          unawaited(_verifyAnime4K(preset));
        }
      }
    } catch (e) {
      Log.d('player', 'anime4k failed: $e');
    }
    notifyListeners();
  }

  /// Confirms the shaders actually run by reading mpv's `vo-passes` (the render
  /// passes of recent frames; user shaders appear under their `//!DESC` names,
  /// "Anime4K-v4.0-..."). Reports the result in a toast and the log.
  Future<void> _verifyAnime4K(String preset) async {
    // Give mpv a few rendered frames with the new shaders.
    await Future<void>.delayed(const Duration(seconds: 3));
    if (_disposed || anime4kPreset != preset) return;
    final passes = await _getProp('vo-passes');
    final shaders = await _getProp('glsl-shaders');
    Log.d('player', 'anime4k: glsl-shaders=$shaders');
    final result = Anime4K.checkPasses(passes);
    Log.d('player', 'anime4k: ${result.detail}');
    if (result.running == true) {
      showToast(strings.anime4kRunning(strings.anime4kMode(preset), result.count));
    } else if (result.running == false) {
      showToast(strings.anime4kDidntStart);
    }
  }

  // ---- misc ------------------------------------------------------------------------------------
  Future<void> setSpeed(double v) async {
    speed = v;
    if (!boosted) await player.setRate(v);
    notifyListeners();
  }

  /// Plays at [boostRate] while a press is held, without changing [speed].
  bool boosted = false;
  static const boostRate = 2.0;

  void setBoost(bool on) {
    if (boosted == on) return;
    boosted = on;
    unawaited(player.setRate(on ? boostRate : speed));
    notifyListeners();
  }

  DateTime _actionToastAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  void showToast(String message, {String? action, VoidCallback? onAction}) {
    toast = message;
    if (action != null) {
      _actionToastAt = DateTime.now();
      toastAction = action;
      toastCallback = onAction;
    } else if (DateTime.now().difference(_actionToastAt) > const Duration(seconds: 4)) {
      // A plain message right after "Start over" or "Undo" keeps that button.
      toastAction = null;
      toastCallback = null;
    }
    toastSerial++;
    notifyListeners();
  }

  static String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '${d.inMinutes}:$s';
  }

  @override
  void dispose() {
    if (_disposed) return;
    saveProgress();
    _disposed = true;
    _ticker?.cancel();
    _serverTimer?.cancel();
    _stallTimer?.cancel();
    _reloadTimer?.cancel();
    unawaited(_resolveSub?.cancel());
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(player.dispose());
    videoFit.dispose();
    super.dispose();
  }
}
