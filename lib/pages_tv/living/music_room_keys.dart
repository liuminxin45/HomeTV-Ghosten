part of 'music_room.dart';

/// Only explicit music requests cross the video/music boundary. No implicit
/// account switch, purchase, or write is inferred from a spoken title.
String? musicIntent(String text, {bool inRoom = false}) {
  final t = text.replaceAll(RegExp(r'[\s。！？，、,.!?《》]'), '').replaceFirst(RegExp(r'^(帮我|给我|我想|我要|请)'), '');
  if (t.isEmpty || t.length > 80) return null;
  if (RegExp(r'^(听歌|听音乐|打开音乐|打开网易云音乐|播放音乐)$').hasMatch(t)) return 'home';
  if (RegExp(r'^(播放|放|听|打开)?(我喜欢的音乐|我喜欢的歌|红心歌单|每日推荐|私人[Ff][Mm])$').hasMatch(t)) {
    return t.contains('每日')
        ? 'daily'
        : t.contains('私人')
        ? 'fm'
        : 'likes';
  }
  if (inRoom) {
    if (RegExp(r'^(播放|放|切到|换)?(下一首|下首|换一首|切歌)$').hasMatch(t)) return 'next';
    if (t == '上一首' || t == '播放上一首') return 'previous';
    if (t == '暂停' || t == '暂停播放' || t == '停止播放') return 'pause';
    if (t == '继续' || t == '继续播放' || t == '恢复播放') return 'resume';
    if (t == '歌词' || t == '显示歌词' || t == '打开歌词') return 'lyrics';
    if (t == '播放队列' || t == '查看队列') return 'queue';
    if (t == '喜欢这首歌' || t == '收藏这首歌') return 'like';
    if (t == '随机播放') return 'shuffle';
    if (t == '切换账号' || t == '切换音乐账号') return 'users';
  }
  if (RegExp('电影|电视剧|剧集|第[一二三四五六七八九十0-9]+集|综艺|直播').hasMatch(t)) return null;
  final parts = RegExp(
    inRoom ? '^(播放|听|放|搜一下|搜索|搜|找一首)(?:歌曲|音乐|一首歌)?(.+)' : '^(听|播放歌曲|播放音乐|搜索歌曲|搜歌)(.+)',
  ).firstMatch(t);
  if (parts == null) return null;
  return '${parts[1]!.startsWith('搜') ? 'find' : 'play'}:${parts[2]}';
}

extension _RoomInput on MusicRoomState {
  VoiceTarget _capture() {
    if (!_live || _sheet != _Sheet.none || _modal || !_ready) return const VoiceTarget(allowed: false);
    final resume = _deck.wants;
    _listening = true;
    _hold.cancel();
    _deck.pause();
    _resetIdle();
    final token = _session, rev = _deck.revision;
    String? pending;
    return VoiceTarget(
      music: (text) {
        if (!_same(token) || _deck.revision != rev || !_listening) return false;
        pending ??= musicIntent(text, inRoom: true);
        return pending != null;
      },
      onVoiceEnd: (restore) {
        if (!_listening) return;
        _listening = false;
        if (!restore || !_same(token) || _deck.revision != rev) return;
        final intent = pending;
        if (resume &&
            (intent == null ||
                ['home', 'queue', 'lyrics', 'like', 'shuffle', 'users'].contains(intent) ||
                intent.startsWith('find:'))) {
          _deck.toggle();
        }
        if (intent != null) command(intent);
      },
    );
  }

  void _openQueue() {
    _now();
    if (_deck.current == null) return;
    _page = _Page.queue;
    _cursor = _deck.index;
    _update();
  }

  void _openLyrics() {
    _now();
    if (_deck.current == null) return;
    if (_deck.stamps.isEmpty && _deck.plain.isEmpty) {
      _toast('暂无歌词');
      return;
    }
    _page = _Page.lyrics;
    unawaited(
      _accounts.settings(lyrics: true).catchError((Object _) {
        if (_live) _toast(MusicFault.storage.message);
      }),
    );
    _update();
  }

  bool get _hasMore => (_pages?.more ?? false) || _error != null;
  bool get _canLike => _deck.current?.online ?? false;
  List<String> get _actions {
    final s = _actionSong, p = _actionList;
    if (p != null) return [if (_accounts.pins.any((e) => e.id == p.id)) '取消置顶' else '置顶到资料库'];
    if (s == null) return [];
    return [
      if (!_player) ...['下一首播放', '最后播放'],
      if (s.online) _hearts.contains(s.id) ? '取消喜欢' : '喜欢',
      if (_player && _online) _accounts.showLyrics ? '沉浸时仅显示封面' : '沉浸时显示歌词',
      '歌曲信息',
    ];
  }

  void _actionsFor(MusicSong song) {
    _actionList = null;
    _actionSong = song;
    _option = 0;
    _sheet = _Sheet.actions;
    _update();
  }

  void _applyAction() {
    final value = _actions.elementAtOrNull(_option), p = _actionList, s = _actionSong;
    _close();
    if (p != null) {
      unawaited(_pin(p));
      return;
    }
    if (s == null) return;
    switch (value) {
      case '下一首播放':
      case '最后播放':
        _deck.insert([s], next: _option == 0);
        _toast(_option == 0 ? '已设为下一首' : '已添加到队列');
      case '喜欢':
      case '取消喜欢':
        unawaited(_like(s));
      case '歌曲信息':
        _actionSong = s;
        _sheet = _Sheet.info;
        _update();
      case '沉浸时仅显示封面':
      case '沉浸时显示歌词':
        unawaited(
          _accounts
              .settings(lyrics: !_accounts.showLyrics)
              .then((_) {
                if (_live) _toast(_accounts.showLyrics ? '沉浸时显示歌词' : '沉浸时仅显示封面');
              })
              .catchError((Object _) {
                if (_live) _toast(MusicFault.storage.message);
              }),
        );
    }
  }

  void _close() {
    _cancelLogin();
    _sheet = _Sheet.none;
    _actionSong = null;
    _actionList = null;
    _resetIdle();
    _autoHide();
    _update();
  }

  void _back() {
    if (!_live || _committing) return;
    _hold.cancel();
    _press(false);
    _resetIdle();
    if (_sheet == _Sheet.qr || _sheet == _Sheet.forget) {
      _users();
      return;
    }
    if (_sheet != _Sheet.none) {
      _close();
      return;
    }
    if (_page == _Page.immersive) {
      _now();
      return;
    }
    if (_band != _Band.main) {
      _band = _Band.main;
      _seek = null;
    } else if (_page == _Page.lyrics && _lyric != null) {
      _lyric = null;
    } else if (_page == _Page.lyrics || _page == _Page.queue) {
      _now();
      return;
    } else if (_page == _Page.now) {
      _page = _origin;
    } else if (_page == _Page.album) {
      _page = _Page.browse;
      _request++;
      _loading = false;
    } else if (!_rail) {
      _rail = true;
      _nav = _section;
    } else {
      widget.onHeader();
      return;
    }
    _update();
  }

  void _activate({bool hold = false}) {
    if (!_live || _committing || _switching || _modal || _listening) return;
    _resetIdle();
    _autoHide();
    switch (_sheet) {
      case _Sheet.users:
        final account = _accounts.accounts.elementAtOrNull(_user);
        if (_user == _accounts.accounts.length + 2) {
          if (!hold) unawaited(_openOfficialMusic());
        } else if (_user == _accounts.accounts.length + 1) {
          if (!hold) unawaited(_scan(touchpad: true));
        } else if (account == null) {
          unawaited(_scan(phone: !hold));
        } else if (hold) {
          _target = account;
          _option = 0;
          _sheet = _Sheet.forget;
          _update();
        } else {
          unawaited(_select(account));
        }
        return;
      case _Sheet.forget:
        if (_option == 1 && !hold) {
          unawaited(_remove());
        } else {
          _users();
        }
        return;
      case _Sheet.qr:
        if (!hold) _resumeScan();
        return;
      case _Sheet.info:
        _close();
        return;
      case _Sheet.actions:
        _applyAction();
        return;
      case _Sheet.none:
        break;
    }
    if (_page == _Page.browse) {
      if (_rail) {
        if (_nav == 0) {
          _users();
          return;
        }
        if (_nav == 5) {
          _now();
          return;
        }
        _rail = false;
        _update();
        return;
      }
      final rows = _rows;
      _clamp(rows);
      final card = rows[_row].cards[_col];
      if (hold && RegExp(r'^[par][0-9]+$').hasMatch(card.id)) {
        _actionList = card;
        _actionSong = null;
        _option = 0;
        _sheet = _Sheet.actions;
        _update();
        return;
      }
      unawaited(_open(card));
      return;
    }
    if (_page == _Page.album) {
      if (_line == _songs.length || _songs.isEmpty) {
        if (_loading) return;
        if (_error == MusicFault.expired) {
          unawaited(_scan(renew: _accounts.current));
        } else if (_pages?.more ?? false) {
          unawaited(_more());
        } else if (_album?.id == 'query' && _error == null) {
          unawaited(_find());
        } else {
          unawaited(_open(_album!));
        }
        return;
      }
      if (_line < 0) {
        _play(0, shuffle: _button == 1);
      } else if (hold) {
        _actionsFor(_songs[_line]);
      } else {
        _play(_line);
      }
      return;
    }
    final song = _deck.current;
    if (song == null) return;
    if (_page == _Page.queue) {
      if (_cursor != _deck.index) {
        _deck.select(_cursor);
      } else if (!_deck.wants) {
        _deck.toggle();
      }
      _now();
      return;
    }
    if (_page == _Page.lyrics) {
      if (_lyric != null && _deck.stamps.isNotEmpty) {
        unawaited(_deck.seek(Duration(milliseconds: _deck.stamps[_lyric!])));
        _lyric = null;
        _update();
      } else {
        _deck.toggle();
      }
      return;
    }
    if (hold) {
      _actionsFor(song);
      return;
    }
    switch (_band) {
      case _Band.timeline:
        if (_seek != null) unawaited(_deck.seek(_seek!));
        _band = _Band.main;
        _seek = null;
      case _Band.top:
        switch (_item) {
          case 0:
            unawaited(_like(song));
          case 1:
            _deck.shuffle();
          case 2:
            _deck.cycle();
          case 3:
            _actionsFor(song);
        }
      case _Band.bottom:
        switch (_item) {
          case 0:
            _openLyrics();
          case 1:
            _openQueue();
          case 2:
            _actionSong = song;
            _sheet = _Sheet.info;
        }
      case _Band.main:
        if (_deck.error == MusicFault.expired) {
          unawaited(_scan(renew: _accounts.current));
        } else {
          _deck.toggle();
        }
    }
    _update();
  }

  void _move(int x, int y, {bool repeat = false}) {
    if (_sheet != _Sheet.none) {
      switch (_sheet) {
        case _Sheet.users:
          _user = (_user + x).clamp(0, _accounts.accounts.length + 2);
          _accountHint = null;
          _authError = null;
        case _Sheet.forget:
          _option = (_option + x).clamp(0, 1);
        case _Sheet.actions:
          if (_actions.isNotEmpty) _option = (_option + y).clamp(0, _actions.length - 1);
        default:
          break;
      }
      _update();
      return;
    }
    if (_page == _Page.browse) {
      final rows = _rows;
      _clamp(rows);
      if (_rail) {
        if (y != 0) {
          _nav = (_nav + y).clamp(0, _deck.current == null ? 4 : 5);
          if (_nav > 0 && _nav < 5 && _section != _nav) {
            _section = _nav;
            _anchor = null;
            _row = _col = 0;
            _browseLater();
          }
        }
        if (x > 0) {
          if (_nav == 0 || _nav == 5) {
            _nav = _section;
          }
          _rail = false;
        }
        if (x < 0 && !repeat) {
          widget.onHeader();
          return;
        }
      } else if (x < 0 && _col == 0 && !repeat) {
        _rail = true;
        _nav = _section;
      } else if (y < 0 && _row == 0 && !repeat) {
        _rail = true;
        _nav = 0;
      } else {
        _row += y;
        _col += x;
        _rememberCard(rows);
      }
    } else if (_page == _Page.album) {
      if (_line < 0) {
        if (x < 0) {
          if (_button == 0) {
            if (!repeat) _back();
            return;
          }
          _button = 0;
        }
        if (x > 0 && _button == 0 && _songs.length > 1) {
          _button = 1;
        } else if ((x > 0 || y > 0) && _songs.isNotEmpty) {
          _line = 0;
        }
      } else if (x < 0) {
        _line = -1;
      } else {
        _line = (_line + y).clamp(-1, _songs.length - 1 + (_hasMore ? 1 : 0));
        if (_line >= _songs.length - 4 && _error == null) unawaited(_more());
      }
    } else if (_page == _Page.queue) {
      if (_deck.songs.isEmpty) {
        _back();
        return;
      }
      _cursor = (_cursor + x).clamp(0, _deck.songs.length - 1);
      if (y < 0) _now();
      if (_cursor + 3 >= _deck.songs.length) unawaited(_extendQueue());
    } else if (_page == _Page.lyrics) {
      if (y != 0 && _deck.stamps.isNotEmpty) {
        _lyric = ((_lyric ?? _deck.lines.value) + y).clamp(0, _deck.stamps.length - 1);
      }
      if (y != 0 && _deck.stamps.isEmpty && _staticText.hasClients) {
        final p = _staticText.position;
        final top = (p.pixels + y * 88).clamp(p.minScrollExtent, p.maxScrollExtent);
        if (_motion) {
          unawaited(_staticText.animateTo(top, duration: _ease(158), curve: Curves.easeOutCubic));
        } else {
          _staticText.jumpTo(top);
        }
      }
      if (x < 0) _now();
    } else {
      switch (_band) {
        case _Band.main:
          if (x < 0 && !repeat) unawaited(_deck.seek(Duration.zero));
          if (x > 0 && !repeat) _deck.skip(1);
          if (y < 0) _band = _Band.timeline;
          if (y > 0) {
            _band = _Band.bottom;
            _item = 0;
          }
        case _Band.timeline:
          if (x != 0 && _deck.duration > Duration.zero) {
            final max = _deck.duration.inMilliseconds - 1;
            _seek = Duration(
              milliseconds: ((_seek ?? _deck.position.value).inMilliseconds + x * (repeat ? 15000 : 5000)).clamp(
                0,
                max,
              ),
            );
          }
          if (y < 0) {
            _band = _Band.top;
            _item = _canLike ? 0 : 1;
            _seek = null;
          }
          if (y > 0) {
            _band = _Band.main;
            _seek = null;
          }
        case _Band.top:
          if (y > 0) _band = _Band.timeline;
          _item = (_item + x).clamp(_canLike ? 0 : 1, 3);
        case _Band.bottom:
          if (y < 0) _band = _Band.main;
          _item = (_item + x).clamp(0, 2);
      }
    }
    _update();
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (!_live || _modal || _listening) return KeyEventResult.ignored;
    final key = e.logicalKey;
    if (_wakeButton == key && e is! KeyDownEvent) {
      if (e is KeyUpEvent) _wakeButton = null;
      return KeyEventResult.handled;
    }
    if (e is KeyDownEvent) {
      _wakeButton = null;
      if (!RemoteHold.accepts(key)) _press(false);
    }
    const handled = KeyEventResult.handled;
    _resetIdle();
    if (e is KeyDownEvent) _waiting = null;
    if ([
      LogicalKeyboardKey.escape,
      LogicalKeyboardKey.browserBack,
      LogicalKeyboardKey.goBack,
      LogicalKeyboardKey.gameButtonB,
    ].contains(key)) {
      _hold.cancel();
      if (e is KeyDownEvent) _back();
      return handled;
    }
    if (_switching || _committing) return handled;
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause ||
        key == LogicalKeyboardKey.mediaTrackNext ||
        key == LogicalKeyboardKey.mediaTrackPrevious) {
      if (e is KeyDownEvent && _deck.current != null && _sheet == _Sheet.none) {
        if (key == LogicalKeyboardKey.mediaTrackNext) {
          _deck.skip(1);
        } else if (key == LogicalKeyboardKey.mediaTrackPrevious) {
          _deck.skip(-1);
        } else if (key == LogicalKeyboardKey.mediaPlayPause ||
            (_deck.wants && key == LogicalKeyboardKey.mediaPause) ||
            (!_deck.wants && key == LogicalKeyboardKey.mediaPlay)) {
          _deck.toggle();
        }
      }
      return handled;
    }
    if (_page == _Page.immersive && _sheet == _Sheet.none) {
      if (e is KeyDownEvent) {
        _hold.cancel();
        _wakeButton = key;
        _now();
      }
      return handled;
    }
    Object selection() => (
      _sheet,
      ifQr: _sheet == _Sheet.qr ? (_login, _authError) : null,
      _page,
      _deck.revision,
      _line,
      _nav,
      _anchor,
      _rail,
      _user,
      _option,
      _button,
      _cursor,
      _item,
      _band,
      _lyric,
      _accounts.generation,
      _actionSong?.key,
      _actionList?.id,
    );
    final origin = selection();
    if (_hold.handle(
      e,
      target: origin,
      onTap: () {
        _press(false);
        _activate();
      },
      onHold: () {
        if (mounted) _press(false);
        if (mounted && node.hasFocus && origin == selection()) _activate(hold: true);
      },
    )) {
      if (e is KeyUpEvent || e is KeyDownEvent) _press(e is KeyDownEvent && !e.synthesized);
      return handled;
    }
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.contextMenu || key == LogicalKeyboardKey.keyM) {
      if (e is KeyDownEvent) {
        if (_sheet != _Sheet.none) {
          _back();
        } else if (_player) {
          _now();
          _band = _Band.bottom;
          _item = 0;
          _autoHide();
          _update();
        } else {
          _users();
        }
      }
      return handled;
    }
    final x =
        key == LogicalKeyboardKey.arrowLeft
            ? -1
            : key == LogicalKeyboardKey.arrowRight
            ? 1
            : 0;
    final y =
        key == LogicalKeyboardKey.arrowUp
            ? -1
            : key == LogicalKeyboardKey.arrowDown
            ? 1
            : 0;
    if (x == 0 && y == 0) return KeyEventResult.ignored;
    _move(x, y, repeat: e is KeyRepeatEvent);
    _autoHide();
    return handled;
  }
}
