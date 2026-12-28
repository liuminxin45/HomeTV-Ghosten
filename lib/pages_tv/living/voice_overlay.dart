import 'package:flutter/material.dart';

import 'art.dart';
import 'library.dart';
import 'motion.dart';
import 'voice_session.dart';

String voiceProgress(LivingLibrary lib, Work work) {
  final ep = work.current;
  final part = (work.online?.series ?? false) && ep != null ? '${ep.name}  ·  ' : '';
  if (lib.watched(work, work.online?.last ?? 0)) return '$part已看完';
  final time = lib.position(work);
  if (time <= Duration.zero) return '还没有观看记录';
  final sec = (time.inSeconds % 60).toString().padLeft(2, '0');
  return '$part已看到 ${time.inMinutes}:$sec';
}

List<Work> voicePeers(LivingLibrary lib, Work current) {
  if (lib.kids || current.privatePath != null || current.isMusic) return const [];
  final cast = current.castNames.toSet();
  final director = current.info['director']?.trim() ?? '';
  final separator = RegExp(r'[,，、/／|；;\s]+');
  Set<String> tags(Work w) =>
      [w.genre, w.info['genres'], w.info['tags']]
          .whereType<String>()
          .expand((s) => s.split(separator))
          .where((s) => s.length > 1 && !const {'剧集', '电影', '影片', '电视剧', '其他', '视频'}.contains(s))
          .take(10)
          .toSet();
  final genres = tags(current);
  final scored = <({Work item, int weight, int order})>[];
  for (final (index, w) in lib.shelfWorks.indexed) {
    if (w.id == current.id ||
        w.privatePath != null ||
        w.isMusic ||
        lib.hidden(w) ||
        w.displayTitle == current.displayTitle) {
      continue;
    }
    final weight =
        (director.isNotEmpty && director == w.info['director']?.trim() ? 6 : 0) +
        (cast.isNotEmpty && w.castNames.any(cast.contains) ? 4 : 0) +
        (genres.isEmpty ? 0 : tags(w).intersection(genres).length);
    if (weight > 0) scored.add((item: w, weight: weight, order: index));
  }
  scored.sort((a, b) => a.weight == b.weight ? a.order.compareTo(b.order) : b.weight.compareTo(a.weight));
  final seen = <String>{};
  return scored.map((e) => e.item).where((w) => seen.add(w.displayTitle)).take(4).toList();
}

/// The covered screen remains mounted. Only the strip subscribes to PCM / text.
class VoiceOverlay extends StatelessWidget {
  const VoiceOverlay({
    super.key,
    required this.mic,
    required this.heading,
    required this.message,
    required this.items,
    required this.cursor,
    required this.itemBuilder,
    this.choices,
  });
  final VoiceSession? mic;
  final Widget? choices;
  final String heading, message;
  final List<Work> items;
  final int cursor;
  final Widget Function(int) itemBuilder;
  @override
  Widget build(BuildContext context) {
    // A late search batch can shrink the list while the mic is open.
    final selected = items.isEmpty ? 0 : cursor.clamp(0, items.length - 1);
    final first = (selected ~/ 4) * 4;
    final large = MediaQuery.textScalerOf(context).scale(19) > 20;
    final expanded = items.isNotEmpty || choices != null;
    final hasText = message.isNotEmpty || heading.isNotEmpty;
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Keep the upper part of the scene visible, but isolate text
          // from bright underlying buttons, art and the episode rail.
          if (expanded)
            const RepaintBoundary(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x08060910), Color(0x73060910), Color(0xed080910), Color(0xff090a11)],
                    stops: [0, .26, .49, .64],
                  ),
                ),
              ),
            ),
          if (expanded || hasText)
            Positioned(
              left: 60,
              right: 60,
              bottom:
                  mic == null
                      ? 65
                      : large
                      ? 170
                      : 148,
              top: 18,
              child: RepaintBoundary(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: TvGlass(
                      tint: expanded ? Colors.transparent : const Color(0xeb15171f),
                      radius: expanded ? 0 : 24,
                      padding: expanded ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (choices == null && heading.isNotEmpty && heading != message)
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 705),
                              child: Text(
                                heading,
                                style: type(21, bold: true),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          if (choices == null && message.isNotEmpty)
                            Padding(
                              padding: EdgeInsets.only(top: heading.isNotEmpty && heading != message ? 10 : 0),
                              child: SizedBox(
                                width: expanded ? 690 : null,
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 690),
                                  child: Text(
                                    message,
                                    style: type(17, color: const Color(0xffe5e6eb)),
                                    maxLines: items.isEmpty ? 5 : 3,
                                    textAlign: TextAlign.center,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ),
                          if (choices case final options?)
                            SizedBox(
                              height: 358,
                              width: 594,
                              child: TvGlass(
                                tint: const Color(0xd9141925),
                                padding: const EdgeInsets.all(18),
                                child: options,
                              ),
                            ),
                          if (choices == null && items.isNotEmpty) ...[
                            const SizedBox(height: 14),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                for (var i = first; i < first + 4 && i < items.length; i++)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 11),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        itemBuilder(i),
                                        if (items.length > 1)
                                          Text(
                                            '第 ${i + 1} 个',
                                            style: type(
                                              13,
                                              bold: selected == i,
                                              color: i == selected ? Colors.white : muted,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (mic == null && items.isNotEmpty && choices == null)
            Positioned(
              bottom: 24,
              left: 0,
              right: 0,
              child: Text(
                items.length == 1 ? '按确定播放' : '左右选片 · 确定播放',
                style: type(13, color: muted),
                textAlign: TextAlign.center,
              ),
            ),
          if (mic case final session?)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              height: large ? 174 : 154,
              child: VoiceStrip(
                voice: session,
                selectable: choices == null && items.isNotEmpty,
                multiple: items.length > 1,
              ),
            ),
        ],
      ),
    );
  }
}
