import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

typedef _Data = Map<String, dynamic>;

/// The manifest contains public source URLs, never account IDs or watch state.
/// Resolve by exact URL so an older saved title cannot inherit a recycled slot.
abstract final class WeeklyArt {
  static const atlas = AssetImage('assets/living/weekly-atlas.webp');
  static final Map<String, String> _assets = {};
  static final Map<String, int> _slots = {};
  static final Map<String, File> _covers = {};
  static Future<List<_Data>>? _pack;
  static String? asset(String url) => _assets[url];
  static File? cached(String url) => _covers[url];
  static bool ready(String url) =>
      url.startsWith('assets/living/') || _assets.containsKey(url) || _covers.containsKey(url);
  static int? slot(String url) => _slots[url];
  static Future<List<Map<String, dynamic>>> load() => _pack ??= _load();

  static Future<List<_Data>> _load() async {
    final bytes = await rootBundle.load('assets/living/weekly.json');
    final raw = Uint8List.sublistView(bytes);
    final doc = const bool.fromEnvironment('FLUTTER_TEST') ? _decode(raw) : await compute(_decode, raw);
    final rows = (doc['items'] as List).cast<_Data>();
    final art = (doc['art'] as Map).cast<String, String>();
    if (doc['v'] != 1 || rows.length > 720 || rows.isEmpty || art.length > 1440) throw const FormatException();
    final valid = RegExp(r'^week-[a-f0-9]{24}\.webp$');
    if (art.values.any((path) => !valid.hasMatch(path))) throw const FormatException();
    for (final (i, row) in rows.indexed) {
      final poster = row['poster'];
      if (poster is String && art.containsKey(poster)) _slots[poster] = i;
    }
    _assets.addAll(art.map((k, v) => MapEntry(k, 'assets/living/$v')));
    return rows;
  }

  static _Data _decode(Uint8List bytes) => jsonDecode(utf8.decode(bytes)) as _Data;

  /// Warm only validated public feed covers, never search results or household images.
  /// The private app cache holds at most two generations of 100 covers, 40 MiB in total.
  static const _max = 1500 * 1024;
  static final _name = RegExp(r'^[a-f0-9]{64}\.cover$');
  static final _allowed = RegExp(
    r'^https://(?:image\.tmdb\.org|static\.tvmaze\.com|(?:p\d*|p\.ssl|hao\d+)\.qhimg\.com|pic\d+\.iqiyipic\.com|puui\.qpic\.cn|[a-z\d]+\.mgtv\.com)/[a-zA-Z0-9_./-]{4,320}$',
  );
  static bool eligible(String u) => _allowed.hasMatch(u) && !u.contains('..');
  static String _key(String u) => '${sha256.convert(utf8.encode(u))}.cover';
  static Directory get _dir => Directory('${Directory.systemTemp.path}/explore-public-v1');
  static bool _busy = false;
  static Future<void> warm(Iterable<String> urls, bool Function() active) async {
    if (_busy || !Platform.isAndroid || !active()) return;
    _busy = true;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final dir = await _dir.create(recursive: true);
      final files = <String, File>{};
      await for (final file in dir.list(followLinks: false)) {
        final name = file.uri.pathSegments.last;
        if (file is File && _name.hasMatch(name)) files[name] = file;
      }
      if (!active()) return;
      final targets = {
        for (final url in urls.where(eligible).take(100))
          if (asset(url) == null) _key(url): url,
      };
      _covers.removeWhere((k, v) => !files.containsKey(v.uri.pathSegments.last));
      final queue = <String>[];
      for (final entry in targets.entries) {
        final file = files[entry.key];
        if (file == null) {
          queue.add(entry.value);
        } else {
          _covers[entry.value] = file;
        }
      }
      Future<void> worker() async {
        while (active() && queue.isNotEmpty) {
          final url = queue.removeAt(0);
          final dst = File('${dir.path}/${_key(url)}');
          try {
            final uri = Uri.parse(
              url.replaceFirst('https://image.tmdb.org/t/p/w500/', 'https://image.tmdb.org/t/p/w342/'),
            );
            final request = await client.getUrl(uri).timeout(const Duration(seconds: 5));
            request.followRedirects = false;
            final response = await request.close().timeout(const Duration(seconds: 6));
            if (response.statusCode != 200 ||
                response.contentLength > _max ||
                !(response.headers.contentType?.mimeType.startsWith('image/') ?? false)) {
              await response.listen(null).cancel();
              continue;
            }
            final bytes = BytesBuilder(copy: false);
            await for (final part in response.timeout(const Duration(seconds: 5))) {
              if (!active() || bytes.length + part.length > _max) throw const FormatException();
              bytes.add(part);
            }
            final data = bytes.takeBytes();
            if (!active() || data.length < 1024) continue;
            final buffer = await ui.ImmutableBuffer.fromUint8List(data);
            try {
              final info = await ui.ImageDescriptor.encoded(buffer);
              try {
                if (info.width < 140 || info.width >= info.height || info.width * info.height > 10000000) continue;
                final codec = await info.instantiateCodec(targetWidth: 48);
                try {
                  (await codec.getNextFrame()).image.dispose();
                } finally {
                  codec.dispose();
                }
              } finally {
                info.dispose();
              }
            } finally {
              buffer.dispose();
            }
            if (!active()) return;
            final tmp = File('${dst.path}.part');
            await tmp.writeAsBytes(data, flush: true);
            await tmp.rename(dst.path);
            _covers[url] = dst;
            files[_key(url)] = dst;
          } on Object {
            // Failed entries are not admitted and can be retried on the next sync.
          }
        }
      }

      await Future.wait([worker(), worker()]);
      if (!active()) return;
      var bytes = 0, count = 0;
      for (final name in [...targets.keys, ...files.keys.where((k) => !targets.containsKey(k))]) {
        final file = files[name];
        if (file == null) continue;
        final size = await file.length();
        if (bytes + size <= 40 * 1024 * 1024 && count < 200) {
          bytes += size;
          count++;
        } else {
          _covers.removeWhere((_, v) => v.path == file.path);
          await file.delete();
        }
      }
    } on FileSystemException {
      // An unavailable scratch directory must never hold up local viewing.
    } finally {
      client.close(force: true);
      _busy = false;
    }
  }
}

/// Use an already decoded (48 × 72) area of the common atlas until the exact
/// matching high-resolution cover is ready. No network, timers or text flash.
class CoverPreview extends StatefulWidget {
  const CoverPreview(this.slot, this.fallback, {super.key});
  final int slot;
  final Widget fallback;
  @override
  State<CoverPreview> createState() => _PreviewState();
}

class _PreviewState extends State<CoverPreview> {
  ImageStream? _stream;
  ImageInfo? _info;
  late final _listener = ImageStreamListener((info, sync) {
    if (!mounted) {
      info.dispose();
      return;
    }
    _info?.dispose();
    if (sync) {
      _info = info;
    } else {
      setState(() => _info = info);
    }
  }, onError: (_, _) {});
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final stream = WeeklyArt.atlas.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = stream..addListener(_listener);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _info?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _info == null
          ? widget.fallback
          : CustomPaint(painter: _TilePainter(_info!.image, widget.slot), child: const SizedBox.expand());
}

class _TilePainter extends CustomPainter {
  _TilePainter(this.image, this.slot);
  final ui.Image image;
  final int slot;
  @override
  void paint(Canvas canvas, Size size) {
    final source = Rect.fromLTWH(slot % 30 * 48.0, slot ~/ 30 * 72.0, 48, 72);
    canvas.drawImageRect(image, source, Offset.zero & size, Paint()..filterQuality = FilterQuality.low);
  }

  @override
  bool shouldRepaint(_TilePainter old) => image != old.image || slot != old.slot;
}
