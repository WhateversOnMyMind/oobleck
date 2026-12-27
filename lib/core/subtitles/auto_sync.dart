/// Re-times one subtitle file against another that is already in sync with the
/// video, using timestamps only, so the two may be in different languages.
///
/// A fansub made for another release is usually off by a fixed amount that
/// changes at a few cuts (opening, recap, adverts). Every candidate shift is
/// scored per line, and a dynamic program picks a shift per line, paying a
/// penalty each time the shift changes.
library;

import 'dart:math';
import 'dart:typed_data';

class Span {
  const Span(this.start, this.end);
  final int start;
  final int end;
}

/// One `start/end` pair found in a subtitle file, with the range of text that
/// holds it so it can be rewritten in place (keeping styles and positions).
class _Timing {
  _Timing(this.from, this.to, this.span, this.dialogue);
  final int from;
  final int to;
  final Span span;

  /// False for signs and song lyrics, which the two files rarely share.
  final bool dialogue;
}

final _arrow = RegExp(r'((?:\d+:)?\d{1,2}:\d{2}[.,]\d{1,3})[ \t]*-->[ \t]*((?:\d+:)?\d{1,2}:\d{2}[.,]\d{1,3})');
final _ass = RegExp(r'^Dialogue:[^,\n]*,(\d+:\d{2}:\d{2}\.\d{2}),(\d+:\d{2}:\d{2}\.\d{2}),([^,\n]*),(.*)$', multiLine: true);
final _notDialogue = RegExp(r'sign|song|lyric|karaoke|title|^op|^ed', caseSensitive: false);

int _ms(String t) {
  final parts = t.replaceAll(',', '.').split(':');
  var ms = (double.parse(parts.last) * 1000).round();
  ms += int.parse(parts[parts.length - 2]) * 60000;
  if (parts.length > 2) ms += int.parse(parts[parts.length - 3]) * 3600000;
  return ms;
}

List<_Timing> _timings(String text) {
  final out = <_Timing>[];
  for (final m in _ass.allMatches(text)) {
    final rest = m.group(4)!;
    final style = m.group(3)!;
    final from = text.indexOf(m.group(1)!, m.start);
    final to = text.indexOf(m.group(2)!, from + m.group(1)!.length) + m.group(2)!.length;
    out.add(_Timing(from, to, Span(_ms(m.group(1)!), _ms(m.group(2)!)),
        !_notDialogue.hasMatch(style) && !rest.contains(r'\pos') && !rest.contains(r'\move')));
  }
  if (out.isNotEmpty) return out;
  for (final m in _arrow.allMatches(text)) {
    final eol = text.indexOf(RegExp(r'\r?\n\r?\n'), m.end);
    final body = text.substring(m.end, eol < 0 ? text.length : eol);
    out.add(_Timing(m.start, m.end, Span(_ms(m.group(1)!), _ms(m.group(2)!)), !body.contains('♪')));
  }
  return out;
}

/// Spoken lines of an SRT, WebVTT or ASS file, in time order.
List<Span> parseSpans(String text) => [
      for (final t in _timings(text))
        if (t.dialogue && t.span.end > t.span.start) t.span
    ]..sort((a, b) => a.start.compareTo(b.start));

class SyncResult {
  SyncResult(this.text, this.shiftsMs, this.confidence);

  /// The target file with its timestamps moved.
  final String text;

  /// The distinct shifts applied, in order of appearance.
  final List<int> shiftsMs;

  /// Share of lines that now start together with a reference line.
  final double confidence;

  bool get changed => shiftsMs.any((s) => s.abs() > 150);
}

const _step = 100;
const _maxShift = 180000;
const _switchPenalty = 6.0;
const _near = 400;

/// Below this many lines there is too little to match on (a signs-only track).
const _minLines = 40;

/// Unrelated files reach about 0.3 by chance, matching ones well over half.
const _minConfidence = 0.45;

/// Returns null when the files do not clearly belong together; the caller then
/// leaves the subtitle as it is.
SyncResult? autoSync(String reference, String target) {
  final ref = parseSpans(reference);
  final timings = _timings(target);
  final lines = parseSpans(target);
  if (ref.length < _minLines || lines.length < _minLines) return null;

  // Reference timeline in _step bins: how much is spoken, and how close a bin
  // is to the start of a line.
  final size = (ref.map((s) => s.end).reduce(max) ~/ _step) + 2;
  final spoken = Int32List(size + 1);
  final onset = Float64List(size);
  final busy = Uint8List(size);
  for (final s in ref) {
    for (var b = s.start ~/ _step; b < s.end ~/ _step && b < size; b++) {
      busy[b] = 1;
    }
    final at = (s.start / _step).round();
    const reach = _near ~/ _step;
    for (var k = -reach; k <= reach; k++) {
      final b = at + k;
      if (b < 0 || b >= size) continue;
      onset[b] = max(onset[b], 1 - k.abs() / (reach + 1));
    }
  }
  for (var b = 0; b < size; b++) {
    spoken[b + 1] = spoken[b] + busy[b];
  }

  const states = 2 * _maxShift ~/ _step + 1;
  const zero = _maxShift ~/ _step;
  var best = Float64List(states);
  final back = <Int32List>[];
  for (var i = 0; i < lines.length; i++) {
    final a = (lines[i].start / _step).round();
    final len = max(1, ((lines[i].end - lines[i].start) / _step).round());
    var top = 0;
    for (var d = 1; d < states; d++) {
      if (best[d] > best[top]) top = d;
    }
    final next = Float64List(states);
    final from = Int32List(states);
    for (var d = 0; d < states; d++) {
      final s = a + d - zero;
      final covered = spoken[(s + len).clamp(0, size)] - spoken[s.clamp(0, size)];
      final score = covered / len * 0.5 + (s >= 0 && s < size ? onset[s] : 0);
      final jump = best[top] - _switchPenalty;
      final stay = best[d];
      from[d] = i > 0 && jump > stay ? top : d;
      next[d] = (i > 0 ? max(stay, jump) : 0) + score;
    }
    back.add(from);
    best = next;
  }

  // Walk back; among equal ends prefer the smallest shift.
  var d = zero;
  for (var k = 0; k < states; k++) {
    if (best[k] > best[d] + 1e-9 || (best[k] > best[d] - 1e-9 && (k - zero).abs() < (d - zero).abs())) d = k;
  }
  final path = List<int>.filled(lines.length, 0);
  for (var i = lines.length - 1; i >= 0; i--) {
    path[i] = (d - zero) * _step;
    d = back[i][d];
  }

  // Refine each run of equal shift to the median error of its matched lines.
  final starts = [for (final s in ref) s.start];
  int nearest(int t) {
    var lo = 0, hi = starts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (starts[mid] < t) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo > 0 && t - starts[lo - 1] < starts[lo] - t) lo--;
    return starts[lo] - t;
  }

  final shifts = <int>[];
  final runs = <(int, int)>[]; // first line start in the target, shift
  var matched = 0;
  for (var i = 0; i < lines.length;) {
    var j = i;
    while (j < lines.length && path[j] == path[i]) {
      j++;
    }
    final errors = [
      for (var k = i; k < j; k++)
        if (nearest(lines[k].start + path[i]).abs() <= _near) nearest(lines[k].start + path[i])
    ]..sort();
    final shift = path[i] + (errors.isEmpty ? 0 : errors[errors.length ~/ 2]);
    matched += errors.length;
    shifts.add(shift);
    runs.add((lines[i].start, shift));
    i = j;
  }
  final confidence = matched / lines.length;
  // Many different shifts means the program is fitting noise.
  if (confidence < _minConfidence || runs.length > 6) return null;

  int shiftAt(int start) {
    var s = runs.first.$2;
    for (final r in runs) {
      if (r.$1 <= start) s = r.$2;
    }
    return s;
  }

  final ass = _ass.hasMatch(target);
  String stamp(int ms, String like) {
    final t = max(0, ms);
    String two(int v) => v.toString().padLeft(2, '0');
    final m = two(t ~/ 60000 % 60), s = two(t ~/ 1000 % 60);
    if (ass) return '${t ~/ 3600000}:$m:$s.${two(t % 1000 ~/ 10)}';
    return '${two(t ~/ 3600000)}:$m:$s${like.contains(',') ? ',' : '.'}${(t % 1000).toString().padLeft(3, '0')}';
  }

  final out = StringBuffer();
  var done = 0;
  for (final t in timings) {
    final like = target.substring(t.from, t.to);
    final shift = shiftAt(t.span.start);
    out
      ..write(target.substring(done, t.from))
      ..write(stamp(t.span.start + shift, like))
      ..write(ass ? ',' : ' --> ')
      ..write(stamp(t.span.end + shift, like));
    done = t.to;
  }
  out.write(target.substring(done));
  return SyncResult(out.toString(), shifts, confidence);
}
