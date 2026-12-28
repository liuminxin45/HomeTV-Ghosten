import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'library.dart';
import 'search.dart';
import 'voice_session.dart';
import 'voice_surface.dart';

typedef _Choice = ({Work work, bool play, int? episode});

/// One early handler across the Navigator. Only registered, foreground surfaces
/// can start a session. Native assistants and other apps keep their own keys.
class VoiceHost extends StatefulWidget {
  const VoiceHost({
    super.key,
    required this.library,
    required this.child,
    required this.open,
    required this.play,
    this.factory = VoiceSession.new,
  });
  final LivingLibrary library;
  final Widget child;
  final ValueChanged<Work> open;
  final void Function(Work, int?) play;
  final VoiceFactory factory;
  static bool invoke(BuildContext context, FocusNode focus) {
    final host = context.findAncestorStateOfType<_VoiceHostState>();
    if (host == null || host._surface(focus) == null) return false;
    host._start(focus);
    return true;
  }

  @override
  State<VoiceHost> createState() => _VoiceHostState();
}

class _VoiceHostState extends State<VoiceHost> with WidgetsBindingObserver {
  static const _menu = LogicalKeyboardKey.contextMenu;
  Timer? _timer;
  FocusNode? _origin;
  KeyDownEvent? _down;
  bool _held = false, _busy = false, _background = false;
  RawDialogRoute<_Choice>? _route;
  String? _owner;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_key);
    FocusManager.instance.addListener(_focusChanged);
    WidgetsBinding.instance.addObserver(this);
    widget.library.addListener(_policy);
  }

  void _focusChanged() {
    if (_origin != null && primaryFocus != _origin) _reset();
  }

  void _reset() {
    _timer?.cancel();
    _timer = null;
    _origin = null;
    _down = null;
  }

  void _policy() {
    if (!_allowed || (_owner != null && widget.library.member != _owner)) {
      _reset();
      _dismiss();
    }
  }

  void _dismiss() {
    final route = _route;
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      route.navigator?.pop();
    } else {
      route.navigator?.removeRoute(route);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    _reset();
    _held = false;
    if (state != AppLifecycleState.inactive) {
      _background = true;
      _dismiss();
    }
  }

  bool get _allowed => !widget.library.kids && widget.library.networkSearch;
  VoiceSurface? _surface(FocusNode? node) {
    final ctx = node?.context;
    if (!_allowed ||
        _busy ||
        ctx == null ||
        !ctx.mounted ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return null;
    }
    final route = ModalRoute.of(ctx);
    if (route == null || !route.isCurrent || route is PopupRoute) return null;
    final element = ctx.getElementForInheritedWidgetOfExactType<VoiceSurface>();
    if (element == null || ModalRoute.of(element) != route) return null;
    return element.widget as VoiceSurface;
  }

  void _replay(FocusNode focus, KeyEvent e) {
    for (final node in [focus, ...focus.ancestors]) {
      final result = node.onKeyEvent?.call(node, e);
      if (result != null && result != KeyEventResult.ignored) break;
    }
  }

  KeyEventResult _key(KeyEvent e) {
    if (e.logicalKey != _menu) {
      if (e is KeyDownEvent) _reset();
      if (e.logicalKey == LogicalKeyboardKey.voiceDial &&
          e is KeyDownEvent &&
          !e.synthesized &&
          _surface(primaryFocus) != null) {
        _start(primaryFocus!);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (e is KeyDownEvent && !_held) {
      final focus = primaryFocus;
      if (e.synthesized || focus == null || _surface(focus) == null) return KeyEventResult.ignored;
      _held = true;
      _origin = focus;
      _down = e;
      _timer = Timer(const Duration(milliseconds: 600), () {
        _reset();
        if (_held && primaryFocus == focus) _start(focus);
      });
    } else if (!_held) {
      return KeyEventResult.ignored;
    } else if (e is KeyUpEvent) {
      _held = false;
      final focus = _origin;
      final press = _down;
      _reset();
      if (focus != null && focus == primaryFocus && press != null && !e.synthesized && _surface(focus) != null) {
        _replay(focus, press);
        _replay(focus, e);
      }
    }
    return KeyEventResult.handled;
  }

  void _start(FocusNode focus) {
    final target = _surface(focus)?.capture();
    if (target == null || !target.allowed || target.work?.privatePath != null) return;
    if (target.onVoice case final callback?) {
      callback();
      return;
    }
    unawaited(_show(focus, target));
  }

  Future<void> _show(FocusNode focus, VoiceTarget target) async {
    final source = ModalRoute.of(focus.context!)!;
    final nav = source.navigator!;
    _busy = true;
    _background = false;
    final member = _owner = widget.library.member;
    final motion = widget.library.motion && !MediaQuery.disableAnimationsOf(context);
    late final RawDialogRoute<_Choice> dialog;
    void choose(Work work, bool play, int? episode) {
      if (dialog.isCurrent && work.privatePath == null) nav.pop<_Choice>((work: work, play: play, episode: episode));
    }

    dialog = RawDialogRoute<_Choice>(
      barrierDismissible: false,
      barrierColor: null,
      transitionDuration: motion ? const Duration(milliseconds: 150) : Duration.zero,
      transitionBuilder:
          (ctx, animation, secondary, child) => SlideTransition(
            position: animation
                .drive(CurveTween(curve: Curves.easeOutCubic))
                .drive(Tween(begin: const Offset(0, .035), end: Offset.zero)),
            child: child,
          ),
      pageBuilder:
          (_, _, _) => SearchPage(
            library: widget.library,
            overlay: target,
            voiceFactory: widget.factory,
            onOpen: (work) => choose(work, false, null),
            onVoicePlay: (work, episode) => choose(work, true, episode),
          ),
    );
    _route = dialog;
    _Choice? choice;
    bool valid() => mounted && source.isCurrent && !_background && _allowed && widget.library.member == member;
    try {
      choice = await nav.push<_Choice>(dialog);
      _route = null;
      await dialog.completed;
    } finally {
      _route = null;
      _owner = null;
      _busy = false;
      target.player?.release(restore: choice == null && valid());
      target.onVoiceEnd?.call(choice == null && valid());
    }
    if (!valid()) return;
    if (choice == null) {
      if ((focus.context?.mounted ?? false) && focus.canRequestFocus) focus.requestFocus();
      return;
    }
    if (target.player != null) {
      // The native decoder is a singleton. Fully dispose the old player first.
      nav.pop();
      await source.completed;
      if (!mounted || _background || !_allowed || widget.library.member != member) return;
    }
    if (choice.play) {
      widget.play(choice.work, choice.episode);
    } else {
      widget.open(choice.work);
    }
  }

  @override
  void dispose() {
    _reset();
    widget.library.removeListener(_policy);
    FocusManager.instance.removeEarlyKeyEventHandler(_key);
    FocusManager.instance.removeListener(_focusChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
