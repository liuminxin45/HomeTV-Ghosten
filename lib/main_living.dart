import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:scaled_app/scaled_app.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'l10n/app_localizations.dart';
import 'main_lab.dart' as lab;
import 'pages_tv/living/art.dart' show ink, type;
import 'pages_tv/living/cinema.dart' show CinemaWall;
import 'pages_tv/living/home.dart';
import 'pages_tv/living/library.dart';
import 'pages_tv/living/motion.dart';
import 'pages_tv/living/trial.dart';
import 'pages_tv/living/trial_frames.dart';
import 'pages_tv/living/visual_feed.dart';
import 'pages_tv/living/voice_session.dart';
import 'pages_tv/living/watch_hub.dart';
import 'theme.dart';

Future<void> loadLivingFonts([AssetBundle? assets]) async {
  final bundle = assets ?? rootBundle;
  Future<void> family(String name, List<String> faces) {
    final loader = FontLoader(name);
    for (final file in faces) {
      loader.addFont(bundle.load('assets/living/$file'));
    }
    return loader.load();
  }

  await Future.wait([
    family('LivingSans', ['regular.otf', 'chinese.otf', 'titles.otf']),
    family('LivingLatin', ['latin400.ttf', 'latin500.ttf', 'latin700.ttf']),
    family('TvLine', ['symbols0.ttf']),
    family('TvSolid', ['symbols1.ttf']),
  ]);
}

@pragma('vm:entry-point')
Future<void> labMain() => lab.main();

Future<void> main() async {
  ScaledWidgetsFlutterBinding.ensureInitialized(scaleFactor: (size) => size.width / 960);
  Trial.bind();
  TrialFrames.bind();
  final startup = Trial.start('app', 'startup');
  Trial.event('app', 'startup', status: 'start', trace: startup.trace);
  final flutterHandler = FlutterError.onError;
  FlutterError.onError = (details) {
    Trial.event('app', 'flutter_error', status: 'error');
    flutterHandler?.call(details);
  };
  final platform = WidgetsBinding.instance.platformDispatcher;
  final previous = platform.onError;
  platform.onError = (error, stack) {
    Trial.event('app', 'platform_error', status: 'error');
    return previous?.call(error, stack) ?? false;
  };
  TvMotion.bindDiagnostics(allowSelect: CinemaWall.canInspectDetails);
  final storage = initVisualStorage();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  final fonts = Trial.start('app', 'fonts');
  try {
    await loadLivingFonts();
    fonts.end();
  } on FlutterError {
    fonts.end(status: 'error');
    debugPrint('Ghosten preview: using system typefaces');
  }
  await storage;
  WidgetsBinding.instance.waitUntilFirstFrameRasterized.then((_) => startup.end());
  runApp(LivingApp(library: LivingLibrary(await SharedPreferences.getInstance()), scaled: true));
}

class _GlassDialogShape extends RoundedRectangleBorder {
  const _GlassDialogShape() : super(borderRadius: const BorderRadius.all(Radius.circular(24)));
  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (!TvMotion.glass || !TvMotion.highlights) return;
    canvas.save();
    canvas.translate(rect.left, rect.top);
    const GlassEdge(24).paint(canvas, rect.size);
    canvas.restore();
  }
}

// The living flavour uses one luminous selection. Unfocused actions must
// remain readable, but never compete with the current remote target.
final _livingTheme = tvDarkTheme.copyWith(
  textTheme: tvDarkTheme.textTheme.apply(fontFamily: 'LivingSans'),
  dialogTheme: DialogThemeData(
    backgroundColor: const Color(0xf01b1d23),
    surfaceTintColor: Colors.transparent,
    shadowColor: Colors.black54,
    elevation: 12,
    shape: const _GlassDialogShape(),
    titleTextStyle: type(21, bold: true),
    contentTextStyle: type(15, color: const Color(0xffe4e6eb)),
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: ButtonStyle(
      shape: const WidgetStatePropertyAll(StadiumBorder()),
      minimumSize: const WidgetStatePropertyAll(Size(80, 36)),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 20, vertical: 8)),
      textStyle: WidgetStatePropertyAll(type(14, bold: true)),
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.disabled)
                ? Colors.white38
                : states.contains(WidgetState.focused)
                ? ink
                : Colors.white,
      ),
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused) ? Colors.white : Colors.white12,
      ),
      animationDuration: const Duration(milliseconds: 120),
      splashFactory: NoSplash.splashFactory,
    ),
  ),
  snackBarTheme: SnackBarThemeData(
    behavior: SnackBarBehavior.floating,
    backgroundColor: const Color(0xed20232b),
    contentTextStyle: type(14, bold: true),
    elevation: 4,
    shape: const _GlassDialogShape(),
  ),
  inputDecorationTheme: const InputDecorationTheme(
    filled: true,
    fillColor: Color(0x15ffffff),
    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(14)), borderSide: BorderSide.none),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(14)),
      borderSide: BorderSide(color: Colors.white, width: 1.4),
    ),
  ),
);

class LivingApp extends StatelessWidget {
  const LivingApp({super.key, required this.library, this.scaled = false, this.voiceFactory = VoiceSession.new});
  final VoiceFactory voiceFactory;
  final LivingLibrary library;
  final bool scaled;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Ghosten',
    navigatorObservers: [LivingNavigation()],
    theme: _livingTheme,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('zh'),
    shortcuts: {
      ...WidgetsApp.defaultShortcuts,
      const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
      const SingleActivator(LogicalKeyboardKey.gameButtonA): const ActivateIntent(),
    },
    builder: (context, child) {
      final media = MediaQuery.of(context);
      final base = (scaled ? media.scale() : media).copyWith(textScaler: TextScaler.noScaling);
      return ListenableBuilder(
        listenable: library,
        child: child,
        builder:
            (context, content) => MediaQuery(
              // TCL ships with window transition scale zero. Flutter maps it to
              // disableAnimations even when in-app motion is enabled. Keep TV
              // focus and progress independent of window transitions (FPS.md).
              data: base.copyWith(
                disableAnimations: !library.motion,
                textScaler: library.largeText ? const TextScaler.linear(1.10) : TextScaler.noScaling,
              ),
              child: Stack(fit: StackFit.expand, children: [content!, WatchNotice(library)]),
            ),
      );
    },
    home: LivingHome(library: library, voiceFactory: voiceFactory),
  );
}
