import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:oobleck/core/subtitles/auto_sync.dart';
import 'package:oobleck/core/subtitles/smi.dart';

/// An episode's worth of irregularly spaced lines.
List<SubCue> _episode(int seed, {int lines = 320}) {
  final r = Random(seed);
  var t = 20000;
  return [
    for (var i = 0; i < lines; i++)
      () {
        t += 800 + r.nextInt(6500);
        final c = SubCue(t, t + 700 + r.nextInt(2500), 'line $i');
        t = c.endMs;
        return c;
      }()
  ];
}

/// The same lines as another translator would time them: a little jitter, some
/// dropped, then moved off by [shift].
List<SubCue> _fansub(List<SubCue> ref, int Function(int start) shift, {int seed = 7}) {
  final r = Random(seed);
  return [
    for (final c in ref)
      if (r.nextDouble() > 0.15)
        SubCue(c.startMs + shift(c.startMs) + r.nextInt(300) - 150, c.endMs + shift(c.startMs) + r.nextInt(600) - 300, '대사')
  ];
}

/// Largest distance of a re-timed line from the reference line it came from.
double _within(List<SubCue> ref, String synced, int ms) {
  final got = parseSpans(synced);
  final ok = got.where((s) => ref.any((c) => (c.startMs - s.start).abs() <= ms)).length;
  return ok / got.length;
}

void main() {
  final ref = _episode(1);
  final english = cuesToVtt(ref);

  test('removes a constant offset', () {
    final r = autoSync(english, cuesToSrt(_fansub(ref, (_) => 12400)))!;
    expect(r.shiftsMs.single, closeTo(-12400, 100));
    expect(_within(ref, r.text, 250), greaterThan(0.97));
  });

  test('follows offsets that change at cuts', () {
    final half = ref[160].startMs;
    final last = ref[270].startMs;
    final sub = _fansub(ref, (s) => s < half ? -3000 : (s < last ? 7000 : 37000));
    final r = autoSync(english, cuesToSrt(sub))!;
    expect(r.shiftsMs, hasLength(3));
    expect(_within(ref, r.text, 250), greaterThan(0.95));
  });

  test('copes with a translator who splits, merges and times lines loosely', () {
    final r = Random(3);
    final sub = <SubCue>[];
    for (var i = 0; i + 1 < ref.length; i += 1) {
      final c = ref[i];
      final j = r.nextInt(800) - 400 + 21500;
      final roll = r.nextDouble();
      if (roll < 0.15) {
        sub.add(SubCue(c.startMs + j, ref[++i].endMs + j, '합침'));
      } else if (roll < 0.3) {
        final mid = (c.startMs + c.endMs) ~/ 2;
        sub..add(SubCue(c.startMs + j, mid + j, '나눔'))..add(SubCue(mid + j, c.endMs + j, '나눔'));
      } else {
        sub.add(SubCue(c.startMs + j, c.endMs + j, '대사'));
      }
    }
    final got = autoSync(english, cuesToSrt(sub))!;
    expect(got.shiftsMs.single, closeTo(-21500, 200));
  });

  test('leaves an already synced file alone', () {
    final r = autoSync(english, cuesToSrt(_fansub(ref, (_) => 0)))!;
    expect(r.changed, isFalse);
  });

  test('rejects subtitles of a different episode', () {
    for (var seed = 2; seed < 12; seed++) {
      expect(autoSync(english, cuesToSrt(_episode(seed))), isNull, reason: 'seed $seed');
    }
  });

  test('rejects a track with too few lines', () {
    expect(autoSync(cuesToVtt(ref.sublist(0, 20)), cuesToSrt(ref)), isNull);
  });

  test('moves ASS timestamps in place, signs included, without matching on them', () {
    String t(int ms) => '${ms ~/ 3600000}:${(ms ~/ 60000 % 60).toString().padLeft(2, '0')}:'
        '${(ms ~/ 1000 % 60).toString().padLeft(2, '0')}.${(ms % 1000 ~/ 10).toString().padLeft(2, '0')}';
    final ass = StringBuffer('[Events]\n');
    for (final c in _fansub(ref, (_) => 5000)) {
      ass.writeln('Dialogue: 0,${t(c.startMs)},${t(c.endMs)},Default,,0,0,0,,대사, 쉼표');
    }
    ass.writeln('Dialogue: 0,0:10:00.00,0:10:05.00,Signs,,0,0,0,,{\\pos(1,2)}간판');
    final r = autoSync(english, ass.toString())!;
    expect(r.text, contains('Dialogue: 0,0:09:55.0'));
    expect(r.text, contains(',Signs,,0,0,0,,{\\pos(1,2)}간판'));
    expect(r.text, contains('대사, 쉼표'));
  });
}
