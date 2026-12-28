import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'main_living.dart' show LivingApp, loadLivingFonts;
import 'pages_tv/living/lab_input.dart';
import 'pages_tv/living/library.dart';

class _Offline extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => throw const SocketException('Lab offline');
}

/// Isolated entry point. Never call the production main, connect an agent,
/// register a platform player or fetch the signed-in user's preferences.
Future<LivingLibrary> labLibrary() async {
  // This is a test harness even when AOT compiled. Never register the native
  // preferences plugin, including when running in the bundled :lab process.
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({});
  final library = LivingLibrary(await SharedPreferences.getInstance());
  if (library.networkSearch) await library.toggleNetwork();
  return library;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = _Offline();
  final library = await labLibrary();
  await loadLivingFonts();
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSizeBytes = 20 * 1024 * 1024;
  cache.maximumSize = 48;
  final boundary = GlobalKey();
  const channel = MethodChannel('living/lab');
  var failed = false;
  FlutterError.onError = (_) => failed = true;
  channel.setMethodCallHandler((call) async {
    if (failed) return false;
    if (call.method == 'key' && call.arguments is int) {
      return LabInput.press(call.arguments as int);
    }
    if (call.method != 'snapshot') return false;
    await WidgetsBinding.instance.endOfFrame;
    final target = boundary.currentContext?.findRenderObject();
    if (target is! RenderRepaintBoundary || target.size != const Size(960, 540)) return false;
    final image = await target.toImage();
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      return failed ? false : bytes?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  });
  runApp(RepaintBoundary(key: boundary, child: LivingApp(library: library)));
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  await channel.invokeMethod<void>(failed ? 'failed' : 'ready');
}
