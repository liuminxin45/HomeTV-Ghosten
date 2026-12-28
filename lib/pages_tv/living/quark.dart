import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'activity.dart';
import 'art.dart';
import 'clip_player.dart';
import 'cloud.dart';
import 'cloud_library.dart';
import 'legacy_index.dart';
import 'motion.dart';
import 'quark_api.dart';
import 'quark_login.dart';
import 'quark_store.dart';
import 'row_window.dart';
import 'tv_icons.dart';

/// No global account or shared cookie jar. Only the chosen account can issue
/// directory and media requests during a visit.
class QuarkHub extends StatefulWidget {
  const QuarkHub({
    super.key,
    required this.member,
    required this.motion,
    this.login = loginQuark,
    this.createClient,
    this.members = const [],
  });

  final String member;
  final List<String> members;
  final bool motion;
  final Future<String?> Function(BuildContext) login;
  final QuarkApi Function(String session, ValueChanged<String> update)? createClient;

  @override
  State<QuarkHub> createState() => _QuarkHubState();
}

enum _Panel { accounts, manage, files, recent, roots, options }

class _Entry {
  _Entry(this.icon, this.title, this.detail, this.action, {this.manage});
  final IconData icon;
  final String title, detail;
  final Future<void> Function() action;
  final VoidCallback? manage;
}

class _QuarkHubState extends State<QuarkHub> {
  late final _store = QuarkStore(widget.member);
  List<IndexedVideo> _files = const [];
  List<Map<String, dynamic>> _stats = const [];

  Future<void> _reloadStats() async {
    try {
      _stats = await QuarkIndex.accountStats(widget.member);
    } on QuarkStoreError {
      _stats = const [];
    }
  }

  String _accountDetail(int index) {
    if (_store.accounts[index].expired) return '已过期，按确定重新授权';
    if (index >= _stats.length) return '来自：分享';
    final stats = _stats[index];
    final counts = "${stats['folders']} 个目录  ·  ${stats['files']} 个视频";
    return switch (stats['state']) {
      'pending' => '$counts  ·  待同步',
      'retry' => '$counts  ·  稍后重试',
      'missing' => '未找到唯一的「来自：分享」目录',
      _ => counts,
    };
  }

  String _fileName(IndexedVideo file) {
    final title = file.naming?['title'] ?? file.overrideTitle;
    if (title is! String || title.isEmpty) return file.name;
    final season = file.naming?['season'];
    final episode = file.naming?['episode'];
    return [
      title,
      if (episode is int && episode > 0) ...[if (season is int && season > 0) '第$season季', '第$episode集'],
    ].join('  ');
  }

  late QuarkDirectory _folder;
  QuarkTicket? _ticket;
  int _folderRow = 0;
  _Panel _panel = _Panel.accounts;
  bool _legacyVisible = false;
  bool _ready = false, _legacy = false, _busy = false, _fromMenu = false;
  int _row = 0, _selected = 0, _menu = 0;
  String _hint = '', _status = '';
  QuarkApi? _client;
  QuarkBinding get _account => _store.accounts[_selected];
  bool get _root => _panel == _Panel.accounts;
  bool get _canCancel => _client != null || _scanning || _ticket != null;
  List<QuarkDirectory> _collections = const [];
  QuarkDirectory? _editing;
  int _optionRow = 0;
  bool _scanning = false, _cancelScan = false;

  List<String> get _viewers => widget.members.where((m) => m != '儿童' && m != widget.member).toSet().toList();
  QuarkDirectory? _collection(String id) => _collections.where((r) => r.folderId == id).firstOrNull;
  Future<void> _reloadCollections() async {
    _collections = await QuarkIndex.directories(widget.member, _account);
  }

  Future<void> _roots() async {
    await _reloadCollections();
    if (_collections.isEmpty) {
      _hint = '「来自：分享」下暂无影视目录';
      return;
    }
    _fromMenu = _panel == _Panel.manage;
    _menu = _row;
    _row = 0;
    _panel = _Panel.roots;
  }

  Future<void> _options(QuarkDirectory root) async {
    _editing = root;
    _optionRow = _row;
    _row = 0;
    _panel = _Panel.options;
  }

  void _leaveOptions() {
    if (_collections.isEmpty) {
      _panel = _Panel.manage;
      _row = _menu;
    } else {
      _panel = _Panel.roots;
      _row = _optionRow.clamp(0, _count - 1);
    }
  }

  Future<void> _refreshOptions(QuarkDirectory root) async {
    await _reloadCollections();
    _editing = _collection(root.folderId);
    if (_editing == null && _panel == _Panel.options) _leaveOptions();
  }

  Future<void> _toggle(QuarkDirectory root, String viewer) async {
    final grant = !root.sharedWith(viewer);
    await QuarkIndex.share(widget.member, _account, root.key, viewer, grant);
    await _refreshOptions(root);
    _hint = grant ? '已共享给$viewer，观看进度各自保留' : '已停止共享给$viewer';
  }

  Future<void> _forget(QuarkDirectory root) async {
    if (!await _confirm('移除收录目录？', '「${root.name}」和子目录将停止收录与共享。网盘中的文件会保留。', '移除收录')) return;
    await QuarkIndex.remove(widget.member, _account, root.key);
    await _reloadStats();
    await _reloadCollections();
    _leaveOptions();
    _hint = '已移除收录，网盘文件未改动';
  }

  Future<void> _collect(QuarkDirectory root) async {
    if (_account.expired) {
      _hint = '请先重新授权';
      return;
    }
    _scanning = true;
    _cancelScan = false;
    try {
      await QuarkIndex.update(
        widget.member,
        _account,
        root,
        active: () => mounted && !_cancelScan,
        createClient: widget.createClient,
        confirm: (added, removed) => _confirm('更新此目录？', '新增 $added 个视频，失效 $removed 个。网盘文件保持不变。', '更新'),
      );
    } finally {
      _scanning = false;
      await _store.load();
      await _reloadStats();
      if (mounted) await _refreshOptions(root);
    }
  }

  _Entry _option(int i) {
    final root = _editing!;
    if (i == 0) {
      return _Entry(
        TvIcons.sync_rounded,
        root.hidden
            ? '恢复收录'
            : root.unfinished
            ? '继续收录'
            : '刷新目录',
        '已收录 ${root.count} 个视频',
        () => _collect(root),
      );
    }
    final viewers = _viewers;
    if (i - 1 < viewers.length) {
      final viewer = viewers[i - 1], shared = root.sharedWith(viewer);
      return _Entry(
        shared ? TvIcons.people_alt_rounded : TvIcons.person_add_alt_1_rounded,
        shared ? '停止共享给$viewer' : '共享给$viewer',
        shared ? '对方可观看，按确定撤销' : '共享目录和子目录，观看记录独立',
        () => _toggle(root, viewer),
      );
    }
    return _Entry(TvIcons.remove_circle_outline_rounded, '移除收录', '保留网盘原文件，停止共享', () => _forget(root));
  }

  @override
  void initState() {
    super.initState();
    unawaited(_run(_load));
  }

  @override
  void dispose() {
    if (_scanning) QuarkIndex.stop(_account);
    _client?.close();
    _ticket?.cancel();
    _client = null;
    super.dispose();
  }

  Future<void> _load() async {
    await _store.load();
    await _reloadStats();
    await _legacyState();
    _ready = true;
  }

  Future<void> _legacyState() async {
    _legacy = widget.member == '家庭' && (await CloudLibrary.bound() ?? false);
    _legacyVisible = _legacy && await LegacyIndex.enabled(widget.member);
  }

  Future<void> _toggleLegacy() async {
    await LegacyIndex.setEnabled(widget.member, !_legacyVisible);
    await _legacyState();
    _hint = _legacyVisible ? '已在影视库中显示，仅家庭档案可见' : '已从影视库隐藏，原有片库保留';
  }

  Future<void> _run(Future<void> Function() job) async {
    if (_busy || !mounted) return;
    setState(() {
      _busy = true;
      _hint = '';
      _status = '正在载入…';
    });
    try {
      await job();
    } on QuarkFailure catch (error) {
      if (error.expired) _accounts();
      _hint = error.message;
    } on QuarkStoreError catch (error) {
      _hint = error.message;
    } on _Cancelled {
      // A late response must never reopen a cancelled folder or start a video.
    } catch (_) {
      _hint = '操作未完成，请重试';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<T> _request<T>(
    String session,
    Future<T> Function(QuarkApi) job, {
    QuarkBinding? owner,
    ValueChanged<String>? capture,
  }) async {
    var latest = session;
    void update(String value) => latest = value;
    final api = widget.createClient?.call(session, update) ?? QuarkApi(session, onSession: update);
    _client = api;
    if (mounted) setState(() {});
    try {
      final result = await job(api);
      if (!mounted || _client != api) throw const _Cancelled();
      return result;
    } on QuarkFailure catch (error) {
      if (_client != api) throw const _Cancelled();
      if (owner != null && error.expired) {
        latest = session;
        await _store.expire(owner);
      }
      rethrow;
    } catch (_) {
      if (_client != api) throw const _Cancelled();
      rethrow;
    } finally {
      final active = mounted && _client == api;
      if (_client == api) {
        _client = null;
        api.close();
      }
      if (active && latest != session) {
        capture?.call(latest);
        if (owner != null) await _store.refreshSession(owner, latest);
      }
    }
  }

  void _accounts() {
    _files = const [];
    _panel = _Panel.accounts;
    _row = _selected.clamp(0, _store.accounts.length);
  }

  void _manage(int index) {
    setState(() {
      _hint = '';
      _selected = index;
      _panel = _Panel.manage;
      _row = 0;
    });
  }

  void _back() {
    if (_busy) {
      if (_scanning) {
        _cancelScan = true;
        QuarkIndex.stop(_account);
      }
      _client?.close();
      _ticket?.cancel();
      _client = null;
      return;
    }
    setState(() {
      _hint = '';
      if (_panel == _Panel.options) {
        _leaveOptions();
      } else if (_panel == _Panel.files) {
        _panel = _Panel.roots;
        _files = const [];
        _row = _folderRow.clamp(0, _count - 1);
      } else if (_panel == _Panel.recent || (_panel == _Panel.roots && _fromMenu)) {
        _files = const [];
        _panel = _Panel.manage;
        _row = _menu;
      } else {
        _accounts();
      }
    });
  }

  Future<void> _authorize([QuarkBinding? expected]) async {
    final fresh = await widget.login(context);
    if (!mounted || fresh == null) return;
    setState(() => _status = '正在验证账号…');
    var session = fresh;
    final user = await _request(fresh, (api) => api.account(), capture: (value) => session = value);
    if (!mounted) return;
    final known = _store.accounts.any((a) => a.id == user.id);
    final account = await _store.bind(user.id, user.name, session, expectedId: expected?.id);
    if (!mounted) return;
    _selected = _store.accounts.indexWhere((a) => a.id == account.id);
    _accounts();
    // Keep all bindings visible after adding another account. Re-scanning the
    // same phone identity updates its authorization, never creates a copy.
    final showAccounts = _store.accounts.length > 1 || (known && expected == null);
    setState(() => _status = '正在检查影视目录…');
    await _open(account, browse: !showAccounts);
    if (showAccounts && mounted && !_cancelScan) {
      _hint = known ? '此账号已绑定，授权已更新' : '已添加「${account.label}」';
    }
  }

  Future<void> _open(QuarkBinding a, {bool browse = true}) async {
    if (a.expired) return _authorize(a);
    _scanning = true;
    _cancelScan = false;
    try {
      // Account browsing consumes the authorized index, never an arbitrary
      // user-supplied folder ID, raw bookmark, or stale v1 pinned path.
      await QuarkIndex.check(
        widget.member,
        a,
        active: () => mounted && !_cancelScan,
        createClient: widget.createClient,
      );
      if (mounted && !_cancelScan && browse) await _roots();
    } finally {
      _scanning = false;
      if (mounted) {
        await _store.load();
        await _reloadStats();
      }
    }
  }

  Future<void> _browse(QuarkDirectory root) async {
    if (root.hidden) return _options(root);
    final files = await QuarkIndex.read(widget.member, account: _account, directoryKey: root.key);
    if (!mounted) return;
    if (files.isEmpty) {
      _hint = '目录内暂无可用影片';
      return;
    }
    _folderRow = _row;
    _folder = root;
    _files = files;
    _row = 0;
    _panel = _Panel.files;
  }

  Future<void> _recent() async {
    final files = await QuarkIndex.read(widget.member, account: _account);
    if (!mounted) return;
    _files = files.where((v) => v.rank >= 0).toList()..sort((a, b) => a.rank.compareTo(b.rank));
    if (_files.isEmpty) {
      _hint = '还没有观看记录';
      return;
    }
    _menu = _row;
    _panel = _Panel.recent;
    _row = 0;
  }

  Future<void> _rename() async {
    final result = await _editName('修改别名', _account.label);
    if (mounted && result != null) await _store.rename(_account, result);
  }

  Future<String?> _editName(String label, String name) async {
    return showDialog<String>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(label, style: type(21, bold: true)),
            content: SizedBox(
              width: 360,
              child: TextFormField(
                initialValue: name,
                autofocus: true,
                maxLength: 20,
                style: type(18),
                onChanged: (value) => name = value,
                onFieldSubmitted: (value) => Navigator.pop(ctx, value),
              ),
            ),
            actions: [
              FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(ctx, name), child: const Text('保存')),
            ],
          ),
    );
  }

  Future<bool> _confirm(String title, String summary, String action) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(title, style: type(21, bold: true)),
            content: SizedBox(width: 380, child: Text(summary, style: type(16, color: muted))),
            actions: [
              FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
            ],
          ),
    );
    return mounted && (confirmed ?? false);
  }

  Future<void> _remove() async {
    final a = _account;
    if (!await _confirm('解除绑定？', '从当前成员移除「${a.label}」的授权、收录目录、共享和观看记录。夸克网盘中的文件会保留。', '确认解除')) return;
    await _store.remove(a);
    await _reloadStats();
    _accounts();
    _hint = '已解除绑定';
  }

  Future<void> _play(IndexedVideo item) async {
    final name = _fileName(item);
    final a = _account;
    final id = item.key.split('.').last;
    var retry = false;
    var exclude = const <String>{};
    var write = Future<void>.value();
    do {
      if (!mounted) return;
      setState(() => _status = retry ? '正在连接…' : '正在载入…');
      final ticket =
          _ticket = QuarkTicket(
            playback: QuarkPlayback(seek: _store.position(a, id) > Duration.zero, exclude: exclude),
          );
      late QuarkStream source;
      try {
        source = await QuarkIndex.open(widget.member, item, ticket: ticket, createClient: widget.createClient);
      } on QuarkFailure {
        await _store.load();
        rethrow;
      } finally {
        _ticket = null;
      }
      if (ticket.cancelled) return;
      if (!mounted) return;
      final start = _store.position(a, id);
      final again = await Navigator.of(context).push<bool>(
        PageRouteBuilder<bool>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (ctx, _, _) {
            void renew() {
              scheduleMicrotask(() {
                if (ctx.mounted && (ModalRoute.of(ctx)?.isCurrent ?? false)) Navigator.pop(ctx, true);
              });
            }

            return ClipPlayer(
              privatePlayback: true,
              asset: source.url,
              headers: source.headers,
              title: name,
              start: start,
              onProgress: (at, total) {
                write = QuarkIndex.record(widget.member, item, at, total).catchError((Object _) {
                  _hint = '进度未保存，请检查电视存储空间';
                });
              },
              onFailure: (problem) {
                if (retry) return false;
                final previous = source.rendition;
                if (previous != null && problem != ClipProblem.denied && problem != ClipProblem.unavailable) {
                  exclude = {'original', previous};
                } else if (problem == ClipProblem.unsupported) {
                  return false;
                }
                renew();
                return true;
              },
              onRetry: () {
                exclude = const {};
                renew();
              },
            );
          },
        ),
      );
      await write;
      await _store.load();
      if (again != true) break;
      retry = true;
    } while (mounted);
    if (mounted && _panel == _Panel.recent) _row = 0;
  }

  Future<void> _legacyPage() async {
    await Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => const CloudPage(),
      ),
    );
    await _legacyState();
    QuarkIndex.changes.value++;
    _row = _row.clamp(0, _count - 1);
  }

  String _time(Duration t) {
    final seconds = t.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '${t.inMinutes}:$seconds';
  }

  int get _count =>
      !_ready
          ? 1
          : switch (_panel) {
            _Panel.accounts => _store.accounts.length + 1 + (_legacy ? 2 : 0),
            _Panel.files => _files.length,
            _Panel.manage => _account.expired ? 4 : 6,
            _Panel.roots => _collections.length,
            _Panel.options => _editing!.hidden ? 1 : 2 + _viewers.length,
            _Panel.recent => _files.length,
          };

  _Entry _entry(int i) {
    if (!_ready) return _Entry(TvIcons.refresh_rounded, '重新载入', '打开本机片库', _load);
    switch (_panel) {
      case _Panel.accounts:
        if (i == _store.accounts.length) {
          return _Entry(TvIcons.add_rounded, '添加夸克账号', '用手机扫码授权', () => _authorize());
        }
        if (i > _store.accounts.length + 1) {
          return _Entry(
            _legacyVisible ? TvIcons.check_box_outlined : TvIcons.check_box_outline_blank_rounded,
            '在影视库显示 WebDAV 目录',
            _legacyVisible ? '已开启' : '仅家庭档案可见',
            _toggleLegacy,
          );
        }
        if (i > _store.accounts.length) {
          return _Entry(TvIcons.folder_open_rounded, '原有 WebDAV 片库', '查看已连接的目录', _legacyPage);
        }
        final a = _store.accounts[i];
        return _Entry(
          a.expired ? TvIcons.lock_outline_rounded : TvIcons.cloud_outlined,
          a.label,
          _accountDetail(i),
          () async {
            _selected = i;
            await _open(a);
          },
          manage: () => _manage(i),
        );
      case _Panel.manage:
        final a = _account;
        final menu = [
          if (!a.expired) ...[
            _Entry(TvIcons.folder_open_rounded, '来自：分享', '查看已收录的影视目录', () => _open(a)),
            _Entry(TvIcons.history_rounded, '继续观看', '', _recent),
          ],
          _Entry(TvIcons.refresh_rounded, '重新授权', '仅更新这个账号的登录状态', () => _authorize(a)),
          _Entry(TvIcons.edit_outlined, '修改别名', '仅在电视上显示', _rename),
          _Entry(TvIcons.link_off_rounded, '解除绑定', '从当前成员的片库移除这个账号', _remove),
          _Entry(TvIcons.video_library_outlined, '管理收录目录', '刷新、共享或移除', _roots),
        ];
        return menu[i];
      case _Panel.roots:
        final root = _collections[i];
        return _Entry(
          TvIcons.video_library_outlined,
          root.name,
          root.hidden ? '已移除' : '${root.count} 个视频',
          () => _browse(root),
          manage: () => unawaited(_run(() => _options(root))),
        );
      case _Panel.options:
        return _option(i);
      case _Panel.files:
      case _Panel.recent:
        final item = _files[i];
        final title = _fileName(item);
        return _Entry(
          TvIcons.play_circle_outline_rounded,
          title,
          item.position > Duration.zero
              ? '继续播放   ${_time(item.position)} / ${_time(item.total)}'
              : title != item.name
              ? item.name
              : '',
          () => _play(item),
        );
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (const [LogicalKeyboardKey.goBack, LogicalKeyboardKey.browserBack, LogicalKeyboardKey.escape].contains(key)) {
      if (event is KeyDownEvent) unawaited(Navigator.of(context).maybePop());
      return KeyEventResult.handled;
    }
    if (_busy) return KeyEventResult.handled;
    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp) {
      final next = (_row + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)).clamp(0, _count - 1);
      if (next != _row) {
        setState(() {
          _row = next;
          _hint = '';
        });
      }
    } else if (event is KeyDownEvent) {
      if (const [
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.numpadEnter,
        LogicalKeyboardKey.gameButtonA,
      ].contains(key)) {
        unawaited(_run(_entry(_row).action));
      } else if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.contextMenu) {
        _entry(_row).manage?.call();
      } else if (key == LogicalKeyboardKey.arrowLeft && !_root) {
        _back();
      } else {
        return KeyEventResult.ignored;
      }
    }
    return KeyEventResult.handled;
  }

  Widget _tile(int i) {
    final entry = _entry(i);
    final lit = i == _row;
    final color = lit ? ink : Colors.white;
    return Semantics(
      button: true,
      focused: lit,
      child: GestureDetector(
        onTap: () {
          if (!_busy) {
            _row = i;
            unawaited(_run(entry.action));
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration:
              lit
                  ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(18)))
                  : TvGlass.surface(radius: 18, tint: const Color(0x09ffffff)),
          child: Row(
            children: [
              Icon(entry.icon, size: 25, color: color),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type(18, color: color, bold: true),
                    ),
                    if (entry.detail.isNotEmpty && entry.detail != entry.title) ...[
                      const SizedBox(height: 4),
                      Text(
                        entry.detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type(13, color: lit ? const Color(0xff465468) : muted),
                      ),
                    ],
                  ],
                ),
              ),
              if (entry.manage != null)
                GestureDetector(
                  onTap: _busy ? null : entry.manage,
                  child: Padding(
                    padding: const EdgeInsets.all(9),
                    child: Icon(TvIcons.chevron_right_rounded, size: 24, color: color),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final empty = _store.accounts.isEmpty && !_legacy;
    final title = switch (_panel) {
      _Panel.accounts => '管理片库',
      _Panel.files => _folder.name,
      _Panel.roots => '来自：分享',
      _Panel.options => _editing!.name,
      _Panel.manage => _account.label,
      _Panel.recent => '继续观看',
    };
    final detail = switch (_panel) {
      _Panel.accounts =>
        !_ready
            ? ''
            : empty
            ? '尚未绑定网盘\n添加账号后查看「来自：分享」中的影片。'
            : '影视库汇总各账号的影片。\n按右键管理当前账号。',
      _Panel.files => '',
      _Panel.roots => _store.accounts.length > 1 ? '只显示当前账号的目录。\n按右键管理目录。' : '按右键管理目录。',
      _Panel.options => '目录含子文件夹。指定成员可观看，无法浏览原盘。',
      _Panel.manage => '',
      _Panel.recent => '',
    };
    return PopScope<Object?>(
      canPop: _root && (!_busy || !_canCancel),
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: _key,
        child: Material(
          color: ink,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: RadialGradient(center: Alignment(-.75, -.45), radius: 1.12, colors: [Color(0xff1e344c), ink]),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(46, 55, 46, 42),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 320,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _root || _panel == _Panel.manage
                              ? '${widget.member}   /   夸克网盘'
                              : '夸克网盘   /   ${_account.label}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type(15, color: muted),
                        ),
                        const SizedBox(height: 46),
                        Text(title, style: type(32, bold: true), maxLines: 2, overflow: TextOverflow.ellipsis),
                        if (detail.isNotEmpty) ...[
                          const SizedBox(height: 22),
                          Text(
                            detail,
                            style: type(16, color: muted).copyWith(height: 1.65),
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                        const Spacer(),
                        if (_busy && _status == '正在载入…')
                          const TvActivity()
                        else if (_busy || _hint.isNotEmpty)
                          Text(
                            _busy ? _status : _hint,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: type(15, color: const Color(0xffb8dbff)),
                          ),
                        if (_busy && _canCancel) ...[
                          const SizedBox(height: 20),
                          Text('返回键取消', style: type(14, color: muted)),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 42),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(switch (_panel) {
                              _Panel.accounts => '我的账号',
                              _Panel.manage => '账号管理',
                              _Panel.files => '文件夹与视频',
                              _Panel.roots => '我的目录',
                              _Panel.options => '目录管理',
                              _Panel.recent => '观看记录',
                            }, style: type(16, bold: true)),
                            const Spacer(),
                            if (_count > 5) Text('${_row + 1} / $_count', style: type(14, color: muted)),
                          ],
                        ),
                        const SizedBox(height: 24),
                        if (_ready || !_busy)
                          SizedBox(
                            height: 392,
                            child: RowWindow(
                              key: ValueKey(_panel),
                              first: (_row - 3).clamp(0, _count),
                              total: _count,
                              visible: 5,
                              stride: 80,
                              spacing: 8,
                              motion: widget.motion,
                              rowBuilder: _tile,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}
