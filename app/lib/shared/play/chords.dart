// Chord pads (docs/app.md "Chords"): each pad plays a whole chord. A voicing is a chord shape, kept as semitone
// offsets from a root; a pad is a root note, an octave and one voicing, so a shape is made once, used on any root,
// and editing it changes every pad that uses it. Pure logic: presses in, MIDI 1.0 messages out; the page
// (shared/ui/chords_view.dart) draws it and forwards touches.
import 'dart:async';

const kRootNames = ['c', 'c#', 'd', 'd#', 'e', 'f', 'f#', 'g', 'g#', 'a', 'a#', 'b'];
const kDegreeNames = ['1', 'b2', '2', 'b3', '3', '4', 'b5', '5', 'b6', '6', 'b7', '7'];

/// A voicing's offsets: an octave below the root to two above (the editor's three rows).
const kIvMin = -12, kIvMax = 23;
const kPadOctaves = (1, 6); // octave 3 with root c is note 48
const kChordOctaves = (-2, 2); // the shift of all pads
const kVoicingNameMax = 7; // what fits on a pad
const kChordPads = 8;

/// The gap between two notes of a strummed chord: strum 0..100 is 0..60 ms.
Duration strumGap(int strum) => Duration(microseconds: strum.clamp(0, 100) * 600);

class Voicing {
  final String id; // stable, never used again
  String name;
  List<int> iv; // ascending, no duplicates; may leave out 0 (rootless) and may be empty (silent)
  Voicing(this.id, this.name, this.iv);

  /// Adds or removes [offset].
  void toggle(int offset) {
    if (offset < kIvMin || offset > kIvMax) return;
    iv = iv.contains(offset) ? (iv.toList()..remove(offset)) : ([...iv, offset]..sort());
  }

  /// The notes on [base] (c3 to hear a voicing by itself), ascending, 0..127.
  List<int> notes([int base = 48]) => [
        for (final o in iv)
          if (base + o >= 0 && base + o <= 127) base + o
      ]..sort();

  Quality get quality {
    final pcs = {for (final o in iv) o % 12};
    return pcs.contains(4) ? Quality.major : (pcs.contains(3) ? Quality.minor : Quality.open);
  }
}

/// What a pad's colour says: the voicing has a major third, a minor third, or neither (sus, power, open).
enum Quality { major, minor, open }

class ChordPad {
  int root; // pitch class, 0 = c
  int oct;
  String v; // a voicing's id
  ChordPad(this.root, this.oct, this.v);
}

class ChordState {
  List<Voicing> voicings; // never empty
  List<ChordPad> pads;
  int vel; // 0..100, as shown
  int strum; // 0..100
  int oct; // all pads, in octaves
  bool latch;
  int nextId;

  ChordState(this.voicings, this.pads, {this.vel = 80, this.strum = 0, this.oct = 0, this.latch = false, int? nextId})
      : nextId = nextId ?? voicings.length + 1;

  factory ChordState.defaults() {
    var n = 1;
    Voicing mk(String name, List<int> iv) => Voicing('v${n++}', name, iv);
    final v = [
      mk('maj7', [0, 7, 11, 16]),
      mk('min7', [0, 7, 10, 15]),
      mk('dom7', [0, 10, 16, 19]),
      mk('min9', [-12, 3, 7, 10, 14]),
      mk('add9', [0, 7, 14, 16]),
      mk('sus2', [0, 7, 14, 19]),
      mk('maj', [0, 4, 7, 12]),
      mk('min', [0, 3, 7, 12]),
    ];
    ChordPad pad(int root, int i) => ChordPad(root, 3, v[i].id);
    // c maj7, d min7, e min7, f maj7, g dom7, a min9, f add9, g sus2
    return ChordState(v, [pad(0, 0), pad(2, 1), pad(4, 1), pad(5, 0), pad(7, 2), pad(9, 3), pad(5, 4), pad(7, 5)],
        nextId: n);
  }

  /// The voicing [id]; the first one for an id that is gone, so a pad never points at nothing.
  Voicing voicing(String id) => voicings.firstWhere((v) => v.id == id, orElse: () => voicings.first);

  /// The notes of pad [i], ascending, 0..127.
  List<int> padNotes(int i) {
    final p = pads[i];
    return voicing(p.v).notes(12 * (p.oct + 1 + oct) + p.root);
  }

  /// [vel] as a MIDI velocity: 0 is 1, 100 is 127.
  int get velocity => (1 + vel.clamp(0, 100) / 100 * 126).round();

  Voicing add() {
    final v = Voicing('v${nextId++}', 'new', [0, 7]);
    voicings.add(v);
    return v;
  }

  /// Not the last one. Pads that used it move to the first one left.
  bool delete(String id) {
    if (voicings.length < 2 || !voicings.any((v) => v.id == id)) return false;
    voicings.removeWhere((v) => v.id == id);
    for (final p in pads) {
      if (p.v == id) p.v = voicings.first.id;
    }
    return true;
  }

  Map<String, dynamic> toJson() => {
        'voicings': [
          for (final v in voicings) {'id': v.id, 'name': v.name, 'iv': v.iv}
        ],
        'pads': [
          for (final p in pads) {'root': p.root, 'oct': p.oct, 'v': p.v}
        ],
        'vel': vel,
        'strum': strum,
        'oct': oct,
        'latch': latch,
        'nextId': nextId,
      };

  /// What was saved, with every value brought into range; the defaults for anything that is not a saved state.
  factory ChordState.fromJson(Object? j) {
    try {
      final m = j as Map<String, dynamic>;
      final voicings = [
        for (final v in m['voicings'] as List)
          Voicing(
              v['id'] as String,
              v['name'] as String,
              {
                for (final o in v['iv'] as List)
                  if (o as int >= kIvMin && o <= kIvMax) o
              }.toList()
                ..sort()),
      ];
      final pads = [
        for (final p in m['pads'] as List)
          ChordPad((p['root'] as int) % 12, (p['oct'] as int).clamp(kPadOctaves.$1, kPadOctaves.$2), p['v'] as String),
      ];
      if (voicings.isEmpty || pads.length != kChordPads || {for (final v in voicings) v.id}.length != voicings.length) {
        return ChordState.defaults();
      }
      // an id is "v<n>": the next one is past every one in use, whatever the file says
      var next = m['nextId'] as int? ?? 1;
      for (final v in voicings) {
        final n = int.tryParse(v.id.substring(1)) ?? 0;
        if (n >= next) next = n + 1;
      }
      return ChordState(voicings, pads,
          vel: (m['vel'] as int).clamp(0, 100),
          strum: (m['strum'] as int).clamp(0, 100),
          oct: (m['oct'] as int).clamp(kChordOctaves.$1, kChordOctaves.$2),
          latch: m['latch'] as bool,
          nextId: next);
    } catch (_) {
      return ChordState.defaults();
    }
  }
}

class _Hold {
  final int channel;
  final timers = <Timer>[]; // the notes of a strum that have not sounded yet
  final sent = <int>[];
  _Hold(this.channel);
}

/// What each key (a pad, or the editor's "hear") holds. A key lets go of the notes it really sent, not of what its
/// chord is by then, so an octave or voicing change under a held pad leaves nothing sounding. Two held pads can share
/// a note: notes are counted, and the note off goes out when the last pad holding it lets go.
class NoteLedger {
  final void Function(List<List<int>> msgs) send;
  final Timer Function(Duration, void Function()) timer; // the strum's clock (a test's own)
  final _held = <Object, _Hold>{};
  final _counts = <(int, int), int>{}; // (channel, note) -> keys holding it

  NoteLedger(this.send, {this.timer = Timer.new});

  bool isHeld(Object key) => _held.containsKey(key);
  bool get active => _held.isNotEmpty;

  /// [notes] from low to high, [strum] apart (the first at once). A key that still holds notes lets go of them first.
  void start(Object key, List<int> notes, int velocity, {int strum = 0, int channel = 0}) {
    final out = _release(key);
    final h = _Hold(channel), gap = strumGap(strum);
    List<int> on(int n) {
      _counts[(channel, n)] = (_counts[(channel, n)] ?? 0) + 1;
      h.sent.add(n);
      return [0x90 | channel, n, velocity.clamp(1, 127)];
    }

    for (var i = 0; i < notes.length; i++) {
      final n = notes[i];
      if (i == 0 || gap == Duration.zero) {
        out.add(on(n));
      } else {
        h.timers.add(timer(gap * i, () => send([on(n)])));
      }
    }
    _held[key] = h;
    if (out.isNotEmpty) send(out);
  }

  void stop(Object key) {
    final out = _release(key);
    if (out.isNotEmpty) send(out);
  }

  void stopAll() {
    final out = [for (final k in _held.keys.toList()) ..._release(k)];
    if (out.isNotEmpty) send(out);
  }

  List<List<int>> _release(Object key) {
    final h = _held.remove(key);
    if (h == null) return [];
    for (final t in h.timers) {
      t.cancel(); // a strum let go half way: the rest never sounds
    }
    final out = <List<int>>[];
    for (final n in h.sent) {
      final c = (_counts[(h.channel, n)] ?? 1) - 1;
      if (c <= 0) {
        _counts.remove((h.channel, n));
        out.add([0x80 | h.channel, n, 0]);
      } else {
        _counts[(h.channel, n)] = c;
      }
    }
    return out;
  }
}

/// Pads pressed and let go, with latch: a latched pad sounds until it is pressed again or another pad is (one at a
/// time).
class PadPlayer {
  final NoteLedger ledger;
  final ChordState Function() state;
  int channel;
  int? latched;

  PadPlayer(this.ledger, this.state, {this.channel = 0});

  bool sounding(int i) => ledger.isHeld(('pad', i));

  void press(int i) {
    final s = state();
    void play() => ledger.start(('pad', i), s.padNotes(i), s.velocity, strum: s.strum, channel: channel);
    if (!s.latch) return play();
    if (latched == i) {
      ledger.stop(('pad', i));
      latched = null;
      return;
    }
    if (latched != null) ledger.stop(('pad', latched!));
    latched = i;
    play();
  }

  void release(int i) {
    if (!state().latch) ledger.stop(('pad', i));
  }

  /// Everything off: latch switched, the octave of all pads changed, the page or one of its views left, the app no
  /// longer in front.
  void panic() {
    ledger.stopAll();
    latched = null;
  }
}
