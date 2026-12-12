// Chord pads on the phone (docs/app.md "Chords"): the shared view over the bar the keys and pads have.
import 'package:flutter/material.dart';

import 'package:airmidi/mobile/surface_bar.dart';
import 'package:airmidi/shared/link/link.dart';
import 'package:airmidi/shared/synth/state.dart';
import 'package:airmidi/shared/ui/chords_view.dart';
import 'package:airmidi/shared/ui/theme.dart';

class ChordsPage extends StatelessWidget {
  final MidiLink? link;
  final SynthState? synth;
  final VoidCallback? onSurface;
  const ChordsPage({super.key, this.link, this.synth, this.onSurface});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: cBg,
        body: SafeArea(
          child: Column(children: [
            Expanded(child: ChordsView(link: link)),
            surfaceBar(context, 'chords', link: link, synth: synth, onSurface: onSurface),
          ]),
        ),
      );
}
