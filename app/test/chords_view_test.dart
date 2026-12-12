// The chord pads on screen: pads under fingers, latch, the two editing views, and what is saved.
import 'dart:convert';

import 'package:airmidi/mobile/chords_page.dart';
import 'package:airmidi/mobile/play_page.dart';
import 'package:airmidi/shared/play/chords.dart';
import 'package:airmidi/shared/ui/chords_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'touch_keys_test.dart' show FakeLink, notes;

void main() {
  late FakeLink link;

  Future<void> open(WidgetTester t, {Widget? page}) async {
    t.view.physicalSize = const Size(400, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    link = FakeLink();
    await t.pumpWidget(MaterialApp(home: page ?? ChordsPage(link: link)));
    await t.pumpAndSettle();
    link.sent.clear(); // the MPE zone off
  }

  /// The middle of pad [i].
  Offset pad(WidgetTester t, int i) {
    final g = t.getRect(find.byKey(const ValueKey('chords')));
    final u = g.width / 680;
    return g.topLeft + Offset((i % 4) * 175 * u + 77 * u, (i ~/ 4) * (g.height / 2 + 10 * u) + 40 * u);
  }

  Future<ChordState> saved() async =>
      ChordState.fromJson(jsonDecode((await SharedPreferences.getInstance()).getString(kChordsKey)!));

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a finger a pad: two chords at once, a shared note ends with the last', (t) async {
    await open(t);
    final a = await t.startGesture(pad(t, 0)); // c maj7: 48 55 59 64
    final b = await t.startGesture(pad(t, 2)); // e min7: 52 59 62 67
    await t.pump();
    await a.up();
    await t.pump();
    await b.up();
    await t.pump();
    expect(notes(link), [
      'on 48', 'on 55', 'on 59', 'on 64', 'on 52', 'on 59', 'on 62', 'on 67', //
      'off 48', 'off 55', 'off 64', 'off 52', 'off 59', 'off 62', 'off 67',
    ]);
    expect(link.sent.first, [0x90, 48, 102]); // velocity 80 of 100, channel 1
  });

  testWidgets('latch holds a pad; the octave of all pads ends it and moves the next chord', (t) async {
    await open(t);
    await t.tap(find.text('latch'));
    await t.pump();
    await t.tapAt(pad(t, 0));
    await t.pump();
    expect(notes(link), ['on 48', 'on 55', 'on 59', 'on 64']);
    link.sent.clear();
    final oct = t.getRect(find.text('oct'));
    await t.tapAt(Offset(oct.right - 10, oct.top - 40)); // the stepper's right triangle, over the label's end
    await t.pump();
    expect(find.text('+1'), findsOneWidget);
    expect(notes(link), ['off 48', 'off 55', 'off 59', 'off 64']);
    link.sent.clear();
    await t.tapAt(pad(t, 0));
    await t.pump();
    expect(notes(link), ['on 60', 'on 67', 'on 71', 'on 76']);
    await t.tap(find.text('pads')); // leaving the view ends a latched chord
    await t.pump();
    expect(notes(link).sublist(4), ['off 60', 'off 67', 'off 71', 'off 76']);
    await t.pump(const Duration(seconds: 1));
    final s = await saved();
    expect((s.latch, s.oct), (true, 1));
  });

  testWidgets('strum spreads the chord; velocity by dragging its tile', (t) async {
    await open(t);
    final strum = t.getRect(find.byKey(const ValueKey('strum')));
    await t.dragFrom(strum.center, Offset(0, -strum.height / 2)); // half the tile: 50, 30 ms a note
    final vel = t.getRect(find.byKey(const ValueKey('vel')));
    await t.dragFrom(vel.center, Offset(0, -strum.height));
    await t.pump();
    final g = await t.startGesture(pad(t, 0));
    await t.pump();
    expect(link.sent, [
      [0x90, 48, 127]
    ]);
    await t.pump(const Duration(milliseconds: 65));
    expect(notes(link), ['on 48', 'on 55', 'on 59']);
    await g.up();
    await t.pump(const Duration(seconds: 1));
    expect(notes(link), ['on 48', 'on 55', 'on 59', 'off 48', 'off 55', 'off 59']);
    final s = await saved();
    expect((s.strum, s.vel), (50, 100));
  });

  testWidgets('pads view: a pad gets another root and voicing, heard for a moment', (t) async {
    await open(t);
    await t.tap(find.text('pads'));
    await t.pump();
    await t.tapAt(pad(t, 1)); // d min7
    await t.pump();
    link.sent.clear();
    await t.tap(find.text('a#'));
    await t.pump();
    expect(notes(link), ['on 58', 'on 65', 'on 68', 'on 73']); // a# min7
    await t.pump(const Duration(milliseconds: 600));
    expect(notes(link).sublist(4), ['off 58', 'off 65', 'off 68', 'off 73']);
    await t.tap(find.text('sus2').last); // the list under the pads (the first is pad 8's name)
    await t.pump(const Duration(milliseconds: 600));
    final s = await saved();
    expect((s.pads[1].root, s.voicing(s.pads[1].v).name), (10, 'sus2'));
  });

  testWidgets('voice view: notes toggled, a voicing added, named and deleted', (t) async {
    await open(t);
    await t.tap(find.text('voice'));
    await t.pump();
    link.sent.clear();
    await t.tap(find.byKey(const ValueKey('cell 4'))); // maj7 gets a third next to the root
    await t.pump();
    expect(notes(link), ['on 48', 'on 52', 'on 55', 'on 59', 'on 64']);
    await t.pump(const Duration(milliseconds: 600));
    link.sent.clear();
    final g = await t.startGesture(t.getCenter(find.byKey(const ValueKey('hear'))));
    await t.pump(const Duration(seconds: 2)); // held: it sounds until let go
    expect(notes(link).length, 5);
    await g.up();
    await t.pump();
    expect(notes(link).length, 10);
    await t.tap(find.byKey(const ValueKey('add voicing')));
    await t.pump();
    await t.enterText(find.byKey(const ValueKey('voicing name')), 'Fifth And More');
    await t.pump();
    var s = await saved();
    expect([
      s.voicings.length,
      s.voicings.last.name,
      s.voicings.last.iv
    ], [
      9,
      'fifth a',
      [0, 7]
    ]);
    expect(s.voicings.first.iv, [0, 4, 7, 11, 16]);
    await t.tap(find.byKey(const ValueKey('delete voicing')));
    await t.pump();
    s = await saved();
    expect(s.voicings.length, 8);
  });

  testWidgets('the phone lists chords with the other surfaces', (t) async {
    await open(t, page: const PlayPage());
    await t.tap(find.text('strips'));
    await t.pumpAndSettle();
    await t.tap(find.text('chords'));
    await t.pumpAndSettle();
    expect(find.byType(ChordsView), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });

  testWidgets('a computer: the digit row plays the pads', (t) async {
    await open(t,
        page: Builder(builder: (context) => Scaffold(body: ChordsView(link: link = FakeLink(), keysHint: true))));
    link.sent.clear();
    await t.sendKeyDownEvent(LogicalKeyboardKey.digit5, physicalKey: PhysicalKeyboardKey.digit5);
    await t.pump();
    expect(notes(link), ['on 55', 'on 65', 'on 71', 'on 74']); // g dom7
    await t.sendKeyUpEvent(LogicalKeyboardKey.digit5, physicalKey: PhysicalKeyboardKey.digit5);
    await t.pump();
    expect(notes(link).length, 8);
  });
}
