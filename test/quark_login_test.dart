import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/quark_login.dart';

class _Browser implements QuarkLoginBrowser {
  int visits = 0;
  int wipes = 0;
  int checks = 0;
  bool visible = false;
  Completer<String?>? response;
  Completer<void>? closing;
  late VoidCallback failure;

  @override
  Future<Widget> open(VoidCallback onError) async {
    expect(visible, isFalse);
    failure = onError;
    visible = true;
    visits++;
    return const Text('网页');
  }

  @override
  Future<String?> approvedSession() async {
    checks++;
    return response?.future;
  }

  @override
  Future<void> close() async {
    if (!visible) return;
    await closing?.future;
    visible = false;
    wipes++;
  }
}

Future<BuildContext> _setup(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(960, 540));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('添加账号'))));
  return tester.element(find.text('添加账号'));
}

void main() {
  test('official HTTPS login navigation only', () {
    expect(quarkLoginUrl('https://pan.quark.cn/'), isTrue);
    expect(quarkLoginUrl('https://passport.quark.cn/login'), isTrue);
    for (final url in [
      'http://pan.quark.cn',
      'https://pan.quark.cn.bad.example',
      'https://other.quark.cn',
      'https://pan.quark.cn:8443',
      'https://pan.quark.cn@bad.example',
      'https://user@pan.quark.cn',
      'file:///android_asset/login.html',
      'intent://pan.quark.cn',
      'javascript:void(0)',
    ]) {
      expect(quarkLoginUrl(url), isFalse);
    }
  });

  testWidgets('only one visit at a time and only returns after cleanup', (tester) async {
    final context = await _setup(tester);
    final browser =
        _Browser()
          ..response = Completer<String?>()
          ..closing = Completer<void>();
    final result = showQuarkLogin(context, browser);
    await tester.pumpAndSettle();
    expect(find.text('登录夸克网盘'), findsOneWidget);
    expect(find.text('网页'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('按左键返回扫码'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('登录夸克网盘'), findsOneWidget);
    expect(browser.visits, 1);
    expect(await showQuarkLogin(context, _Browser()), isNull);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 3));
    expect(browser.checks, 1);
    browser.response!.complete('approved');
    await tester.pumpAndSettle();
    expect(find.text('网页'), findsNothing);
    expect(await showQuarkLogin(context, _Browser()), isNull);
    browser.closing!.complete();
    expect(await result, 'approved');
    expect(browser.wipes, 1);
  });

  testWidgets('cancel ignores approval arriving after Back', (tester) async {
    final context = await _setup(tester);
    final browser = _Browser()..response = Completer<String?>();
    final result = showQuarkLogin(context, browser);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(await result, isNull);
    browser.response!.complete('late');
    await tester.pumpAndSettle();
    expect(browser.wipes, 1);
    expect(find.text('添加账号'), findsOneWidget);
  });

  testWidgets('leaving the app releases the visit and a new user can sign in', (tester) async {
    final context = await _setup(tester);
    final browser = _Browser();
    final first = showQuarkLogin(context, browser);
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(await first, isNull);
    expect(browser.wipes, 1);
    browser.response = Completer<String?>()..complete('next');
    final second = showQuarkLogin(context, browser);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(await second, 'next');
    expect(browser.wipes, 2);
  });

  testWidgets('refresh, failure and expiry discard old visits, system back cancels', (tester) async {
    final context = await _setup(tester);
    final browser = _Browser()..response = Completer<String?>();
    final result = showQuarkLogin(context, browser);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    final firstError = browser.failure;
    await tester.sendKeyEvent(LogicalKeyboardKey.select, physicalKey: PhysicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    firstError();
    browser.response!.complete('expired');
    browser.response = null;
    await tester.pumpAndSettle();
    expect(browser.wipes, 1);
    expect(browser.visits, 2);
    expect(find.text('网页'), findsOneWidget);
    browser.failure();
    await tester.pumpAndSettle();
    expect(find.text('暂时无法打开登录页'), findsOneWidget);
    expect(browser.wipes, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(find.text('二维码已过期'), findsOneWidget);
    expect(browser.wipes, 3);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(browser.wipes, 4);
  });
}
