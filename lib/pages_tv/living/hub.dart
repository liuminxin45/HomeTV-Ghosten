import 'package:flutter/material.dart';

import 'art.dart';
import 'motion.dart';
import 'row_window.dart';
import 'tv_icons.dart';

const livingVersion = String.fromEnvironment('BUILD_VERSION', defaultValue: '3.3.0');

const settingItems = [
  (TvIcons.motion_photos_off_outlined, '减少动态效果', '减少焦点缩放、画面过渡和音乐动效。'),
  (TvIcons.system_update_alt_rounded, '系统与更新', '在更新助手中检查并安装新版本。'),
  (TvIcons.people_alt_outlined, '家庭成员', '切换成员、管理观看记录或进入儿童模式。'),
  (TvIcons.info_outline_rounded, '关于与资源许可', '查看播放器版本和内容来源。'),
  (TvIcons.folder_open_rounded, '管理片库', '添加夸克账号，管理片库访问权限。'),
  (TvIcons.travel_explore_rounded, '联网搜索', '输入时只查本机。按「搜索」或说出找片指令后，才会向已启用的搜索站提交关键词和公开片单匹配的片名。'),
  (TvIcons.auto_awesome_outlined, '个性化推荐', '根据当前成员的观看和收藏记录在电视上推荐影片。关闭后只显示精选内容。'),
  (TvIcons.movie_filter_outlined, '展示示例影片', '有私人片库时，在首页和影视库同时显示内置影片。关闭后仍保留示例的收藏和观看记录。'),
  (TvIcons.tune_rounded, '大字显示', '放大界面文字，适合在较远的位置观看。'),
  (TvIcons.live_tv_rounded, '显示直播入口', '在侧栏显示直播。隐藏入口不会删除频道。'),
  (TvIcons.mic_rounded, '语音与隐私', '长按菜单键开始说话，按返回结束。查看麦克风和联网说明。'),
];

class LivingSettings extends StatelessWidget {
  const LivingSettings({
    super.key,
    required this.index,
    required this.active,
    required this.motion,
    required this.onOpen,
    required this.kids,
    this.network = true,
    this.personalized = true,
    this.showSamples = false,
    this.largeText = false,
    this.showLive = true,
  });
  final bool active, motion, kids, network, personalized, showSamples, largeText, showLive;
  final int index;
  final ValueChanged<int> onOpen;

  Widget _setting(int i) {
    final item = settingItems[i];
    final focused = active && index == i;
    final color = focused ? ink : Colors.white;
    final bool? enabled = switch (i) {
      0 => !motion,
      5 => network,
      6 => personalized,
      7 => showSamples,
      8 => largeText,
      9 => showLive,
      _ => null,
    };
    return Semantics(
      focused: focused,
      button: true,
      toggled: enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onOpen(i),
        child: TvLift(
          motion: motion,
          focused: focused,
          rim: false,
          scale: 1.023,
          radius: 17,
          child: Container(
            height: 43,
            padding: const EdgeInsets.symmetric(horizontal: 17),
            decoration: BoxDecoration(
              color:
                  focused
                      ? Colors.white
                      : index == i
                      ? Colors.white12
                      : Colors.transparent,
              borderRadius: BorderRadius.circular(17),
            ),
            child: Row(
              children: [
                Icon(item.$1, size: 20, color: color),
                const SizedBox(width: 14),
                Expanded(child: Text(item.$2, style: type(16, bold: focused, color: color))),
                if (enabled != null)
                  Text(enabled ? '已开启' : '已关闭', style: type(14, color: focused ? ink : muted))
                else
                  Icon(
                    i == 1 && kids ? TvIcons.lock_outline : TvIcons.chevron_right_rounded,
                    size: 18,
                    color: focused ? ink : muted,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = settingItems[index];
    return Stack(
      fit: StackFit.expand,
      children: [
        const RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(center: Alignment(.55, -.4), radius: 1.25, colors: [Color(0xff232831), ink]),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(48, 56, 48, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('设置', style: type(23, bold: true)),
              const SizedBox(height: 20),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 400,
                      child: TvGlass(
                        tint: const Color(0x54181d26),
                        padding: const EdgeInsets.all(8),
                        child: RowWindow(
                          first: (index - 6).clamp(0, settingItems.length - 8),
                          total: kids ? 4 : settingItems.length,
                          visible: kids ? 4 : 8,
                          stride: 46,
                          spacing: 3,
                          bleed: 7,
                          motion: motion,
                          rowBuilder: _setting,
                        ),
                      ),
                    ),
                    const SizedBox(width: 76),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 36, bottom: 24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (index == 3) ...[
                              Text('Ghosten 客厅版  $livingVersion', style: type(21, bold: true)),
                              const SizedBox(height: 12),
                            ],
                            Text(
                              kids && index == 1 ? '退出儿童模式后可打开更新助手。' : item.$3,
                              style: type(16, color: const Color(0xffd7dbe4)).copyWith(height: 1.55),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
