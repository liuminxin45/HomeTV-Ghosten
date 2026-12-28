import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:video_player/player.dart';

import 'cinema_format.dart';
import 'cinema_plan.dart';
import 'cinema_quality.dart';
import 'episode_inventory.dart';
import 'vod_library.dart';
import 'voice_command.dart';

/// A single opening of the voice overlay owns one suspension. No native URL,
/// identifier, or playback history is passed to the remote voice service.
abstract interface class VoicePlayer {
  Future<void> suspend();
  Future<String> execute(VoiceCommand command);
  void release({required bool restore});
}

/// Owned by the cinema route, not a particular rendition or episode. A
/// listener on the route also catches expiry while no decoder is attached.
final class PlaybackSleep extends ChangeNotifier {
  Timer? _timer;

  void schedule(Duration delay) {
    cancel();
    _timer = Timer(delay, () {
      _timer = null;
      notifyListeners();
    });
  }

  bool cancel() {
    if (_timer == null) return false;
    _timer!.cancel();
    _timer = null;
    return true;
  }

  @override
  void dispose() {
    cancel();
    super.dispose();
  }
}

/// Local selection in the immutable projection used for this playback.
/// Always return the original slot, never an ordinal in ranked candidates.
final class VoiceCinema {
  const VoiceCinema(this.title, this.episode, this.route, this.quality, this.selectRoute, {this.manual = false});
  final bool manual;
  final VodTitle title;
  final int episode, route;
  final CinemaQuality quality;
  final void Function(int index, bool paused) selectRoute;
  VodEpisode get current => title.episodes[episode];

  int? episodeFor(VoiceCommand command) {
    if (!title.series) return null;
    final from = EpisodeInventory.numberOf(current.name);
    final next = command.action == VoiceAction.next;
    final season = !next && command.season > 0 ? command.season : from?.season;
    final number = next ? (from?.number ?? 0) + 1 : command.episode;
    if (season == null || number < 1) return null;
    int? match;
    for (final (i, item) in title.episodes.indexed) {
      if (EpisodeInventory.numberOf(item.name) != (season: season, number: number)) continue;
      if (match != null || episodeEdition(current, route) != episodeEdition(item, item.route)) return null;
      match = i;
    }
    return match;
  }

  int? alternate({required bool higher, required int playingResolution}) {
    final edition = episodeEdition(current, route);
    final source = current.routes[route];
    final baseline = playingResolution > 0 ? playingResolution : videoResolution(source.name);
    if (higher && baseline == 0) return null;
    for (final i in quality.order(current)) {
      final option = current.routes[i];
      if (option.url == source.url ||
          episodeEdition(current, i) != edition ||
          quality.incompatible(current, option) ||
          higher && videoResolution(option.name) <= baseline) {
        continue;
      }
      return i;
    }
    return null;
  }
}

/// Only compare explicit resolution evidence. Native Media3 names can contain
/// cropped cinema dimensions, e.g. 3840 × 1608 instead of a standard 16:9 pair.
int videoResolution(String text) {
  final dimensions = RegExp(r'\b(\d{3,4})\s*[×xX]\s*(\d{3,4})\b').firstMatch(text);
  if (dimensions != null) {
    final width = int.parse(dimensions[1]!);
    final height = int.parse(dimensions[2]!);
    if (width >= 480 && width >= height && width <= height * 3) return width;
  }
  return switch (resolutionLabel(text)) {
    '8K' => 7680,
    '4K' => 3840,
    '2K' => 2560,
    '1080P' => 1920,
    '720P' => 1280,
    '480P' => 854,
    '360P' => 640,
    _ => 0,
  };
}

int trackResolution(MediaTrack track) => videoResolution('${track.name ?? ''} ${track.label ?? ''}');
