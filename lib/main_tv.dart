import 'dart:async';
import 'dart:io';

import 'package:api/api.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:scaled_app/scaled_app.dart';

import 'const.dart';
import 'l10n/app_localizations.dart';
import 'pages_tv/home.dart';
import 'pages_tv/settings/settings_update.dart';
import 'pages_tv/utils/lan_updates.dart';
import 'providers/shortcut_tv.dart';
import 'providers/user_config.dart';
import 'theme.dart';

// The service binding can arrive before the local media endpoint is ready.
// Keep a single call in flight and never log paths, tokens or service payloads.
Future<bool> _waitForMedia() async {
  final elapsed = Stopwatch()..start();
  try {
    for (final delay in [0, 500, 1500, 3000]) {
      if (delay != 0) await Future<void>.delayed(Duration(milliseconds: delay));
      final ok = await Api.initialized().timeout(const Duration(seconds: 6));
      if (ok ?? false) return true;
      debugPrint('Ghosten: no media endpoint after ${elapsed.elapsedMilliseconds}ms');
    }
  } on TimeoutException {
    debugPrint('Ghosten: media service binding timeout');
  } on MissingPluginException {
    debugPrint('Ghosten: media plugin unavailable');
  } on PlatformException catch (e) {
    debugPrint('Ghosten: media platform error ${e.code}');
  } on Exception {
    debugPrint('Ghosten: media startup exception');
  }
  return false;
}

void main() async {
  ScaledWidgetsFlutterBinding.ensureInitialized(scaleFactor: (deviceSize) => deviceSize.width / 960);
  if (await _waitForMedia()) {
    if (kIsWeb) {
      BrowserContextMenu.disableContextMenu();
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: [SystemUiOverlay.top]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      HttpOverrides.global = MyHttpOverrides();
    }
    final userConfig = await UserConfig.init();
    final shortcutTV = await ShortcutTV.init();
    Provider.debugCheckInvalidValueType = null;
    runApp(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => userConfig),
          ChangeNotifierProvider(create: (_) => shortcutTV),
        ],
        child: const MainApp(),
      ),
    );
  } else {
    runApp(const UpdateToLatest());
  }
}

class MainApp extends StatelessWidget {
  const MainApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      showPerformanceOverlay: context.watch<UserConfig>().showPerformanceOverlay,
      title: appName,
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      themeMode: context.watch<UserConfig>().themeMode,
      theme: tvTheme,
      darkTheme: tvDarkTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      locale: context.watch<UserConfig>().locale,
      supportedLocales: AppLocalizations.supportedLocales,
      navigatorObservers: [routeObserver],
      shortcuts: {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
      },
      home: const LanUpdateGuard(child: TVHomePage()),
      themeAnimationCurve: Curves.easeOut,
      builder: (context, widget) {
        return FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(
            requestFocusCallback: (
              FocusNode node, {
              ScrollPositionAlignmentPolicy? alignmentPolicy,
              double? alignment,
              Duration? duration,
              Curve? curve,
            }) {
              node.requestFocus();
              Scrollable.ensureVisible(
                node.context!,
                alignment: alignment ?? 1,
                alignmentPolicy: alignmentPolicy ?? ScrollPositionAlignmentPolicy.explicit,
                duration: duration ?? const Duration(milliseconds: 400),
                curve: curve ?? Curves.easeOut,
              );
            },
          ),
          child: MediaQuery(data: MediaQuery.of(context).scale(), child: widget!),
        );
      },
    );
  }
}

class UpdateToLatest extends StatelessWidget {
  const UpdateToLatest({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: tvTheme,
      darkTheme: tvDarkTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      shortcuts: {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
      },
      home: const LanUpdateGuard(
        child: Scaffold(
          body: Center(
            child: SizedBox(
              width: 440,
              child: Column(
                children: [
                  SizedBox(height: 48),
                  Text('媒体服务启动失败', style: TextStyle(fontSize: 24)),
                  SizedBox(height: 8),
                  Text('请重新打开 Ghosten Player，或在此检查局域网更新。'),
                  SizedBox(height: 18),
                  Expanded(child: SettingsUpdate()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class MyHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..badCertificateCallback =
          (X509Certificate cert, String host, int port) => host == 'image.tmdb.org' || host == 'media.themoviedb.org';
  }
}
