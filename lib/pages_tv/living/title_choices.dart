import 'package:flutter/material.dart';

import 'agent_search.dart';
import 'art.dart';
import 'motion.dart';

/// Shares the results column with the poster grid. No modal route or new
/// focus scope is installed while the paired computer looks up a title.
class TitleChoices extends StatelessWidget {
  const TitleChoices({super.key, required this.items, required this.selected, required this.choose, this.purpose});
  final String? purpose;

  final List<TitleHint> items;
  final int selected;
  final ValueChanged<TitleHint> choose;

  Widget _row(int i) {
    final item = items[i];
    final lit = selected == i;
    final kind = item.series ? '剧集' : '电影';
    return Semantics(
      button: true,
      focused: lit,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => choose(item),
        child: TvLift(
          focused: lit,
          radius: 12,
          scale: 1.016,
          rim: false,
          shadow: false,
          child: Container(
            height: 42,
            margin: const EdgeInsets.only(top: 4),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration:
                lit
                    ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(12)))
                    : TvGlass.surface(radius: 12, tint: const Color(0x2a52607a)),
            child: Row(
              children: [
                if (item.key.isNotEmpty) ...[
                  SizedBox(width: 22, child: Text('${i + 1}', style: type(14, color: lit ? ink : muted))),
                  if (item.poster.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: SizedBox(
                          width: 22,
                          height: 33,
                          child: Image.network(
                            item.poster,
                            fit: BoxFit.cover,
                            cacheWidth: 66,
                            errorBuilder: (_, _, _) => const SizedBox.shrink(),
                          ),
                        ),
                      ),
                    ),
                ],
                Expanded(
                  child: Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type(17, bold: true, color: lit ? ink : Colors.white),
                  ),
                ),
                const SizedBox(width: 12),
                Text('$kind · ${item.year}', style: type(14, color: lit ? ink : muted)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = items[selected];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(purpose == null ? '查找片名' : '保存到夸克', style: type(21, bold: true)),
            Text(purpose ?? (item.key.isEmpty ? 'AI 建议 · 选中后搜索' : '说序号或按确定搜索'), style: type(13, color: muted)),
          ],
        ),
        const SizedBox(height: 10),
        for (int i = 0; i < items.length; i++) _row(i),
        const SizedBox(height: 12),
        if (item.summary.isNotEmpty)
          Text(item.summary, maxLines: 2, overflow: TextOverflow.ellipsis, style: type(14, color: muted)),
      ],
    );
  }
}
