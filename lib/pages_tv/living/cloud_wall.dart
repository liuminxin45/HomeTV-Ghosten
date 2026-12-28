import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'art.dart';
import 'cloud_catalog.dart';
import 'cloud_dav.dart';
import 'cloud_library.dart';
import 'motion.dart';
import 'row_window.dart';
import 'tv_icons.dart';

/// Short-lived, account-scoped artwork. No third-party URL lookups, disk
/// cache, or use of Flutter's process-wide image cache for private posters.
class CloudArtStore {
  CloudArtStore(this.transport);
  final CloudTransport transport;
  final _cache = <String, Uint8List>{};
  // Keep decompression bounded on 32-bit TVs. A queued tile that has already
  // scrolled off screen skips the download entirely.
  final _lanes = [Future<void>.value(), Future<void>.value()];
  int _lane = 0;
  int _size = 0;
  bool _closed = false;

  void dispose() {
    _closed = true;
    _cache.clear();
    transport.close();
  }

  Future<Uint8List?> _fetch(String path, int limit) async {
    final client = transport;
    if (_closed || client is! WebDav) return null;
    final hit = _cache.remove(path);
    if (hit != null) {
      _cache[path] = hit;
      return hit;
    }
    try {
      final bytes = await client.sidecar(path, limit);
      if (_closed) return null;
      if (!_cache.containsKey(path)) {
        _cache[path] = bytes;
        _size += bytes.length;
      }
      while (_size > 6 * 1024 * 1024 || _cache.length > 40) {
        _size -= _cache.remove(_cache.keys.first)!.length;
      }
      return bytes;
    } on Exception {
      return null;
    }
  }

  Future<CloudInfo> info(String path) async {
    final bytes = await _fetch(path, 128 * 1024);
    return bytes == null ? const CloudInfo() : CloudInfo.parse(bytes);
  }

  Future<ui.Image?> image(String path, bool Function() visible) {
    final index = _lane++ % _lanes.length;
    final result = _lanes[index].then<ui.Image?>((_) async {
      if (_closed || !visible()) return null;
      return _decode(path, visible);
    });
    _lanes[index] = result.then<void>((_) {});
    return result;
  }

  Future<ui.Image?> _decode(String path, bool Function() visible) async {
    final bytes = await _fetch(path, 2 * 1024 * 1024);
    if (bytes == null || !visible()) return null;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (_closed || descriptor.width * descriptor.height > 24000000) return null;
      final scale = math.min(1.0, math.min(300 / descriptor.width, 460 / descriptor.height));
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      return (await codec.getNextFrame()).image;
    } on Exception {
      return null;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }
}

class _Cover extends StatefulWidget {
  const _Cover(this.title, this.art);
  final CloudTitle title;
  final CloudArtStore art;
  @override
  State<_Cover> createState() => _CoverState();
}

class _CoverState extends State<_Cover> {
  ui.Image? _image;
  Timer? _delay;

  @override
  void initState() {
    super.initState();
    _request();
  }

  @override
  void didUpdateWidget(_Cover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.title == oldWidget.title && widget.art == oldWidget.art) return;
    _release();
    _request();
  }

  void _request() {
    final title = widget.title;
    final path = title.cover;
    if (path == null) return;
    final art = widget.art;
    bool visible() => mounted && widget.title == title && widget.art == art;
    // Suppress requests for rows only crossed during a fast scroll.
    _delay = Timer(const Duration(milliseconds: 180), () async {
      final image = await art.image(path, visible);
      if (image == null) return;
      if (visible()) {
        setState(() {
          _image?.dispose();
          _image = image;
        });
      } else {
        image.dispose();
      }
    });
  }

  void _release() {
    _delay?.cancel();
    _image?.dispose();
    _image = null;
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  static const _colors = [
    Color(0xff35746c),
    Color(0xff855045),
    Color(0xff4b6d89),
    Color(0xff62558a),
    Color(0xff866742),
  ];
  @override
  Widget build(BuildContext context) {
    if (_image != null) return RawImage(image: _image, fit: BoxFit.cover);
    final title = widget.title;
    final color = _colors[title.name.hashCode % _colors.length];
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [color, const Color(0xff121721)],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            right: -12,
            bottom: -18,
            child: Icon(
              title.series ? TvIcons.tv_rounded : TvIcons.theaters_outlined,
              color: Colors.white10,
              size: 103,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title.category, style: type(11, color: Colors.white70, spacing: 2)),
                const Spacer(),
                Text(
                  title.name,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: type(18, bold: true).copyWith(fontFamily: 'LivingSerif'),
                ),
                const Spacer(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class CloudWall extends StatelessWidget {
  const CloudWall({
    super.key,
    required this.library,
    required this.art,
    required this.items,
    required this.selected,
    required this.focused,
    required this.open,
  });
  static const columns = 5;
  final CloudLibrary library;
  final CloudArtStore art;
  final List<CloudEntry> items;
  final int selected;
  final bool focused;
  final ValueChanged<int> open;

  Widget _card(int index) {
    final file = items[index];
    final active = focused && index == selected;
    final title = library.catalog.byPath[file.path]!;
    final progress = library.position(file);
    return Semantics(
      focused: active,
      button: true,
      label: title.name,
      child: GestureDetector(
        onTap: () => open(index),
        child: TvTween(
          value: active ? 1 : 0,
          duration: const Duration(milliseconds: 138),
          builder: (_, t, child) => Transform.scale(scale: 1 + t * .035, child: child),
          child: RepaintBoundary(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(10)),
                    foregroundDecoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: active ? Colors.white : Colors.white10, width: active ? 2.5 : 1),
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _Cover(title, art),
                        if (progress > Duration.zero || title.series)
                          Positioned(
                            bottom: 7,
                            left: 8,
                            child: DecoratedBox(
                              decoration: TvGlass.surface(radius: 10, tint: const Color(0xb3080b11)),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                                child: Text(
                                  progress > Duration.zero
                                      ? progress.toString().split('.').first
                                      : '${title.parts.length} 集',
                                  style: type(11, bold: true),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  title.name,
                  style: type(14, bold: active, color: active ? Colors.white : muted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Center(
    child: RowWindow(
      first: selected ~/ columns,
      total: (items.length + columns - 1) ~/ columns,
      visible: 2,
      stride: 191,
      spacing: 14,
      bleed: 6,
      rowBuilder:
          (row) => Row(
            children: [
              for (var column = 0; column < columns; column++) ...[
                if (column > 0) const SizedBox(width: 14),
                Expanded(
                  child:
                      row * columns + column < items.length ? _card(row * columns + column) : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
    ),
  );
}

class CloudDetails extends StatefulWidget {
  const CloudDetails({super.key, required this.title, required this.file, required this.art, required this.subtitles});
  final CloudTitle title;
  final CloudEntry file;
  final CloudArtStore art;
  final bool subtitles;
  @override
  State<CloudDetails> createState() => _CloudDetailsState();
}

class _CloudDetailsState extends State<CloudDetails> {
  Future<CloudInfo>? _info;
  @override
  void initState() {
    super.initState();
    final path = widget.title.nfo;
    if (path != null) _info = widget.art.info(path);
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    return FutureBuilder<CloudInfo>(
      future: _info,
      builder: (_, snapshot) {
        final data = snapshot.data ?? const CloudInfo();
        final badges = [
          title.summary,
          if (data.year.isNotEmpty) data.year,
          if (data.rating.isNotEmpty) '评分 ${data.rating}',
          if (widget.subtitles) '同名字幕',
        ];
        final label = title.series ? title.parts.firstWhere((e) => e.file.path == widget.file.path).label : '';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 115,
              height: 151,
              child: ClipRRect(borderRadius: BorderRadius.circular(9), child: _Cover(title, widget.art)),
            ),
            const SizedBox(height: 16),
            Text(
              data.title.isEmpty ? title.name : data.title,
              style: type(23, bold: true),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            Text(badges.join('   '), style: type(14, color: muted), maxLines: 2, overflow: TextOverflow.ellipsis),
            if (label.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 7), child: Text(label, style: type(15))),
            if (data.plot.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  data.plot,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: type(14, color: muted).copyWith(height: 1.4),
                ),
              ),
          ],
        );
      },
    );
  }
}
