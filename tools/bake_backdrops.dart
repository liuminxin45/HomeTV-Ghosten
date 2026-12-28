// flutter test --no-pub --flavor living tools/bake_backdrops.dart
// Draw exactly the living room hero's crop and two masks once at build time.
// This avoids compositing the masks on every vsync when focus changes.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Export static layers for the public movie shelves', (tester) async {
    // This export runs under flutter test and must never load household data.
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    await tester.runAsync(() async {
      const width = 1440;
      const height = 590;
      const bounds = Rect.fromLTWH(0, 0, 1440, 590);
      final folder = await Directory('build/baked').create(recursive: true);
      final cinema = jsonDecode(await rootBundle.loadString('assets/living/cinema.json')) as Map<String, dynamic>;
      final assets = {
        for (final film in lib.films) film.image,
        for (final film in (cinema['titles'] as List).cast<Map<String, dynamic>>()) film['poster'] as String,
      };
      for (final asset in assets) {
        final id = asset.split('/').last.split('.').first;
        if (const bool.fromEnvironment('MISSING_ONLY') && File('assets/living/hero-$id.webp').existsSync()) continue;
        final data = await rootBundle.load(asset);
        final codec = await ui.instantiateImageCodec(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
        final frame = await codec.getNextFrame();
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        paintImage(
          canvas: canvas,
          rect: bounds,
          image: frame.image,
          fit: BoxFit.cover,
          alignment: const Alignment(.43, -.2),
          filterQuality: FilterQuality.high,
        );
        for (final mask in const [
          LinearGradient(
            colors: [Color(0xff090b10), Color(0xd8090b10), Color(0x89090b10), Color(0x00090b10)],
            stops: [0, .2, .43, .69],
          ),
          LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xd9090b10), Color(0x00090b10), Color(0x00090b10), Color(0xff090b10)],
            stops: [0, .3, .59, 1],
          ),
        ]) {
          canvas.drawRect(bounds, Paint()..shader = mask.createShader(bounds));
        }
        final picture = recorder.endRecording();
        final layer = await picture.toImage(width, height);
        final png = await layer.toByteData(format: ui.ImageByteFormat.png);
        final path = '${folder.path}/$id.png';
        await File(path).writeAsBytes(png!.buffer.asUint8List());
        final result = await Process.run('ffmpeg', [
          '-nostdin',
          '-loglevel',
          'error',
          '-y',
          '-i',
          path,
          '-c:v',
          'libwebp',
          '-quality',
          '92',
          'assets/living/hero-$id.webp',
        ]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        layer.dispose();
        picture.dispose();
        frame.image.dispose();
        codec.dispose();
      }
    });
    lib.dispose();
  });
}
