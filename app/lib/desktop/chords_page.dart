// Chord pads on the desktop (docs/desktop.md): the shared view on the play page's link and channel; the digit row
// plays the pads.
import 'package:flutter/material.dart';

import 'package:airmidi/shared/link/link.dart';
import 'package:airmidi/shared/ui/chords_view.dart';
import 'package:airmidi/shared/ui/theme.dart';

class ChordsPage extends StatelessWidget {
  final MidiLink link;
  final int channel; // 0-based, the play page's
  const ChordsPage({super.key, required this.link, this.channel = 0});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar:
            AppBar(title: Text('${link.label} · chords', style: const TextStyle(fontSize: 16)), backgroundColor: cBg),
        body: ChordsView(link: link, channel: channel, keysHint: true),
      );
}
