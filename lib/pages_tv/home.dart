import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../providers/shortcut_tv.dart';
import '../utils/utils.dart';
import 'components/clock.dart';
import 'components/home_tabs.dart';
import 'components/icon_button.dart';
import 'media/live_list.dart';
import 'media/movie_list.dart';
import 'media/search.dart';
import 'media/tv_list.dart';
import 'settings/settings.dart';
import 'utils/utils.dart';

class TVHomePage extends StatefulWidget {
  const TVHomePage({super.key});

  @override
  State<TVHomePage> createState() => _HomeState();
}

class _HomeState extends State<TVHomePage> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _navigatorKey = GlobalKey<NavigatorState>();
  int tabIndex = 0;
  bool reverse = false;
  bool confirmed = false;

  @override
  Widget build(BuildContext context) {
    final shortcuts = context.watch<ShortcutTV>();
    return Focus(
      skipTraversal: true,
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (event is KeyDownEvent || event is KeyRepeatEvent) {
          if (event.logicalKey == shortcuts.menu) {
            if (!_scaffoldKey.currentState!.isEndDrawerOpen) {
              _scaffoldKey.currentState!.openEndDrawer();
              return KeyEventResult.handled;
            }
          }
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        key: _scaffoldKey,
        extendBodyBehindAppBar: true,
        appBar: _HomeAppbar(
          activeIndex: tabIndex,
          popScopePredicate: () {
            final canPop = Navigator.of(context).canPop();
            if (canPop) {
              if (_scaffoldKey.currentState!.isEndDrawerOpen) {
                if (!_navigatorKey.currentState!.canPop()) {
                  _scaffoldKey.currentState!.closeEndDrawer();
                }
              }
            }
            return !canPop;
          },
          onTabChange:
              (index) => setState(() {
                reverse = true;
                tabIndex = index;
              }),
        ),
        endDrawer: NavigatorPopHandler(
          onPopWithResult: (_) => _navigatorKey.currentState!.maybePop(),
          child: Container(
            width: 360,
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            child: Navigator(
              key: _navigatorKey,
              onGenerateRoute:
                  (settings) => FadeInPageRoute(builder: (context) => const SettingsPage(), settings: settings),
            ),
          ),
        ),
        body: PageTransitionSwitcher(
          reverse: reverse,
          duration: const Duration(milliseconds: 800),
          transitionBuilder:
              (child, primaryAnimation, secondaryAnimation) => SharedAxisTransition(
                animation: primaryAnimation,
                secondaryAnimation: secondaryAnimation,
                transitionType: SharedAxisTransitionType.horizontal,
                fillColor: Colors.transparent,
                child: child,
              ),
          child: switch (tabIndex) {
            0 => TVListPage(endDrawerNavigatorKey: _navigatorKey),
            1 => MovieListPage(endDrawerNavigatorKey: _navigatorKey),
            2 => const LiveListPage(),
            _ => const SizedBox(),
          },
        ),
      ),
    );
  }
}

class _HomeAppbar extends StatefulWidget implements PreferredSizeWidget {
  const _HomeAppbar({required this.onTabChange, required this.popScopePredicate, this.activeIndex});

  final int? activeIndex;
  final ValueChanged<int> onTabChange;
  final bool Function() popScopePredicate;

  @override
  State<_HomeAppbar> createState() => _HomeAppbarState();

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);
}

class _HomeAppbarState extends State<_HomeAppbar> {
  bool _show = true;
  bool confirmed = false;
  ScrollNotificationObserverState? _scrollNotificationObserver;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrollNotificationObserver?.removeListener(_handleScrollNotification);
    final scaffoldState = Scaffold.maybeOf(context);

    if (scaffoldState != null && (scaffoldState.isDrawerOpen || scaffoldState.isEndDrawerOpen)) {
      return;
    }
    _scrollNotificationObserver = ScrollNotificationObserver.maybeOf(context);
    _scrollNotificationObserver?.addListener(_handleScrollNotification);
  }

  @override
  void dispose() {
    if (_scrollNotificationObserver != null) {
      _scrollNotificationObserver!.removeListener(_handleScrollNotification);
      _scrollNotificationObserver = null;
    }
    super.dispose();
  }

  void _handleScrollNotification(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification && !Scaffold.of(context).isEndDrawerOpen) {
      final oldShow = _show;
      final metrics = notification.metrics;
      switch (metrics.axisDirection) {
        case AxisDirection.up:
        case AxisDirection.down:
          _show = metrics.extentBefore < 100;
        case AxisDirection.right:
        case AxisDirection.left:
          break;
      }
      if (_show != oldShow) {
        setState(() {});
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _onPopInvokedWithResult,
      child: PageTransitionSwitcher(
        reverse: _show,
        duration: const Duration(milliseconds: 600),
        transitionBuilder: (Widget child, Animation<double> animation, Animation<double> secondaryAnimation) {
          return SharedAxisTransition(
            animation: animation,
            secondaryAnimation: secondaryAnimation,
            transitionType: SharedAxisTransitionType.vertical,
            fillColor: Colors.transparent,
            child: child,
          );
        },
        child:
            _show
                ? Padding(
                  padding: const EdgeInsets.only(left: 36, right: 48),
                  child: Row(
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          label: Text(AppLocalizations.of(context)!.search),
                          onPressed: () => navigateTo(context, const SearchPage(autofocus: true)),
                          style: TextButton.styleFrom(
                            backgroundColor: Colors.transparent,
                            iconColor: Colors.white,
                            foregroundColor: Theme.of(context).colorScheme.onSurface,
                            visualDensity: VisualDensity.compact,
                          ),
                          icon: const Icon(Icons.search_rounded, size: 20, color: Colors.grey),
                        ),
                      ),
                      const SizedBox(width: 60),
                      HomeTabs(
                        activeIndex: widget.activeIndex,
                        tabs: [
                          AppLocalizations.of(context)!.homeTabTV,
                          AppLocalizations.of(context)!.homeTabMovie,
                          AppLocalizations.of(context)!.homeTabLive,
                        ],
                        onTabChange: widget.onTabChange,
                      ),
                      const Spacer(),
                      TVIconButton(
                        onPressed: () => Scaffold.of(context).openEndDrawer(),
                        icon: const Icon(Icons.settings_outlined),
                      ),
                      const SizedBox(width: 12),
                      const Clock(),
                    ],
                  ),
                )
                : const SizedBox(),
      ),
    );
  }

  Future<void> _onPopInvokedWithResult(bool didPop, dynamic _) async {
    if (didPop) {
      return;
    }
    if (!widget.popScopePredicate()) {
      return;
    }
    // if (_scrollController.offset > 300) {
    //   _scrollController.animateTo(0, duration: const Duration(milliseconds: 400), curve: Curves.easeOut);
    //   return;
    // }
    if (confirmed) {
      confirmed = false;
      SystemNavigator.pop();
    } else {
      confirmed = true;
      final controller = ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.confirmTextExit, textAlign: TextAlign.center),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          width: 200,
        ),
      );
      controller.closed.then((_) => confirmed = false);
    }
  }
}
