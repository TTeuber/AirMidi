// Chord pads, drawn (docs/app.md "Chords"; the logic is shared/play/chords.dart): eight pads that each play a chord,
// and three views of them. "play": the pads, with velocity, strum, an octave shift for all pads and latch. "pads":
// tap a pad, give it a root, an octave and a voicing. "voice": the voicings themselves, each a grid of notes around
// the root. A pad has the colour of its voicing's third (major, minor, none) and draws the voicing as ticks by
// pitch. The phone and the desktop each put their own bar round this view. Everything is laid out in units of
// 1/800 of the column's width, as the prototype it comes from was.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:airmidi/shared/link/link.dart';
import 'package:airmidi/shared/midi/mpe.dart';
import 'package:airmidi/shared/play/chords.dart';
import 'package:airmidi/shared/ui/clickable.dart';
import 'package:airmidi/shared/ui/theme.dart';

const kChordsKey = 'chords'; // the saved state, one JSON string

enum ChordsTab { play, pads, voice }

typedef _Hue = ({Color base, Color drag});

_Hue _hueOf(Voicing v) => stripHues[v.quality.index];

/// The digit row plays the pads on a computer, by position (physical key).
const _padKeys = [
  PhysicalKeyboardKey.digit1,
  PhysicalKeyboardKey.digit2,
  PhysicalKeyboardKey.digit3,
  PhysicalKeyboardKey.digit4,
  PhysicalKeyboardKey.digit5,
  PhysicalKeyboardKey.digit6,
  PhysicalKeyboardKey.digit7,
  PhysicalKeyboardKey.digit8,
];

class ChordsView extends StatefulWidget {
  final MidiLink? link; // none: plays silently
  final int channel; // 0-based
  final bool keysHint; // a computer: say that 1 to 8 play the pads
  const ChordsView({super.key, this.link, this.channel = 0, this.keysHint = false});

  @override
  State<ChordsView> createState() => _ChordsViewState();
}

class _ChordsViewState extends State<ChordsView> {
  ChordState? state; // null until the saved one is read
  ChordsTab tab = ChordsTab.play;
  int sel = 0; // the pad the pads view edits
  String vsel = ''; // the voicing the voice view edits
  late final ledger = NoteLedger(_send);
  late final player = PadPlayer(ledger, () => state!, channel: widget.channel);
  final down = <int, int>{}; // pointer -> pad
  final keysDown = <PhysicalKeyboardKey>{};
  Timer? hearTimer;
  double padH = 0; // px; taller in the play view where the screen has the room (a phone held upright)
  Future<void> _q = Future.value();
  final focus = FocusNode();
  final name = TextEditingController();
  late final AppLifecycleListener life;
  String? error;

  @override
  void initState() {
    super.initState();
    // plain notes on one channel: the strips' MPE zone off first, as the keys do
    _send(mpeSetup(0));
    // a finger or key let go while the app is not in front never comes back here
    life = AppLifecycleListener(onInactive: _panic, onHide: _panic);
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      Object? saved;
      try {
        saved = jsonDecode(p.getString(kChordsKey) ?? 'null');
      } catch (_) {}
      setState(() {
        state = ChordState.fromJson(saved);
        _selectVoicing(state!.voicings.first);
      });
    });
  }

  @override
  void dispose() {
    hearTimer?.cancel();
    ledger.stopAll();
    life.dispose();
    focus.dispose();
    name.dispose();
    super.dispose();
  }

  // One batch at a time, in order (a link takes a batch before the next).
  void _send(List<List<int>> msgs) {
    final l = widget.link;
    if (l == null || msgs.isEmpty) return;
    _q = _q.then((_) => l.send(msgs)).catchError((e) {
      if (mounted) setState(() => error = '$e');
    });
  }

  void _save() {
    final s = state;
    if (s == null) return;
    SharedPreferences.getInstance().then((p) => p.setString(kChordsKey, jsonEncode(s.toJson())));
  }

  void _panic() {
    if (!mounted) return;
    setState(() {
      hearTimer?.cancel();
      down.clear();
      keysDown.clear();
      player.panic();
    });
  }

  void _selectVoicing(Voicing v) {
    vsel = v.id;
    name.text = v.name;
  }

  void _setTab(ChordsTab t) {
    if (t == tab) return;
    _panic();
    setState(() => tab = t);
    focus.requestFocus(); // the keyboard back from the name field
  }

  // ---- pads ----

  void _padDown(int i) => setState(() {
        if (tab == ChordsTab.pads) {
          // choosing a pad sounds it for as long as it is held, whatever latch says
          sel = i;
          final s = state!;
          hearTimer?.cancel();
          ledger.start(('pad', i), s.padNotes(i), s.velocity, strum: s.strum, channel: widget.channel);
        } else {
          player.press(i);
        }
      });

  void _padUp(int i) => setState(() {
        if (tab == ChordsTab.pads) {
          ledger.stop(('pad', i));
        } else {
          player.release(i);
        }
      });

  // A pad lets go when the last finger (or key) on it does.
  bool _stillHeld(int i) => down.containsValue(i) || keysDown.contains(_padKeys[i]);

  void _pointerDown(PointerDownEvent e, double u) {
    final c = (e.localPosition.dx / (175 * u)).floor(), r = (e.localPosition.dy / (padH + 20 * u)).floor();
    if (r < 0 || r > 1 || c < 0 || c > 3) return;
    final inPad = e.localPosition.dx - c * 175 * u <= 155 * u && e.localPosition.dy - r * (padH + 20 * u) <= padH;
    if (!inPad) return; // the gap between two pads
    down[e.pointer] = r * 4 + c;
    _padDown(r * 4 + c);
  }

  void _pointerUp(int pointer) {
    final i = down.remove(pointer);
    if (i != null && !_stillHeld(i)) _padUp(i);
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    final i = _padKeys.indexOf(e.physicalKey);
    if (i < 0 || state == null || tab == ChordsTab.voice) return KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isMetaPressed || HardwareKeyboard.instance.isControlPressed) {
      return KeyEventResult.ignored;
    }
    if (e is KeyDownEvent && keysDown.add(e.physicalKey)) _padDown(i);
    if (e is KeyUpEvent && keysDown.remove(e.physicalKey) && !_stillHeld(i)) _padUp(i);
    return KeyEventResult.handled;
  }

  // ---- edits ----

  /// A change is heard: [notes] for half a second.
  void _hear(List<int> notes) {
    hearTimer?.cancel();
    ledger.start('hear', notes, state!.velocity, strum: state!.strum, channel: widget.channel);
    hearTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) setState(() => ledger.stop('hear'));
    });
  }

  void _editPad(void Function(ChordPad p) f) => setState(() {
        f(state!.pads[sel]);
        _save();
        _hear(state!.padNotes(sel));
      });

  void _hold(bool on) => setState(() {
        hearTimer?.cancel();
        if (on) {
          ledger.start('hear', state!.voicing(vsel).notes(), state!.velocity,
              strum: state!.strum, channel: widget.channel);
        } else {
          ledger.stop('hear');
        }
      });

  // ---- drawing ----

  @override
  Widget build(BuildContext context) {
    final s = state;
    return Focus(
      focusNode: focus,
      autofocus: true,
      onKeyEvent: _key,
      child: LayoutBuilder(builder: (context, box) {
        if (s == null) return const SizedBox.expand();
        // the play view fits the height (its pads are played, so it does not scroll); the other two may scroll
        final u = math.max(0.2, math.min(math.min(box.maxWidth / 800, (box.maxHeight - _tabsH - 44) / 750), 0.8));
        final spare = math.max(0.0, box.maxHeight - _tabsH - 44 - 750 * u);
        padH = tab == ChordsTab.play ? math.min(180 * u + spare / 2, 340 * u) : 180 * u;
        final hint = switch (tab) {
          ChordsTab.play => widget.keysHint ? 'keys 1 to 8 play the pads  ·  channel ${widget.channel + 1}' : '',
          ChordsTab.pads => 'tap a pad, then give it a root and a voicing',
          ChordsTab.voice => 'each square is a note above or below the root. hold the bars to hear it.',
        };
        return Column(children: [
          _tabs(u),
          Expanded(
            child: SingleChildScrollView(
              physics: tab == ChordsTab.play ? const NeverScrollableScrollPhysics() : null,
              child: Center(
                child: SizedBox(
                  width: 680 * u,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (tab != ChordsTab.voice) ...[SizedBox(height: 60 * u), _grid(s, u)],
                    switch (tab) {
                      ChordsTab.play => _playView(s, u),
                      ChordsTab.pads => _padsView(s, u),
                      ChordsTab.voice => _voiceView(s, u),
                    },
                    Padding(
                      padding: EdgeInsets.only(top: 40 * u, bottom: 12),
                      child: Text(error ?? hint,
                          style: TextStyle(color: error != null ? salmonHue.base : cGrey, fontSize: 13)),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ]);
      }),
    );
  }

  static const _tabsH = 44.0;

  Widget _tabs(double u) => SizedBox(
        height: _tabsH,
        width: 680 * u,
        child: Row(children: [
          for (final t in ChordsTab.values)
            Clickable(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _setTab(t),
                child: Container(
                  height: _tabsH,
                  padding: const EdgeInsets.only(right: 22),
                  alignment: Alignment.centerLeft,
                  child: _underlined(t.name, t == tab, cAc, TextStyle(color: t == tab ? cN : cGrey, fontSize: 16)),
                ),
              ),
            ),
          const Spacer(),
          // lit while anything sounds (a latched pad too)
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(shape: BoxShape.circle, color: ledger.active ? cAc : cN.withValues(alpha: 0.18)),
          ),
        ]),
      );

  Widget _underlined(String text, bool on, Color line, TextStyle style) => Container(
        padding: const EdgeInsets.only(bottom: 4),
        decoration:
            BoxDecoration(border: Border(bottom: BorderSide(color: on ? line : const Color(0x00000000), width: 2))),
        child: Text(text, style: style.copyWith(height: 1.1)),
      );

  Widget _grid(ChordState s, double u) => SizedBox(
        width: 680 * u,
        height: 2 * padH + 20 * u,
        child: Listener(
          key: const ValueKey('chords'),
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) => _pointerDown(e, u),
          onPointerUp: (e) => _pointerUp(e.pointer),
          onPointerCancel: (e) => _pointerUp(e.pointer),
          child: Stack(clipBehavior: Clip.none, children: [
            for (var i = 0; i < s.pads.length; i++)
              Positioned(
                left: (i % 4) * 175 * u,
                top: (i ~/ 4) * (padH + 20 * u),
                width: 155 * u,
                height: padH,
                child: _pad(s, i, u),
              ),
          ]),
        ),
      );

  Widget _pad(ChordState s, int i, double u) {
    final p = s.pads[i], v = s.voicing(p.v), hue = _hueOf(v);
    final on = ledger.isHeld(('pad', i)), editing = tab == ChordsTab.pads;
    final line = math.max(1.5, 3 * u);
    return Opacity(
      opacity: editing && i != sel ? 0.4 : 1,
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned.fill(child: Container(color: on ? hue.drag : hue.base)),
        Positioned(
          left: 16 * u,
          top: 14 * u,
          child: Text(kRootNames[p.root], style: TextStyle(color: cBg, fontSize: 48 * u, height: 1)),
        ),
        Positioned(
          left: 16 * u,
          bottom: 16 * u,
          child: Text(v.name, style: TextStyle(color: cBg, fontSize: 30 * u, height: 1), softWrap: false),
        ),
        // the voicing's shape: a tick a note, the higher the note the higher the tick
        for (final o in v.iv)
          Positioned(
            right: 16 * u,
            top: (16 + (kIvMax - o) / (kIvMax - kIvMin) * 105) * u,
            width: 36 * u,
            height: line,
            child: Container(color: cBg),
          ),
        if (editing && i == sel)
          Positioned(left: 0, right: 0, bottom: -14 * u, height: line, child: Container(color: hue.base)),
      ]),
    );
  }

  Widget _playView(ChordState s, double u) => Padding(
        padding: EdgeInsets.only(top: 60 * u),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _FillTile(
              key: const ValueKey('vel'),
              label: 'vel',
              value: s.vel,
              reset: 80,
              u: u,
              onChanged: (v) => setState(() => s.vel = v),
              onDone: _save),
          SizedBox(width: 30 * u),
          _FillTile(
              key: const ValueKey('strum'),
              label: 'strum',
              value: s.strum,
              reset: 0,
              u: u,
              onChanged: (v) => setState(() => s.strum = v),
              onDone: _save),
          SizedBox(width: 30 * u),
          _stepper('oct', s.oct > 0 ? '+${s.oct}' : '${s.oct}', salmonHue, u, (d) {
            _panic(); // the pads move: nothing may keep sounding where they were
            setState(() => s.oct = (s.oct + d).clamp(kChordOctaves.$1, kChordOctaves.$2));
            _save();
          }),
          SizedBox(width: 30 * u),
          _toggle('latch', s.latch, u, () {
            _panic();
            setState(() => s.latch = !s.latch);
            _save();
          }),
        ]),
      );

  Widget _stepper(String label, String value, _Hue hue, double u, void Function(int d) step) {
    Widget tri(int d) => Clickable(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => step(d),
            child: SizedBox(
              width: 52 * u,
              height: 160 * u,
              child: Center(child: CustomPaint(size: Size(28 * u, 36 * u), painter: _Triangle(hue.base, d < 0))),
            ),
          ),
        );
    return SizedBox(
      width: 180 * u,
      height: 245 * u,
      child: Stack(children: [
        Positioned(
          left: 0,
          right: 0,
          top: 76 * u,
          child: Text(value, textAlign: TextAlign.center, style: TextStyle(color: cN, fontSize: 48 * u, height: 1)),
        ),
        Positioned(left: 0, top: 20 * u, child: tri(-1)),
        Positioned(right: 0, top: 20 * u, child: tri(1)),
        Positioned(left: 0, right: 0, top: 166 * u, child: _label(label, u)),
      ]),
    );
  }

  Widget _label(String text, double u, {TextAlign align = TextAlign.center}) =>
      Text(text, textAlign: align, style: TextStyle(color: cN, fontSize: 40 * u, height: 1));

  Widget _toggle(String label, bool on, double u, VoidCallback onTap) => Clickable(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: 110 * u,
            height: 245 * u,
            child: Stack(children: [
              Positioned(
                left: 35 * u,
                top: 80 * u,
                width: 40 * u,
                height: 40 * u,
                child: Container(
                  decoration: BoxDecoration(
                      color: on ? salmonHue.base : null,
                      border: Border.all(color: salmonHue.base, width: math.max(1.5, 3 * u))),
                ),
              ),
              Positioned(left: 0, right: 0, top: 166 * u, child: _label(label, u)),
            ]),
          ),
        ),
      );

  /// One of a set (a root, a voicing): underlined in [hue] when it is the one.
  Widget _option(String text, bool on, _Hue hue, double u, VoidCallback onTap, {double? width}) => Clickable(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: width,
            height: 70 * u,
            child: Align(
              widthFactor: width == null ? 1 : null, // as wide as its word, so a list of them runs along the line
              child: _underlined(text.isEmpty ? '?' : text, on, hue.base,
                  TextStyle(color: on ? hue.base : cN.withValues(alpha: 0.45), fontSize: 40 * u)),
            ),
          ),
        ),
      );

  Widget _voicingList(ChordState s, String selected, double u, void Function(Voicing v) pick, {Widget? last}) => Wrap(
        spacing: 40 * u,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final v in s.voicings) _option(v.name, v.id == selected, _hueOf(v), u, () => pick(v)),
          if (last != null) last,
        ],
      );

  Widget _padsView(ChordState s, double u) {
    final p = s.pads[sel], hue = _hueOf(s.voicing(p.v));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(height: 50 * u),
      Center(
        child: SizedBox(
          width: 601 * u, // six to a row, with room for the rounding
          child: Wrap(children: [
            for (var r = 0; r < 12; r++)
              _option(kRootNames[r], r == p.root, hue, u, () => _editPad((p) => p.root = r), width: 100 * u),
          ]),
        ),
      ),
      SizedBox(height: 14 * u),
      SizedBox(width: 680 * u, child: _label('root', u)),
      SizedBox(height: 60 * u),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _stepper('oct', '${p.oct}', hue, u,
            (d) => _editPad((p) => p.oct = (p.oct + d).clamp(kPadOctaves.$1, kPadOctaves.$2))),
        SizedBox(width: 30 * u),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _voicingList(s, s.voicing(p.v).id, u, (v) => _editPad((p) => p.v = v.id)),
            SizedBox(height: 20 * u),
            _label('voicing', u, align: TextAlign.left),
          ]),
        ),
      ]),
    ]);
  }

  Widget _glyph(double u, {required bool cross, required VoidCallback onTap, Key? key}) => Clickable(
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: 60 * u,
            height: 70 * u,
            child: Center(
              child: Transform.rotate(
                angle: cross ? math.pi / 4 : 0,
                child: CustomPaint(size: Size(24 * u, 24 * u), painter: _Plus(cN.withValues(alpha: 0.55), u)),
              ),
            ),
          ),
        ),
      );

  Widget _voiceView(ChordState s, double u) {
    final v = s.voicing(vsel), hue = _hueOf(v), hearing = ledger.isHeld('hear');
    final line = math.max(1.5, 3 * u);
    final pcs = {for (final o in v.iv) o % 12};
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(height: 50 * u),
      _voicingList(
          s,
          v.id,
          u,
          (x) => setState(() {
                _selectVoicing(x);
                _hear(x.notes());
              }),
          last: _glyph(u,
              key: const ValueKey('add voicing'),
              cross: false,
              onTap: () => setState(() {
                    _selectVoicing(s.add());
                    _save();
                  }))),
      SizedBox(height: 40 * u),
      Row(children: [
        Expanded(
          child: TextField(
            key: const ValueKey('voicing name'),
            controller: name,
            inputFormatters: [
              LengthLimitingTextInputFormatter(kVoicingNameMax),
              TextInputFormatter.withFunction((_, n) => n.copyWith(text: n.text.toLowerCase())),
            ],
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.none,
            cursorColor: cAc,
            style: TextStyle(color: hue.base, fontSize: 48 * u, height: 1.2),
            decoration: const InputDecoration(border: InputBorder.none, isDense: true, contentPadding: EdgeInsets.zero),
            onChanged: (t) => setState(() {
              v.name = t;
              _save();
            }),
            onSubmitted: (_) => focus.requestFocus(),
          ),
        ),
        if (s.voicings.length > 1)
          _glyph(u,
              key: const ValueKey('delete voicing'),
              cross: true,
              onTap: () => setState(() {
                    s.delete(v.id);
                    _selectVoicing(s.voicings.first);
                    _save();
                  })),
      ]),
      SizedBox(height: 6 * u),
      _label('name', u, align: TextAlign.left),
      SizedBox(height: 30 * u),
      // the voicing along a line of pitch, the root marked under it: held, it sounds
      Clickable(
        child: Listener(
          key: const ValueKey('hear'),
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => _hold(true),
          onPointerUp: (_) => _hold(false),
          onPointerCancel: (_) => _hold(false),
          child: SizedBox(
            width: 680 * u,
            height: 200 * u,
            child: Stack(children: [
              Positioned(
                  left: 0, right: 0, top: 140 * u, height: line, child: Container(color: cN.withValues(alpha: 0.25))),
              Positioned(
                  left: -kIvMin / (kIvMax - kIvMin) * 672 * u,
                  top: 140 * u,
                  width: 8 * u,
                  height: 30 * u,
                  child: Container(color: cN)),
              for (final o in v.iv)
                Positioned(
                    left: (o - kIvMin) / (kIvMax - kIvMin) * 672 * u,
                    top: 40 * u,
                    width: 8 * u,
                    height: 100 * u,
                    child: Container(color: hearing ? hue.drag : hue.base)),
              Positioned(right: 0, top: 158 * u, child: _label('hear', u)),
            ]),
          ),
        ),
      ),
      SizedBox(height: 30 * u),
      // octaves above and below the root down the side, the scale's degrees along the bottom
      for (final oc in const [1, 0, -1])
        Row(children: [
          SizedBox(
            width: 80 * u,
            child: Text(oc > 0 ? '+$oc' : '$oc', style: TextStyle(color: cN.withValues(alpha: 0.45), fontSize: 30 * u)),
          ),
          for (var d = 0; d < 12; d++) _cell(v, oc * 12 + d, hue, u),
        ]),
      Row(children: [
        SizedBox(width: 80 * u),
        for (var d = 0; d < 12; d++)
          SizedBox(
            width: 50 * u,
            child: Text(kDegreeNames[d],
                textAlign: TextAlign.center,
                style: TextStyle(color: cN.withValues(alpha: pcs.contains(d) ? 1 : 0.45), fontSize: 30 * u)),
          ),
      ]),
    ]);
  }

  Widget _cell(Voicing v, int offset, _Hue hue, double u) {
    final on = v.iv.contains(offset);
    return Clickable(
      child: GestureDetector(
        key: ValueKey('cell $offset'),
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() {
          v.toggle(offset);
          _save();
          _hear(v.notes());
        }),
        child: SizedBox(
          width: 50 * u,
          height: 60 * u,
          child: Center(
            child: Container(
              width: 40 * u,
              height: 40 * u,
              decoration: BoxDecoration(
                  color: on ? hue.base : null,
                  border:
                      Border.all(color: on ? hue.base : hue.base.withValues(alpha: 0.3), width: math.max(1.5, 3 * u))),
            ),
          ),
        ),
      ),
    );
  }
}

/// A value 0..100 as a tile that fills from the bottom; a drag up or down changes it (the tile's height is the
/// whole range), a double tap sets [reset].
class _FillTile extends StatefulWidget {
  final String label;
  final int value, reset;
  final double u;
  final ValueChanged<int> onChanged;
  final VoidCallback onDone; // the drag ended: the moment to save
  const _FillTile(
      {super.key,
      required this.label,
      required this.value,
      required this.reset,
      required this.u,
      required this.onChanged,
      required this.onDone});

  @override
  State<_FillTile> createState() => _FillTileState();
}

class _FillTileState extends State<_FillTile> {
  double? y0;
  int v0 = 0;

  Widget _face(Color text, Color? fill) {
    final u = widget.u;
    return Container(
      color: fill,
      child: Stack(children: [
        Positioned(
          left: 0,
          right: 0,
          top: 55 * u,
          child: Text('${widget.value}',
              textAlign: TextAlign.center, style: TextStyle(color: text, fontSize: 48 * u, height: 1)),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 166 * u,
          child: Text(widget.label,
              textAlign: TextAlign.center, style: TextStyle(color: text, fontSize: 40 * u, height: 1)),
        ),
      ]),
    );
  }

  void _end() {
    if (y0 == null) return;
    setState(() => y0 = null);
    widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.u, h = 220 * u;
    final filled = math.max(math.max(1.5, 3 * u), widget.value / 100 * h); // a line is left at 0
    return GestureDetector(
      onDoubleTap: () {
        widget.onChanged(widget.reset);
        widget.onDone();
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => setState(() {
          y0 = e.position.dy;
          v0 = widget.value;
        }),
        onPointerMove: (e) {
          if (y0 == null) return;
          final v = (v0 + (y0! - e.position.dy) / h * 100).round().clamp(0, 100);
          if (v != widget.value) widget.onChanged(v);
        },
        onPointerUp: (_) => _end(),
        onPointerCancel: (_) => _end(),
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeUpDown,
          child: SizedBox(
            width: 140 * u,
            height: h,
            child: Stack(children: [
              Positioned.fill(child: _face(cN, null)),
              Positioned.fill(
                child: ClipRect(
                  clipper: _Bottom(filled),
                  child: _face(cBg, y0 != null ? salmonHue.drag : salmonHue.base),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Bottom extends CustomClipper<Rect> {
  final double height;
  _Bottom(this.height);

  @override
  Rect getClip(Size size) => Rect.fromLTRB(0, size.height - height, size.width, size.height);

  @override
  bool shouldReclip(_Bottom old) => old.height != height;
}

class _Triangle extends CustomPainter {
  final Color color;
  final bool left;
  _Triangle(this.color, this.left);

  @override
  void paint(Canvas canvas, Size size) {
    final tip = left ? 0.0 : size.width, back = left ? size.width : 0.0;
    canvas.drawPath(
        Path()
          ..moveTo(back, 0)
          ..lineTo(tip, size.height / 2)
          ..lineTo(back, size.height)
          ..close(),
        Paint()..color = color);
  }

  @override
  bool shouldRepaint(_Triangle old) => old.color != color || old.left != left;
}

class _Plus extends CustomPainter {
  final Color color;
  final double u;
  _Plus(this.color, this.u);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = math.max(1.5, 3 * u);
    canvas.drawLine(Offset(0, size.height / 2), Offset(size.width, size.height / 2), p);
    canvas.drawLine(Offset(size.width / 2, 0), Offset(size.width / 2, size.height), p);
  }

  @override
  bool shouldRepaint(_Plus old) => old.color != color || old.u != u;
}
