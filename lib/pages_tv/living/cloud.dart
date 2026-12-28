import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'art.dart';
import 'clip_player.dart';
import 'cloud_catalog.dart';
import 'cloud_connect.dart';
import 'cloud_dav.dart';
import 'cloud_library.dart';
import 'cloud_search.dart';
import 'cloud_wall.dart';
import 'motion.dart';
import 'playback_browser.dart';
import 'row_window.dart';
import 'tv_icons.dart';

enum _View { setup, picker, browse, detail, episodes, settings, disconnect, unreadable, lookup }

enum _Section {
  all(TvIcons.grid_view_rounded, '全部影视'),
  resume(TvIcons.play_circle_outline_rounded, '继续观看'),
  newItems(TvIcons.new_releases_outlined, '最近添加'),
  movies(TvIcons.movie_outlined, '电影'),
  shows(TvIcons.tv_rounded, '电视剧'),
  anime(TvIcons.auto_awesome_outlined, '动漫'),
  files(TvIcons.folder_outlined, '全部文件'),
  history(TvIcons.history_rounded, '播放记录'),
  saved(TvIcons.favorite_outline, '我的收藏'),
  search(TvIcons.search_rounded, '搜索网盘'),
  refresh(TvIcons.refresh_rounded, '刷新片库'),
  settings(TvIcons.tune_rounded, '连接管理');

  const _Section(this.icon, this.label);
  final IconData icon;
  final String label;
  bool get posters => index < files.index;
}

const _menu = _Section.values;

class CloudPage extends StatefulWidget {
  const CloudPage({super.key, this.open = WebDav.new, this.initialPath});

  final CloudTransport Function(CloudAccount) open;

  /// Optional relative path from a private search. Resolve it in the latest
  /// vault snapshot, never as a URL supplied by a search provider.
  final String? initialPath;

  @override
  State<CloudPage> createState() => _CloudPageState();
}

class _CloudPageState extends State<CloudPage> {
  _View _view = _View.setup;
  CloudLibrary? _library;
  CloudArtStore? _art;
  CloudTransport? _client;
  String _busy = '正在读取网盘';
  String _error = '';
  int _task = 0;

  final _fields = ['', '', ''];
  final _picker = <({String directory, List<CloudEntry> folders, int row})>[];
  CloudAccount get _account => CloudAccount(_fields[0], _fields[1], _fields[2]);

  int _menuIndex = 0;
  _Section _category = _Section.all;
  bool _inMenu = false;
  int _row = 0;
  String _query = '';
  String _directory = '';
  List<CloudEntry> _items = [];
  CloudEntry? _detail;
  CloudTitle? get _titleData => _library?.catalog.byPath[_detail?.path];
  bool get _series => _titleData?.series ?? false;
  bool get _wall => _view == _View.browse && _category.posters;
  final _shelves = <_Section, List<CloudEntry>>{};
  int _previous = 0;
  bool _offline = false;
  static const _size = 6;

  @override
  void initState() {
    super.initState();
    if (widget.initialPath != null) _view = _View.lookup;
    _restore();
  }

  @override
  void dispose() {
    _client?.close();
    _art?.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    try {
      final library = await CloudLibrary.read();
      await library?.prepare();
      if (!mounted) return;
      final path = widget.initialPath;
      if (path == null) {
        if (library != null) _showLibrary(library);
      } else {
        final entry = library?.entries[path];
        if (library == null || entry == null || !entry.media) return;
        _showLibrary(library, detail: entry);
      }
    } catch (_) {
      if (widget.initialPath != null) return;
      _view = _View.unreadable;
      _error = '无法读取电视上的加密记录，请重试或清除本机网盘数据';
    } finally {
      if (mounted) setState(() => _busy = '');
    }
  }

  void _showLibrary(CloudLibrary library, {CloudEntry? detail}) {
    _art?.dispose();
    _art = CloudArtStore(widget.open(library.account));
    _shelves.clear();
    _library = library;
    _fields.fillRange(0, 3, '');
    _picker.clear();
    _offline = false;
    if (detail != null) {
      _detail = detail;
      _inMenu = false;
      _view = _View.detail;
      return;
    }
    _view = _View.browse;
    _selectCategory(library.catalog.all.isEmpty ? _Section.files : _Section.all);
  }

  void _selectCategory(_Section section) {
    _category = section;
    _menuIndex = section.index;
    _directory = '';
    _row = 0;
    _reload();
    _inMenu = _items.isEmpty;
  }

  List<CloudEntry> _shelf() {
    final lib = _library!;
    final last = lib.lastPlayed;
    final titles = switch (_category) {
      _Section.resume => last.keys,
      _Section.newItems => lib.catalog.newest,
      _Section.movies => lib.catalog.all.where((title) => !title.series && !title.anime),
      _Section.shows => lib.catalog.all.where((title) => title.series && !title.anime),
      _Section.anime => lib.catalog.all.where((title) => title.anime),
      _ => lib.catalog.all,
    };
    final result = <CloudEntry>[];
    for (final title in titles) {
      final resume = lib.resume(title, last[title]);
      if (_category == _Section.resume && resume == null) continue;
      result.add(resume ?? title.parts.first.file);
    }
    return result;
  }

  void _reload() {
    final lib = _library!;
    _items = switch (_category) {
      _Section.history => lib.recent,
      _Section.saved => lib.saved,
      _Section.search => CloudSearchProvider(lib).search(_query),
      _Section.files => lib.folder(_directory),
      _ => _shelves.putIfAbsent(_category, _shelf),
    };
    _row = _items.isEmpty ? 0 : _row.clamp(0, _items.length - 1);
  }

  Future<void> _run(String busy, Future<void> Function() action) async {
    final task = ++_task;
    setState(() {
      _busy = busy;
      _error = '';
    });
    try {
      await action();
    } on CloudFailure catch (failure) {
      if (mounted && _task == task) _error = failure.message;
    } catch (_) {
      if (mounted && _task == task) _error = '无法保存网盘数据，请检查电视存储空间并重试';
    } finally {
      if (mounted && _task == task) setState(() => _busy = '');
    }
  }

  Future<T?> _request<T>(CloudAccount account, Future<T> Function(CloudTransport) operation) async {
    final client = _client = widget.open(account);
    try {
      final result = await operation(client);
      if (!mounted || _client != client) return null;
      _offline = false;
      return result;
    } on CloudFailure {
      if (_client == client && _library != null) _offline = true;
      rethrow;
    } finally {
      if (_client == client) _client = null;
      client.close();
    }
  }

  Future<void> _pick(String directory) => _run('正在读取目录', () async {
    final list = await _request(_account, (dav) => dav.list(directory));
    if (list == null) return;
    _picker.add((directory: directory, folders: list.where((item) => item.folder).toList(), row: _row));
    _view = _View.picker;
    _row = 0;
  });

  Future<void> _scan({String? password}) => _run('正在读取目录和子目录，按返回可取消', () async {
    final old = _library;
    final account =
        old == null
            ? _account.at(_picker.last.directory)
            : CloudAccount(old.account.root.toString(), old.account.user, password ?? old.account.password);
    final items = await _request(account, scanCloud);
    if (items == null) return;
    final library = old?.refreshed(account, items) ?? CloudLibrary(account, items);
    await library.prepare();
    await library.save();
    if (mounted) _showLibrary(library);
  });

  Future<void> _disconnect() => _run('正在清除本机记录', () async {
    await CloudLibrary.disconnect();
    if (!mounted) return;
    _art?.dispose();
    _art = null;
    _shelves.clear();
    _library = null;
    _items = [];
    _query = _directory = '';
    _inMenu = _offline = false;
    _view = _View.setup;
    _row = 0;
  });

  Future<String?> _input(String title, {String value = '', bool secret = false}) => showDialog<String>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          title: Text(title, style: type(20, bold: true)),
          content: SizedBox(
            width: 510,
            child: TextFormField(
              initialValue: value,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              obscureText: secret,
              style: type(18),
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (text) => Navigator.of(ctx).pop(text),
            ),
          ),
        ),
  );

  Future<void> _selectMenu(int index) async {
    final section = _menu[index];
    switch (section) {
      case _Section.search:
        final text = await _input('搜索网盘片名、拼音首字母或文件名', value: _query);
        if (!mounted || text == null) return;
        _query = text.trim();
        _selectCategory(_query.isEmpty ? _Section.all : section);
      case _Section.refresh:
        await _scan();
      case _Section.settings:
        _view = _View.settings;
        _inMenu = false;
        _row = 0;
      default:
        _selectCategory(section);
    }
  }

  Future<void> _play(Duration start) => _run('正在检查播放权限与分段读取', () async {
    final lib = _library!;
    final account = lib.account;
    final parts = _titleData?.parts;
    var position = start;
    _row = 0;
    while (mounted) {
      final item = _detail!;
      final current = parts?.indexWhere((part) => part.file.path == item.path) ?? -1;
      final playable = await _request(account, (dav) async {
        await dav.check(item.path);
        return true;
      });
      if (!mounted || playable != true) return;
      final canAdvance = lib.autoplay && parts != null && current + 1 < parts.length;
      final route = PageRouteBuilder<int>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (ctx, _, _) {
          void change(int delta) {
            final next = current + delta;
            if (parts == null || next < 0 || next >= parts.length || ModalRoute.of(ctx)?.isCurrent != true) return;
            Navigator.of(ctx).pop(next);
          }

          return ClipPlayer(
            privatePlayback: true,
            asset: account.resolve(item.path).toString(),
            title: item.label,
            start: position,
            isAudio: item.audio,
            headers: account.headers,
            subtitleUrl: lib.subtitle(item),
            playbackList:
                parts != null && parts.length > 1 && current >= 0
                    ? () => PlaybackList(current, [for (final part in parts) part.file.label], audio: item.audio)
                    : null,
            onChannel: parts != null && parts.length > 1 && current >= 0 ? change : null,
            nextTitle: canAdvance ? parts[current + 1].file.label : null,
            onEnded: canAdvance ? () => change(1) : null,
            onProgress: (time, total) {
              lib.record(item, time, total);
              _shelves.clear();
              unawaited(
                lib.save().catchError((Object _) {
                  if (mounted && _library == lib) setState(() => _error = '本次播放进度未保存，请检查电视存储空间');
                }),
              );
            },
          );
        },
      );
      final next = await Navigator.of(context).push<int>(route);
      if (!mounted || next == null || parts == null) return;
      // Release the old native player before opening the next episode.
      await route.completed;
      if (!mounted) return;
      setState(() => _detail = parts[next].file);
      position = lib.position(_detail!);
    }
  });

  Future<void> _toggle() => _run('正在保存收藏', () async {
    final lib = _library!;
    final path = _detail!.path;
    final added = lib.favorites.add(path);
    if (!added) lib.favorites.remove(path);
    try {
      await lib.save();
    } catch (_) {
      if (added) {
        lib.favorites.remove(path);
      } else {
        lib.favorites.add(path);
      }
      rethrow;
    }
  });

  Future<void> _open(int index, {bool menu = false}) async {
    if (_busy.isNotEmpty) return;
    setState(() {
      _inMenu = menu;
      _error = '';
      if (menu) {
        _menuIndex = index;
      } else {
        _row = index;
      }
    });
    if (menu) {
      await _selectMenu(index);
    } else {
      switch (_view) {
        case _View.lookup:
          _back();
          return;
        case _View.setup:
          if (index >= 4) {
            final account = await (index == 4 ? connectNutstore(context) : connectNextcloud(context));
            if (!mounted || account == null) return;
            _fields.setAll(0, [account.root.toString(), account.user, account.password]);
            await _pick('');
          } else if (index == 3) {
            await _pick('');
          } else {
            final text = await _input(_fieldNames[index], value: _fields[index], secret: index == 2);
            if (!mounted || text == null) return;
            if (index == 0 && _fields.first != text) _fields.fillRange(1, 3, '');
            _fields[index] = text;
            _row++;
          }
        case _View.picker:
          if (index == 0) {
            await _scan();
          } else {
            await _pick(_picker.last.folders[index - 1].path);
          }
        case _View.browse:
          final entry = _items[index];
          if (entry.folder) {
            _directory = entry.path;
            _row = 0;
            _reload();
          } else {
            _detail = entry;
            _previous = _row;
            _row = 0;
            _view = _View.detail;
          }
        case _View.detail:
          if (index == 0) {
            await _play(_library!.position(_detail!));
          } else if (index == 1) {
            await _toggle();
          } else if (_series && index == 2) {
            _row = _titleData!.parts.indexWhere((part) => part.file.path == _detail!.path);
            _view = _View.episodes;
          } else if (_series && index == 3) {
            final lib = _library!;
            await _run('正在保存播放偏好', () async {
              lib.autoplay = !lib.autoplay;
              try {
                await lib.save();
              } catch (_) {
                lib.autoplay = !lib.autoplay;
                rethrow;
              }
            });
          } else {
            await _play(Duration.zero);
          }
        case _View.episodes:
          _detail = _titleData!.parts[index].file;
          _view = _View.detail;
          await _play(_library!.position(_detail!));
        case _View.settings:
          if (index == 0) {
            final text = await _input('输入新的应用密码', secret: true);
            if (!mounted || text == null) return;
            await _scan(password: text);
          } else {
            _view = _View.disconnect;
            _row = 0;
          }
        case _View.disconnect:
          if (index == 0) {
            _back();
          } else {
            await _disconnect();
          }
        case _View.unreadable:
          if (index == 0) {
            _busy = '正在读取网盘';
            await _restore();
          } else {
            _view = _View.disconnect;
            _row = 0;
          }
      }
    }
    if (mounted) setState(() {});
  }

  void _back() {
    if (_busy.isNotEmpty) {
      if (_client == null) return;
      _task++;
      _client!.close();
      _client = null;
      setState(() => _busy = '');
      return;
    }
    _error = '';
    switch (_view) {
      case _View.picker:
        _row = _picker.removeLast().row;
        if (_picker.isEmpty) _view = _View.setup;
      case _View.detail:
        if (widget.initialPath != null) {
          Navigator.of(context).pop();
          return;
        }
        _view = _View.browse;
        _row = _previous;
        _reload();
        final selected = _items.indexWhere(
          (entry) => _wall ? _library!.catalog.byPath[entry.path] == _titleData : entry.path == _detail!.path,
        );
        if (selected >= 0) _row = selected;
        if (_items.isEmpty) _inMenu = true;
        _detail = null;
      case _View.episodes:
        _view = _View.detail;
        _row = 2;
      case _View.settings:
        _view = _View.browse;
        _inMenu = true;
        _reload();
      case _View.disconnect:
        _view = _library == null ? _View.unreadable : _View.settings;
        _row = 1;
      case _View.browse:
        if (_inMenu) {
          Navigator.of(context).pop();
          return;
        }
        if (_directory.isEmpty) {
          _inMenu = true;
        } else {
          final folder = _directory;
          _directory = CloudEntry(folder).parent;
          _reload();
          _row = _items.indexWhere((entry) => entry.path == folder);
        }
      default:
        Navigator.of(context).pop();
        return;
    }
    setState(() {});
  }

  static const _fieldNames = ['WebDAV 地址', '账号', '应用密码'];

  int get _count => switch (_view) {
    _View.lookup => 1,
    _View.setup => 6,
    _View.picker => _picker.last.folders.length + 1,
    _View.browse => _items.length,
    _View.detail => (_series ? 4 : 2) + (_library!.position(_detail!) > Duration.zero ? 1 : 0),
    _View.episodes => _titleData!.parts.length,
    _ => 2,
  };

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (const [LogicalKeyboardKey.goBack, LogicalKeyboardKey.browserBack, LogicalKeyboardKey.escape].contains(key)) {
      if (event is KeyDownEvent) _back();
      return KeyEventResult.handled;
    }
    if (_busy.isNotEmpty) return KeyEventResult.handled;
    switch (key) {
      case LogicalKeyboardKey.gameButtonA:
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
        if (event is KeyDownEvent && (_inMenu || _count > 0)) {
          unawaited(_open(_inMenu ? _menuIndex : _row, menu: _inMenu));
        }
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.arrowDown:
        final step = key == LogicalKeyboardKey.arrowUp ? -1 : 1;
        if (_inMenu) {
          _menuIndex = (_menuIndex + step).clamp(0, _menu.length - 1);
          if (_menuIndex < _Section.search.index) {
            _selectCategory(_menu[_menuIndex]);
            _inMenu = true;
          }
        } else if (_wall) {
          final next = _row + step * CloudWall.columns;
          if (next >= 0 && next ~/ CloudWall.columns <= (_count - 1) ~/ CloudWall.columns) {
            _row = next.clamp(0, _count - 1);
          }
        } else if (_count > 0) {
          _row = (_row + step).clamp(0, _count - 1);
        }
      case LogicalKeyboardKey.arrowLeft:
        if (_wall && !_inMenu && _row % CloudWall.columns != 0) {
          _row--;
        } else if (!_wall && !_inMenu && _row >= _size) {
          _row -= _size;
        } else if (_view == _View.browse) {
          _inMenu = true;
          _menuIndex = _category.index;
        }
      case LogicalKeyboardKey.arrowRight:
        if (_inMenu) {
          if (event is KeyDownEvent) {
            if (_menuIndex == _category.index && _items.isNotEmpty) {
              _inMenu = false;
            } else if (_menuIndex <= _Section.search.index) {
              unawaited(_open(_menuIndex, menu: true));
            }
          }
        } else if (_wall) {
          if ((_row + 1) % CloudWall.columns != 0 && _row + 1 < _count) _row++;
        } else if (_count > _size) {
          _row = (_row + _size).clamp(0, _count - 1);
        }
      default:
        return KeyEventResult.ignored;
    }
    setState(() {});
    return KeyEventResult.handled;
  }

  String _elapsed(Duration time) => time.toString().split('.').first;

  (IconData, String, String) _item(int index) {
    switch (_view) {
      case _View.lookup:
        return (TvIcons.arrow_back_rounded, '返回搜索', '');
      case _View.setup:
        if (index == 5) return (TvIcons.qr_code_rounded, 'Nextcloud · 扫码授权', '');
        if (index == 4) return (TvIcons.cloud_outlined, '123 云盘 / 坚果云', '应用密码');
        if (index == 3) return (TvIcons.cloud_outlined, '连接并选择目录', '');
        final icon = [TvIcons.link_rounded, TvIcons.person_outline, TvIcons.lock_outline][index];
        final value = _fields[index].isEmpty ? '' : (index == 2 ? '已输入' : _fields[index]);
        return (icon, _fieldNames[index], value);
      case _View.picker:
        return index == 0
            ? (TvIcons.check_rounded, '使用此目录', '包含子目录')
            : (TvIcons.folder_outlined, _picker.last.folders[index - 1].label, '');
      case _View.browse:
        final entry = _items[index];
        if (entry.folder) return (TvIcons.folder_rounded, entry.label, '');
        final position = _library!.position(entry);
        final favorite = _library!.favorites.contains(entry.path);
        final icon = favorite ? TvIcons.favorite : (entry.audio ? TvIcons.music_note_rounded : TvIcons.movie_outlined);
        final title = _category == _Section.search ? _library!.catalog.byPath[entry.path] : null;
        final label = title != null && title.series ? title.name : entry.label;
        final info = title != null && title.series ? title.summary : entry.parent;
        return (icon, label, position > Duration.zero ? _elapsed(position) : info);
      case _View.detail:
        final position = _library!.position(_detail!);
        final saved = _library!.favorites.contains(_detail!.path);
        if (index == 0 && position > Duration.zero) return (TvIcons.play_arrow_rounded, '继续播放', _elapsed(position));
        if (index == 1) return (saved ? TvIcons.favorite : TvIcons.favorite_outline, saved ? '取消收藏' : '收藏', '');
        if (_series && index == 2) return (TvIcons.list_alt_rounded, '选集', '${_titleData!.parts.length} 集');
        if (_series && index == 3) return (TvIcons.skip_next_rounded, '自动连播', _library!.autoplay ? '开启' : '关闭');
        return (TvIcons.play_arrow_rounded, index == 0 ? '播放' : '从头播放', '');
      case _View.episodes:
        final part = _titleData!.parts[index];
        final position = _library!.position(part.file);
        final icon = part.file.path == _detail!.path ? TvIcons.play_arrow_rounded : TvIcons.movie_outlined;
        return (icon, part.label, position > Duration.zero ? _elapsed(position) : part.file.label);
      case _View.settings:
        return index == 0 ? (TvIcons.lock_reset_rounded, '更新应用密码', '保留记录') : (TvIcons.link_off, '断开网盘', '');
      case _View.disconnect:
        return index == 0 ? (TvIcons.undo_rounded, '取消', '') : (TvIcons.delete_outline, '确认清除并断开', '');
      case _View.unreadable:
        return index == 0 ? (TvIcons.refresh_rounded, '重新读取', '') : (TvIcons.delete_outline, '清除本机网盘数据', '');
    }
  }

  Widget _entry(int index, {bool menu = false}) {
    final focused = menu == _inMenu && index == (menu ? _menuIndex : _row);
    final active = menu && index == _category.index;
    final color = focused ? ink : Colors.white;
    final (icon, label, info) = menu ? (_menu[index].icon, _menu[index].label, '') : _item(index);
    return Semantics(
      focused: focused,
      button: true,
      selected: active,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _open(index, menu: menu),
        child: Container(
          height: menu ? 29 : 47,
          margin: EdgeInsets.symmetric(vertical: menu ? 1.5 : 4),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration:
              focused
                  ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(14)))
                  : active
                  ? TvGlass.surface(radius: 14, tint: const Color(0x26ffffff))
                  : null,
          child: Row(
            children: [
              Icon(icon, size: menu ? 17 : 21, color: color),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: type(menu ? 14 : 16, bold: focused, color: color),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (info.isNotEmpty && info != label) ...[
                const SizedBox(width: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: _view == _View.setup ? 320 : 180),
                  child: Text(
                    info,
                    style: type(14, color: focused ? ink : muted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String get _title => switch (_view) {
    _View.lookup => '网盘搜索',
    _View.setup => '连接网盘',
    _View.picker => '选择影视目录',
    _View.browse => '网盘',
    _View.detail => _detail!.audio ? '网盘音乐' : '网盘影片',
    _View.episodes => '选集',
    _View.settings => '连接管理',
    _View.disconnect => '断开网盘？',
    _View.unreadable => '网盘记录不可用',
  };

  String get _subtitle => switch (_view) {
    _View.picker => '/${_picker.last.directory}',
    _View.browse => switch (_category) {
      _Section.files => '/$_directory',
      _Section.search => '搜索 “$_query”',
      _ => '',
    },
    _View.settings => _library!.account.root.host,
    _View.detail => _detail!.parent,
    _ => '',
  };

  Widget _side() {
    if (_view == _View.browse) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [for (var i = 0; i < _menu.length; i++) _entry(i, menu: true)],
      );
    }
    if ((_view == _View.detail || _view == _View.episodes) && _titleData != null) {
      return CloudDetails(
        key: ObjectKey(_titleData),
        title: _titleData!,
        file: _detail!,
        art: _art!,
        subtitles: _library!.subtitle(_detail!) != null,
      );
    }
    final (title, body) = switch (_view) {
      _View.lookup => _busy.isNotEmpty ? ('正在读取网盘', '') : ('该结果已不可用', '请检查网盘连接或刷新片库后重新搜索。'),
      _View.setup => ('尚未绑定网盘', '在网盘开启 WebDAV，输入服务商提供的 HTTPS 地址、账号和应用密码。建议使用只读账号。'),
      _View.picker => ('从这里建库', '进入目标文件夹，选择「使用此目录」。'),
      _View.detail => (_detail!.label, _library!.subtitle(_detail!) == null ? '' : '同名字幕'),
      _View.settings => ('当前网盘', '更换账号或目录前，请先断开当前网盘。'),
      _View.disconnect => ('仅清除这台电视', '将删除网盘账号、密码、目录缓存、收藏和播放记录。网盘里的文件会保留。'),
      _ => ('读取失败', '重试仍然失败时，可以清除这台电视上的网盘数据并重新连接。'),
    };
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: type(23, bold: true), maxLines: 5, overflow: TextOverflow.ellipsis),
        if (body.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(body, style: type(15, color: muted).copyWith(height: 1.6)),
        ],
      ],
    );
  }

  String get _hint {
    if (_busy.isNotEmpty) return _busy;
    if (_error.isNotEmpty) return _error;
    if (_offline) return '当前显示上次保存的目录，播放前需重新验证连接。可在「连接管理」更新应用密码。';
    if (_view == _View.setup) return '仅支持 HTTPS 直连和基本认证。账号和密码加密保存在这台电视上。';
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final first = _count <= _size ? 0 : (_row ~/ _size * _size).clamp(0, _count - _size);
    final end = (first + _size).clamp(0, _count);
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: _keys,
        child: Material(
          color: ink,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: RadialGradient(center: Alignment(-.85, -.9), radius: 1.5, colors: [Color(0xff173536), ink]),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(46, 36, 46, 32),
              child: Column(
                children: [
                  Row(
                    children: [
                      Text(_title, style: type(30, bold: true)),
                      const SizedBox(width: 32),
                      Expanded(
                        child: Text(
                          _subtitle,
                          style: type(16, color: muted),
                          textAlign: TextAlign.end,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  Expanded(
                    child: Row(
                      children: [
                        SizedBox(width: _view == _View.browse ? 162 : 280, child: _side()),
                        const SizedBox(width: 30),
                        Expanded(
                          child:
                              _count == 0
                                  ? Center(
                                    child: Text(switch (_category) {
                                      _Section.history => '还没有播放记录',
                                      _Section.saved => '还没有收藏',
                                      _Section.resume => '暂无可续看的影片',
                                      _Section.search => '没有匹配的文件',
                                      _Section.files => '这个目录里没有可播放的文件',
                                      _ => '暂无匹配的影片，可在全部文件中浏览',
                                    }, style: type(18, color: muted)),
                                  )
                                  : _wall
                                  ? CloudWall(
                                    key: ValueKey(_category),
                                    library: _library!,
                                    art: _art!,
                                    items: _items,
                                    selected: _row,
                                    focused: !_inMenu,
                                    open: _open,
                                  )
                                  : Center(
                                    child: RowWindow(
                                      first: first,
                                      total: _count,
                                      visible: _count.clamp(1, _size),
                                      stride: 55,
                                      rowBuilder: _entry,
                                    ),
                                  ),
                        ),
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _hint,
                          style: type(14, color: _error.isEmpty ? muted : const Color(0xffffce98)),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (_wall && _count > _size)
                        Text('${_row + 1} / $_count', style: type(14, color: muted))
                      else if (_count > _size)
                        Text('${first + 1}–$end / $_count', style: type(14, color: muted)),
                    ],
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
