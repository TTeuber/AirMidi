import 'dart:async';
import 'dart:convert';

import 'package:airmidi/shared/play/chords.dart';
import 'package:flutter_test/flutter_test.dart';

/// The strum's clock, by hand.
class FakeTimers {
  final due = <(Duration, void Function(), _T)>[];
  Timer call(Duration d, void Function() f) {
    final t = _T();
    due.add((d, f, t));
    return t;
  }

  /// Fires what is due within [d], in order.
  void run(Duration d) {
    final now = due.where((e) => e.$1 <= d && e.$3.isActive).toList()..sort((a, b) => a.$1.compareTo(b.$1));
    for (final e in now) {
      e.$3.isActive = false;
      e.$2();
    }
  }
}

class _T implements Timer {
  @override
  bool isActive = true;
  @override
  void cancel() => isActive = false;
  @override
  int get tick => 0;
}

void main() {
  late List<List<int>> sent;
  late FakeTimers timers;
  late NoteLedger ledger;
  late ChordState s;
  late PadPlayer player;

  setUp(() {
    sent = [];
    timers = FakeTimers();
    ledger = NoteLedger(sent.addAll, timer: timers.call);
    s = ChordState.defaults();
    player = PadPlayer(ledger, () => s);
  });

  List<String> log() => [for (final m in sent) '${m[0] & 0xF0 == 0x90 ? 'on' : 'off'} ${m[1]}'];

  test('the notes of a pad: root, octave, the shift of all pads; out of range left out', () {
    expect(s.padNotes(0), [48, 55, 59, 64]); // c maj7 at octave 3
    expect(s.padNotes(5), [45, 60, 64, 67, 71]); // a min9: an a below, rootless above
    s.oct = 1;
    expect(s.padNotes(0), [60, 67, 71, 76]);
    s.pads[0]
      ..root = 11
      ..oct = 6;
    s.oct = 2;
    expect(s.padNotes(0), [119, 126]); // b8 and up: what MIDI has
  });

  test('velocity 0..100 is 1..127', () {
    expect((s..vel = 0).velocity, 1);
    expect((s..vel = 80).velocity, 102);
    expect((s..vel = 100).velocity, 127);
  });

  test('quality from the third, in any octave', () {
    expect(Voicing('a', '', [0, 7, 16]).quality, Quality.major);
    expect(Voicing('a', '', [-9, 0, 7]).quality, Quality.minor); // -9 is a minor third an octave down
    expect(Voicing('a', '', [0, 7, 14]).quality, Quality.open);
    expect(Voicing('a', '', [0, 3, 4]).quality, Quality.major);
  });

  test('a pad sends its chord and takes it back', () {
    player.press(0);
    expect(sent, [
      [0x90, 48, 102],
      [0x90, 55, 102],
      [0x90, 59, 102],
      [0x90, 64, 102],
    ]);
    sent.clear();
    player.release(0);
    expect(log(), ['off 48', 'off 55', 'off 59', 'off 64']);
    expect(ledger.active, isFalse);
  });

  test('a pad lets go of what it sent, not of what it is by then', () {
    player.press(0);
    s.oct = 1;
    s.pads[0].v = s.voicings[6].id;
    sent.clear();
    player.release(0);
    expect(log(), ['off 48', 'off 55', 'off 59', 'off 64']);
  });

  test('two pads sharing a note: it ends with the last pad that holds it', () {
    player.press(0); // c maj7: 48 55 59 64
    player.press(2); // e min7: 52 59 62 67
    sent.clear();
    player.release(0);
    expect(log(), ['off 48', 'off 55', 'off 64']); // 59 is still the e chord's
    player.release(2);
    expect(log().sublist(3), ['off 52', 'off 59', 'off 62', 'off 67']);
  });

  test('strum: low to high a gap apart, the first at once; let go half way and the rest never sounds', () {
    s.strum = 50; // 30 ms
    player.press(0);
    expect(log(), ['on 48']);
    timers.run(const Duration(milliseconds: 30));
    expect(log(), ['on 48', 'on 55']);
    player.release(0);
    timers.run(const Duration(seconds: 1));
    expect(log(), ['on 48', 'on 55', 'off 48', 'off 55']);
    expect(strumGap(100), const Duration(milliseconds: 60));
  });

  test('latch: a pad stays on, another pad takes over, the same pad again ends it', () {
    s.latch = true;
    player.press(0);
    player.release(0);
    expect(log().where((m) => m.startsWith('off')), isEmpty);
    player.press(1);
    player.release(1);
    expect(log().sublist(4), ['off 48', 'off 55', 'off 59', 'off 64', 'on 50', 'on 57', 'on 60', 'on 65']);
    player.press(1);
    expect(ledger.active, isFalse);
    expect(player.latched, isNull);
  });

  test('panic ends everything, a strum under way too', () {
    s.strum = 100;
    player.press(0);
    player.press(1);
    player.panic();
    timers.run(const Duration(seconds: 1));
    expect(log(), ['on 48', 'on 50', 'off 48', 'off 50']);
  });

  test('voicings: toggle a note, add, delete (never the last; its pads go to the first left)', () {
    final v = s.voicings[6]; // maj 0 4 7 12
    v.toggle(-12);
    expect(v.iv, [-12, 0, 4, 7, 12]);
    v.toggle(4);
    expect(v.iv, [-12, 0, 7, 12]);
    v.toggle(24); // past the editor's rows
    expect(v.iv, [-12, 0, 7, 12]);
    final added = s.add();
    expect([
      added.id,
      added.name,
      added.iv
    ], [
      'v9',
      'new',
      [0, 7]
    ]);
    expect(s.delete('v2'), isTrue); // min7: pads 1 and 2
    expect([s.pads[1].v, s.pads[2].v], ['v1', 'v1']);
    while (s.voicings.length > 1) {
      s.delete(s.voicings.last.id);
    }
    expect(s.delete(s.voicings.first.id), isFalse);
    expect(s.add().id, 'v10'); // an id is not used twice
  });

  test('saved and read back; anything else is the defaults', () {
    s
      ..vel = 55
      ..strum = 20
      ..oct = -1
      ..latch = true;
    s.pads[3]
      ..root = 10
      ..oct = 5;
    s.voicings[0].name = 'mine';
    final back = ChordState.fromJson(jsonDecode(jsonEncode(s.toJson())));
    expect(back.toJson(), s.toJson());
    expect(ChordState.fromJson(null).toJson(), ChordState.defaults().toJson());
    expect(ChordState.fromJson({'voicings': [], 'pads': []}).toJson(), ChordState.defaults().toJson());
    final odd = s.toJson()..['vel'] = 900;
    (odd['voicings'] as List)[1]['iv'] = [7, 0, 7, 99];
    final fixed = ChordState.fromJson(jsonDecode(jsonEncode(odd)));
    expect(fixed.vel, 100);
    expect(fixed.voicings[1].iv, [0, 7]);
  });
}
