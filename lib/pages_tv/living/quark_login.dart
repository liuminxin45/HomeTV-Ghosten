import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_cookie_manager_plus/webview_cookie_manager_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'art.dart';
import 'login_scope.dart';
import 'motion.dart';
import 'quark_api.dart';

const _origin = 'https://pan.quark.cn';

@visibleForTesting
bool quarkLoginUrl(String url) {
  final uri = Uri.tryParse(url);
  return uri != null &&
      uri.scheme == 'https' &&
      uri.userInfo.isEmpty &&
      uri.port == 443 &&
      const {'pan.quark.cn', 'passport.quark.cn', 'account.quark.cn'}.contains(uri.host);
}

/// The sign-in pages share an exclusive lease on the temporary store. Saved
/// accounts live separately in the app and are never loaded into this view.
abstract interface class QuarkLoginBrowser {
  Future<Widget> open(VoidCallback onError);
  Future<String?> approvedSession();
  Future<void> close();
}

class _QuarkBrowser implements QuarkLoginBrowser {
  WebViewController? _controller;

  Future<void> _wipe(WebViewController controller) async {
    await Future.wait([controller.clearLocalStorage(), controller.clearCache(), WebViewCookieManager().clearCookies()]);
  }

  @override
  Future<Widget> open(VoidCallback onError) async {
    final controller = WebViewController();
    _controller = controller;
    await _wipe(controller);
    await controller.setUserAgent(quarkUserAgent);
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest:
            (request) => quarkLoginUrl(request.url) ? NavigationDecision.navigate : NavigationDecision.prevent,
        onWebResourceError: (error) {
          if (error.isForMainFrame ?? false) onError();
        },
        onHttpError: (error) {
          final uri = error.request?.uri;
          if (uri != null && uri.scheme == 'https' && uri.origin == _origin && (uri.path.isEmpty || uri.path == '/')) {
            onError();
          }
        },
      ),
    );
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.loadRequest(Uri.parse(_origin));
    // The desktop viewport stays constant when switching from the sign-in
    // panel to the full page. Keep the same native view and QR challenge.
    return IgnorePointer(child: ExcludeFocus(child: WebViewWidget(controller: controller)));
  }

  @override
  Future<String?> approvedSession() async {
    // Same completion marker as the upstream TV client. Only read the
    // current app's newly authorized Quark session, never the global jar.
    final cookies = await WebviewCookieManager().getCookies(_origin);
    if (!cookies.any((cookie) => cookie.name == '__puus' && cookie.value.isNotEmpty)) return null;
    return cookies.map((cookie) => '${cookie.name}=${cookie.value}').join('; ');
  }

  @override
  Future<void> close() async {
    final controller = _controller;
    if (controller == null) return;
    _controller = null;
    try {
      await controller.setJavaScriptMode(JavaScriptMode.disabled);
      await controller.loadHtmlString('<!doctype html><title></title>');
    } finally {
      await _wipe(controller);
    }
  }
}

class _Visit {
  _Visit(this.browser);
  final QuarkLoginBrowser browser;
  String? session;
  Future<void> pending = Future.value();
}

/// Invoked only from an explicit add / reconnect action on this TV.
Future<String?> loginQuark(BuildContext context) => showQuarkLogin(context, _QuarkBrowser());

@visibleForTesting
Future<String?> showQuarkLogin(BuildContext context, QuarkLoginBrowser browser) async {
  if (!LoginScope.acquire(browser)) return null;
  // Never put a session in route settings, pop results, logs or error text.
  final visit = _Visit(browser);
  final route = PageRouteBuilder<void>(
    transitionDuration: Duration.zero,
    reverseTransitionDuration: Duration.zero,
    pageBuilder: (_, _, _) => _Login(visit),
  );
  try {
    await Navigator.of(context).push(route);
    await route.completed;
  } finally {
    try {
      await visit.pending;
      await browser.close();
    } catch (_) {
      // Fail closed. The next attempt must also wipe successfully before
      // its initial navigation.
      visit.session = null;
    } finally {
      LoginScope.release(browser);
    }
  }
  return visit.session;
}

class _Login extends StatefulWidget {
  const _Login(this.visit);
  final _Visit visit;

  @override
  State<_Login> createState() => _LoginState();
}

class _LoginState extends State<_Login> with WidgetsBindingObserver {
  Widget? _page;
  bool _full = false;
  Timer? _deadline;
  Timer? _poll;
  String? _error;
  int _attempt = 0;
  late final _Visit _visit = widget.visit;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) _exit();
  }

  bool _current(int attempt) => mounted && attempt == _attempt && (ModalRoute.isCurrentOf(context) ?? false);

  void _stop() {
    _attempt++;
    _deadline?.cancel();
    _poll?.cancel();
    _page = null;
  }

  void _start() {
    _stop();
    _error = null;
    final attempt = _attempt;
    _deadline = Timer(const Duration(minutes: 2), () => _fail(attempt, '二维码已过期'));
    // Serialize native operations, including rapid refreshes and a Back press
    // while the WebView is still being created.
    _visit.pending = _visit.pending.then((_) async {
      try {
        await _visit.browser.close();
        if (!_current(attempt)) return;
        final page = await _visit.browser.open(() => _fail(attempt));
        if (!_current(attempt)) return;
        setState(() => _page = page);
        _schedule(attempt);
      } catch (_) {
        _fail(attempt);
      }
    });
  }

  void _schedule(int attempt) {
    _poll = Timer(const Duration(seconds: 1), () async {
      try {
        final session = await _visit.browser.approvedSession();
        if (!_current(attempt)) return;
        if (session == null) {
          _schedule(attempt);
        } else {
          _exit(session);
        }
      } catch (_) {
        _fail(attempt);
      }
    });
  }

  void _fail(int attempt, [String message = '暂时无法打开登录页']) {
    if (!_current(attempt)) return;
    setState(() {
      _stop();
      _error = message;
    });
    _visit.pending = _visit.pending.then((_) => _visit.browser.close()).catchError((Object _) {});
  }

  void _exit([String? session]) {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    _stop();
    if (session != null) _visit.session = session;
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    switch (event.logicalKey) {
      case LogicalKeyboardKey.goBack:
      case LogicalKeyboardKey.browserBack:
      case LogicalKeyboardKey.escape:
        if (event is KeyDownEvent) _exit();
      case LogicalKeyboardKey.arrowRight:
      case LogicalKeyboardKey.arrowLeft:
        if (event is KeyDownEvent && _page != null) {
          setState(() => _full = event.logicalKey == LogicalKeyboardKey.arrowRight);
        }
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.gameButtonA:
        if (event is KeyDownEvent && (_page != null || _error != null)) setState(_start);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    // In a 1280 by 800 desktop viewport the official panel occupies
    // x=818..1218, y=86..556. The full page remains accessible with Right
    // if Quark changes its page layout.
    final full = _full && _page != null;
    return Focus(
      autofocus: true,
      onKeyEvent: _key,
      child: Scaffold(
        backgroundColor: ink,
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: RadialGradient(center: Alignment(-.75, -.45), radius: 1.12, colors: [Color(0xff1e344c), ink]),
          ),
          child: Stack(
            children: [
              if (!full)
                Positioned(
                  left: 56,
                  top: 95,
                  width: 400,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('登录夸克网盘', style: type(32, bold: true)),
                      const SizedBox(height: 26),
                      Text('用夸克 App 扫描右侧二维码\n在手机上核对账号并确认', style: type(18).copyWith(height: 1.7)),
                      const SizedBox(height: 14),
                      Text('本机会保存登录状态', style: type(14, color: muted)),
                      const SizedBox(height: 64),
                      Text(_error == null ? '按确定刷新二维码' : '按确定重试', style: type(15, color: muted)),
                      if (_page != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text('按右键查看完整网页', style: type(13, color: muted)),
                        ),
                    ],
                  ),
                ),
              Positioned(
                key: const ValueKey('quark-web'),
                left: full ? 48 : 498,
                top: full ? 0 : 36,
                width: full ? 864 : 398,
                height: full ? 540 : 468,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(full ? 0 : 21),
                  child:
                      _page == null
                          ? Center(child: Text(_error ?? '正在打开夸克网盘…', style: type(17)))
                          : FittedBox(
                            fit: full ? BoxFit.contain : BoxFit.none,
                            alignment: full ? Alignment.center : const Alignment(2 * 819 / 882 - 1, 2 * 88 / 332 - 1),
                            clipBehavior: Clip.hardEdge,
                            child: SizedBox(width: 1280, height: 800, child: _page),
                          ),
                ),
              ),
              if (full)
                Positioned(
                  bottom: 8,
                  left: 380,
                  child: DecoratedBox(
                    decoration: TvGlass.surface(radius: 18, tint: const Color(0xe0101218)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Text('按左键返回扫码', style: type(14)),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
