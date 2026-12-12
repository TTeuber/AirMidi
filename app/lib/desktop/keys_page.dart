// The desktop's play page (docs/desktop.md D2, "play view"): the computer keyboard and the mouse on a piano, pads,
// bend and mod wheel along the bottom, and above them the synth's controls (a box's MIDI-CI device, sections side by
// side), so a sound can be changed while it plays. Without a synth (a MIDI port) the piano and pads take the page.
// The logic is in shared/play/keys.dart; this page draws it and forwards keys and clicks. The strips are a button
// away (one mouse pointer plays one strip at a time), and so are the chord pads (desktop/chords_page.dart).
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:airmidi/desktop/chords_page.dart';
import 'package:airmidi/shared/link/link.dart';
import 'package:airmidi/shared/play/keys.dart';
import 'package:airmidi/shared/synth/state.dart';
import 'package:airmidi/shared/ui/strips_page.dart';
import 'package:airmidi/shared/ui/synth_page.dart';

class KeysPage extends StatefulWidget {
  final MidiLink link;
  final SynthState? synth; // the box's MIDI-CI device; null without a box
  final bool closeLink; // the page was handed a link of its own (a box's): it closes it
  const KeysPage({super.key, required this.link, this.synth, this.closeLink = false});

  @override
  State<KeysPage> createState() => _KeysPageState();
}

class _KeysPageState extends State<KeysPage> {
  final keys = Keys();
  final pads = Pads();
  final focus = FocusNode();
  late final AppLifecycleListener life;
  double bend = 0, mod = 0;
  bool bendDirty = false, modDirty = false;
  Timer? wheelTimer;
  String? error;
  (int, int)? padDown; // the pad the mouse holds

  @override
  void initState() {
    super.initState();
    // a key let go while another window has the keyboard never comes back here: end everything when we lose it
    life = AppLifecycleListener(onInactive: _allOff, onHide: _allOff);
  }

  @override
  void dispose() {
    _send(keys.allOff());
    if (widget.closeLink) widget.link.close().catchError((_) {});
    wheelTimer?.cancel();
    life.dispose();
    focus.dispose();
    super.dispose();
  }

  void _allOff() => setState(() => _send(keys.allOff()));

  void _send(List<List<int>> msgs) {
    if (msgs.isEmpty) return;
    widget.link.send(msgs).catchError((e) {
      if (mounted) setState(() => error = '$e');
    });
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    final k = e.physicalKey;
    final ours = kKeyNotes.containsKey(k) ||
        const [
          PhysicalKeyboardKey.keyZ,
          PhysicalKeyboardKey.keyX,
          PhysicalKeyboardKey.keyC,
          PhysicalKeyboardKey.keyV,
          PhysicalKeyboardKey.tab,
        ].contains(k);
    if (!ours) return KeyEventResult.ignored;
    if (e is KeyDownEvent) setState(() => _send(keys.keyDown(k)));
    if (e is KeyUpEvent) setState(() => _send(keys.keyUp(k)));
    return KeyEventResult.handled; // repeats too, and Tab does not move the focus
  }

  // Bend and mod wheel: a drag moves them many times a frame; the newest value goes out every 8 ms.
  void _wheel({double? b, double? m}) {
    setState(() {
      if (b != null) {
        bend = b;
        bendDirty = true;
      }
      if (m != null) {
        mod = m;
        modDirty = true;
      }
    });
    wheelTimer ??= Timer(const Duration(milliseconds: 8), () {
      wheelTimer = null;
      _send([
        if (bendDirty) bendAt(keys.channel, bend),
        if (modDirty) [0xB0 | keys.channel, 1, (mod * 127).round()],
      ]);
      bendDirty = modDirty = false;
    });
  }

  static const _deckH = 190.0; // the piano, wheels and pads under the synth's controls

  @override
  Widget build(BuildContext context) {
    final synth = widget.synth;
    return Focus(
      focusNode: focus,
      autofocus: true,
      onKeyEvent: _key,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.link.label, style: const TextStyle(fontSize: 16)),
          backgroundColor: cBg,
          actions: [
            if (synth != null) ...synthActions(synth),
            TextButton(
              onPressed: () {
                _allOff();
                Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => ChordsPage(link: widget.link, channel: keys.channel)));
              },
              child: const Text('chords'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => StripsPage(link: widget.link, synth: synth))),
              child: const Text('strips'),
            ),
          ],
        ),
        body: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => focus.requestFocus(), // a click anywhere gives the keyboard back to the piano
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (synth != null) ...[
              Expanded(
                child: SynthControls(
                    synth: synth, link: widget.link, column: 340, padding: const EdgeInsets.fromLTRB(14, 10, 14, 14)),
              ),
              Container(height: 1, color: cGrey.withValues(alpha: 0.4)),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _controls(),
                if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFAB6D6C), fontSize: 12)),
                const SizedBox(height: 6),
                if (synth != null) SizedBox(height: _deckH, child: _deck()),
              ]),
            ),
            if (synth == null)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                  child: LayoutBuilder(
                      builder: (context, box) => Align(
                          alignment: Alignment.topLeft,
                          child: SizedBox(height: math.min(box.maxHeight, 300), child: _deck()))),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  // bend and mod, the piano, the pads (square, as tall as the deck)
  Widget _deck() => LayoutBuilder(
      builder: (context, box) => Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _wheelStrip('bend', bend, -1, 1, (v) => _wheel(b: v), springs: true),
            const SizedBox(width: 10),
            _wheelStrip('mod', mod, 0, 1, (v) => _wheel(m: v)),
            const SizedBox(width: 14),
            Expanded(child: _piano()),
            const SizedBox(width: 20),
            SizedBox(width: (box.maxHeight * 1.5).clamp(0.0, box.maxWidth * 0.35), child: _pads()),
          ]));

  Widget _controls() {
    Widget step(String label, String value, VoidCallback down, VoidCallback up) => Padding(
          padding: const EdgeInsets.only(right: 22),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: const TextStyle(color: cGrey, fontSize: 13)),
            IconButton(onPressed: down, icon: const Icon(Icons.remove, size: 16), color: cAc),
            SizedBox(width: 44, child: Center(child: Text(value, style: const TextStyle(color: cN, fontSize: 15)))),
            IconButton(onPressed: up, icon: const Icon(Icons.add, size: 16), color: cAc),
          ]),
        );
    void change(void Function() f) => setState(() {
          _send(keys.allOff()); // a note started on the old channel would never end
          f();
        });
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
      step('octave', noteName(keys.base), () => setState(() => keys.octave = (keys.octave - 1).clamp(-1, 8)),
          () => setState(() => keys.octave = (keys.octave + 1).clamp(-1, 8))),
      step('velocity', '${keys.velocity}', () => setState(() => keys.velocity = (keys.velocity - 20).clamp(1, 127)),
          () => setState(() => keys.velocity = (keys.velocity + 20).clamp(1, 127))),
      step('channel', '${keys.channel + 1}', () => change(() => keys.channel = (keys.channel - 1) % 16),
          () => change(() => keys.channel = (keys.channel + 1) % 16)),
      step('pads ch', '${pads.channel + 1}', () => change(() => pads.channel = (pads.channel - 1) % 16),
          () => change(() => pads.channel = (pads.channel + 1) % 16)),
      SizedBox(width: 70, child: Text(keys.sustain ? 'sustain' : '', style: const TextStyle(color: cAc, fontSize: 13))),
      const Text('A W S E D ... \' play  ·  Z X octave  ·  C V velocity  ·  Tab sustain',
          style: TextStyle(color: cGrey, fontSize: 12)),
    ]);
  }

  // Two octaves and the top c from the home row's c; the mouse plays one note at a time and slides across.
  Widget _piano() => LayoutBuilder(builder: (context, box) {
        final lo = keys.base;
        final geo = PianoGeometry(lo, lo + 24, box.maxWidth, box.maxHeight);
        void at(Offset p) {
          final n = geo.noteAt(p.dx, p.dy);
          if (n != null && keys.held['mouse']?.$1 != n) setState(() => _send(keys.noteOn('mouse', n)));
        }

        return Listener(
          onPointerDown: (e) => at(e.localPosition),
          onPointerMove: (e) => at(e.localPosition),
          onPointerUp: (_) => setState(() => _send(keys.noteOff('mouse'))),
          onPointerCancel: (_) => setState(() => _send(keys.noteOff('mouse'))),
          child: CustomPaint(size: Size(box.maxWidth, box.maxHeight), painter: _PianoPainter(geo, keys.sounding)),
        );
      });

  Widget _wheelStrip(String label, double v, double lo, double hi, ValueChanged<double> set, {bool springs = false}) =>
      SizedBox(
        width: 44,
        child: Column(children: [
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              double valueAt(double y) => (hi - (y / box.maxHeight).clamp(0.0, 1.0) * (hi - lo));
              final f = (v - lo) / (hi - lo);
              return Listener(
                onPointerDown: (e) => set(valueAt(e.localPosition.dy)),
                onPointerMove: (e) => set(valueAt(e.localPosition.dy)),
                onPointerUp: (_) => springs ? set(0) : null,
                child: Stack(children: [
                  Container(color: stripHues[1].base.withValues(alpha: 0.15)),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: (1 - f) * box.maxHeight - 3,
                    child: Container(height: 6, color: stripHues[1].drag),
                  ),
                ]),
              );
            }),
          ),
          const SizedBox(height: 4),
          Text(label, style: const TextStyle(color: cGrey, fontSize: 11)),
        ]),
      );

  Widget _pads() => LayoutBuilder(builder: (context, box) {
        const gap = 6.0;
        final ph = (box.maxHeight - 3 * gap) / 4;
        final pw = ((box.maxWidth - 3 * gap) / 4).clamp(20.0, ph * 1.6);
        return Align(
          alignment: Alignment.topLeft,
          child: Column(children: [
            for (var r = 0; r < 4; r++)
              Padding(
                padding: EdgeInsets.only(bottom: r < 3 ? gap : 0),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  for (var c = 0; c < 4; c++)
                    Padding(padding: EdgeInsets.only(right: c < 3 ? gap : 0), child: _pad(r, c, pw, ph)),
                ]),
              ),
          ]),
        );
      });

  Widget _pad(int r, int c, double w, double h) {
    final note = pads.note(r, c), on = padDown == (r, c);
    final hue = stripHues[(r + c) % 3];
    final style = TextStyle(color: on ? cBg : cN, fontSize: 11);
    return Listener(
      onPointerDown: (e) => setState(() {
        padDown = (r, c);
        _send(keys.noteOn(('pad', r, c), note, vel: Pads.velocityAt(e.localPosition.dy / h), ch: pads.channel));
      }),
      onPointerUp: (_) => setState(() {
        padDown = null;
        _send(keys.noteOff(('pad', r, c)));
      }),
      child: Container(
        width: w,
        height: h,
        color: on ? hue.drag : hue.base.withValues(alpha: 0.35),
        alignment: Alignment.bottomLeft,
        padding: const EdgeInsets.all(5),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(Pads.drum(note), style: style, maxLines: 1, overflow: TextOverflow.clip, softWrap: false),
          Text(noteName(note), style: style.copyWith(color: style.color!.withValues(alpha: 0.6))),
        ]),
      ),
    );
  }
}

class _PianoPainter extends CustomPainter {
  final PianoGeometry g;
  final Set<int> on;
  _PianoPainter(this.g, this.on);

  @override
  void paint(Canvas canvas, Size size) {
    void label(int n, Rect r, Color c) {
      final semis = n - g.lo;
      final t = semis >= 0 && semis < kKeyLabels.length ? kKeyLabels[semis] : '';
      final name = n % 12 == 0 ? noteName(n) : '';
      final tp = TextPainter(
        text: TextSpan(text: [t, name].where((s) => s.isNotEmpty).join('\n'), style: TextStyle(color: c, fontSize: 11)),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout(minWidth: r.width, maxWidth: r.width);
      tp.paint(canvas, Offset(r.left, r.bottom - tp.height - 6));
    }

    for (final n in g.whites) {
      final r = g.rect(n).deflate(1);
      canvas.drawRect(r, Paint()..color = on.contains(n) ? cAc : const Color(0xFFB9C2C7));
      label(n, r, cBg);
    }
    for (var n = g.lo; n <= g.hi; n++) {
      if (!isBlack(n)) continue;
      final r = g.blackRect(n);
      canvas.drawRect(r, Paint()..color = on.contains(n) ? cAc : const Color(0xFF1C2329));
      label(n, r, on.contains(n) ? cBg : cN);
    }
  }

  @override
  bool shouldRepaint(_PianoPainter old) => true;
}
