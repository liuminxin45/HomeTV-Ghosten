import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/l10n/app_localizations.dart';
import 'package:ghosten_player/pages_tv/settings/settings_about.dart';
import 'package:ghosten_player/pages_tv/utils/lan_updates.dart';

class _NativeUpdater {
  final calls = <MethodCall>[];
  bool supported = true;
  bool enabled = true;
  bool available = false;
  String state = 'NONE';
  String message = '';
  Completer<void>? download;

  Iterable<MethodCall> requests(String method) => calls.where((call) => call.method == method);

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    final args = call.arguments as Map<Object?, Object?>?;
    switch (call.method) {
      case 'status':
        break;
      case 'check':
        if (args?['automatic'] == false) {
          available = true;
          message = '发现新版 0.4.1，按确定下载';
        }
        if (download != null) await download!.future;
      case 'install':
        if (download != null) await download!.future;
        available = false;
      case 'setEnabled':
        enabled = args!['enabled'] == true;
      case 'cancel':
        download?.complete();
        download = null;
      default:
        throw MissingPluginException(call.method);
    }
    return {
      'versionName': '0.4.0',
      'versionCode': 10,
      'server': 'http://192.168.0.110:18765',
      'message': message,
      'state': state,
      'enabled': enabled,
      'supported': supported,
      'busy': state == 'SUBMITTED',
      'available': available,
      'latestName': available ? '0.4.1' : '',
    };
  }
}

void main() {
  const channel = MethodChannel('local.hometv/updates');
  late _NativeUpdater native;
  setUp(() {
    native = _NativeUpdater();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, native.handle);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> showHome(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      const MaterialApp(
        home: LanUpdateGuard(child: Scaffold(endDrawer: Drawer(child: Text('设置')), body: Center(child: Text('首页')))),
      ),
    );
    await tester.pump();
  }

  Future<void> showSettings(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: SettingsAboutPage()),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('idle home polls after 20 seconds and repeats at five minute intervals', (tester) async {
    await showHome(tester);
    await tester.pump(const Duration(seconds: 19));
    expect(native.calls, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(native.requests('check').single.arguments, {'automatic': true});
    await tester.pump(const Duration(minutes: 4));
    expect(native.requests('check'), hasLength(1));
    await tester.pump(const Duration(minutes: 1));
    expect(native.requests('check'), hasLength(2));
    await close(tester);
  });

  testWidgets('remote input postpones checks and cancels an in-flight automatic download', (tester) async {
    native.download = Completer<void>();
    await showHome(tester);
    await tester.pump(const Duration(seconds: 18));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(seconds: 19));
    expect(native.calls, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(native.requests('check'), hasLength(1));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(native.requests('cancel').single.arguments, isNull);
    await close(tester);
  });

  testWidgets('a detail or player route cancels the update and suspends polling until home is visible', (tester) async {
    native.download = Completer<void>();
    await showHome(tester);
    await tester.pump(const Duration(seconds: 20));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.push<void>(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('正在播放')))));
    await tester.pumpAndSettle();
    expect(native.requests('cancel'), hasLength(1));
    await tester.pump(const Duration(minutes: 6));
    expect(native.requests('check'), hasLength(1));
    navigator.pop();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 20));
    expect(native.requests('check'), hasLength(2));
    await close(tester);
  });

  testWidgets('the end drawer blocks checks while entering settings', (tester) async {
    await showHome(tester);
    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold));
    scaffold.openEndDrawer();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 6));
    expect(native.requests('check'), isEmpty);
    scaffold.closeEndDrawer();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 20));
    expect(native.requests('check'), hasLength(1));
    await close(tester);
  });

  testWidgets('leaving the foreground cancels and requires a new idle period', (tester) async {
    native.download = Completer<void>();
    await showHome(tester);
    await tester.pump(const Duration(seconds: 20));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(minutes: 6));
    expect(native.requests('cancel'), hasLength(1));
    expect(native.requests('check'), hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 19));
    expect(native.requests('check'), hasLength(1));
    await tester.pump(const Duration(seconds: 1));
    expect(native.requests('check'), hasLength(2));
    await close(tester);
  });

  testWidgets('the settings switch persists on Android and disabling it prevents automatic checks', (tester) async {
    await showSettings(tester);
    expect(find.text('Ghosten Player  0.4.0'), findsOneWidget);
    await tester.tap(find.text('自动更新'));
    await tester.pump();
    expect(native.requests('setEnabled').single.arguments, {'enabled': false});
    await close(tester);
    await showHome(tester);
    await tester.pump(const Duration(minutes: 6));
    expect(native.requests('check'), isEmpty);
    await close(tester);
  });

  testWidgets('manual check offers installation only after a new version is available', (tester) async {
    await showSettings(tester);
    expect(native.requests('check'), isEmpty);
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    expect(native.requests('check').single.arguments, {'automatic': false});
    expect(native.requests('install'), isEmpty);
    await tester.tap(find.text('下载并安装'));
    await tester.pump();
    expect(native.requests('install').single.arguments, {'manual': false});
    await close(tester);
  });

  testWidgets('system confirmation offers manual installation and leaving cancels a pending download', (tester) async {
    native.state = 'CONFIRM';
    native.download = Completer<void>();
    await showSettings(tester);
    await tester.tap(find.text('手动安装'));
    await tester.pump();
    expect(native.requests('install').single.arguments, {'manual': true});
    await close(tester);
    expect(native.requests('cancel').single.arguments, {'manual': true});
  });
}
