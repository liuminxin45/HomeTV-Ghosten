import 'package:flutter/widgets.dart';

import 'library.dart';
import 'voice_player.dart';

/// A fresh snapshot is taken from the focused route, never from an offstage tab.
/// These fields are local to the TV. There is no serialization of a target.
class VoiceTarget {
  const VoiceTarget({
    this.work,
    this.player,
    this.title,
    this.episodeIndex,
    this.synopsis,
    this.progress,
    this.items = const [],
    this.allowed = true,
    this.onVoice,
    this.video,
    this.music,
    this.onVoiceEnd,
  });
  final Work? work;
  final VoicePlayer? player;
  final String? title, synopsis, progress;
  final int? episodeIndex;
  final List<Work> items;
  final bool allowed;
  final VoidCallback? onVoice;
  final bool Function(String)? video;
  final bool Function(String)? music;
  final ValueChanged<bool>? onVoiceEnd;
}

class VoiceSurface extends InheritedWidget {
  const VoiceSurface({super.key, required this.capture, required super.child});
  final VoiceTarget Function() capture;
  @override
  bool updateShouldNotify(VoiceSurface oldWidget) => false;
}
