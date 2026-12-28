import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/player.dart';

import 'music_lyrics.dart';
import 'netease_music.dart';
import 'trial.dart';

enum SongPhase { stopped, resolving, playing, paused, failed }

enum MusicRepeat { none, all, one }

/// One ordered queue per active account, shared by the browser and full screen.
/// Authorization and player callbacks are both scoped to the same play attempt.
class MusicDeck extends ChangeNotifier {
  MusicDeck(this.api, this.accounts, {required this.allowed, required this.removeDenied});
  final NetEaseCatalog api;
  final MusicAccounts accounts;
  final bool Function() allowed;
  final void Function(int id) removeDenied;
  final position = ValueNotifier(Duration.zero);
  final lines = ValueNotifier(0);
  List<MusicSong> songs = [];
  List<MusicSong>? _original;
  MusicPages? remaining;
  int index = 0, revision = 0;
  bool _disposed = false;
  bool get shuffled => _original != null;
  MusicRepeat repeat = MusicRepeat.none;
  MusicSong? get current => songs.elementAtOrNull(index);
  SongPhase phase = SongPhase.stopped;
  MusicFault? error;
  Duration duration = Duration.zero;
  Duration start = Duration.zero;
  Uri? source;
  bool get playing => phase == SongPhase.playing;
  bool get waiting => phase == SongPhase.resolving;
  bool get available => !_disposed && allowed();
  bool get started => playing && position.value > Duration.zero;
  Map<int, String> lyrics = {};
  Map<int, List<MusicCue>> cues = {};
  List<int> stamps = [];
  String plain = '';
  bool wants = false;
  _MusicOutputState? _output;
  Timer? _wait, _sync;
  int _skipped = 0;
  bool _retried = false;
  bool _goingAway = false;

  bool valid(int id) => available && id == revision;
  void _progress(Duration v) {
    if (_disposed || v.isNegative) return;
    position.value = v;
    int a = 0, b = stamps.length;
    while (a < b) {
      final i = (a + b) ~/ 2;
      if (stamps[i] <= v.inMilliseconds) {
        a = i + 1;
      } else {
        b = i;
      }
    }
    lines.value = max(0, a - 1);
  }

  void _lyric(MusicWords parsed) {
    lyrics = parsed.text;
    cues = parsed.cues;
    stamps = lyrics.keys.toList()..sort();
    plain = parsed.plain;
    _progress(position.value);
    notifyListeners();
  }

  void _checkpoint() {
    if (current == null || !current!.online) return;
    unawaited(
      accounts
          .saveQueue(
            songs,
            index,
            position.value.inMilliseconds,
            shuffled,
            repeat.index,
            remaining: remaining,
            original: _original,
          )
          .catchError((Object _) => Trial.event('music', 'account', status: 'error')),
    );
  }

  void checkpoint() => _checkpoint();
  void _cancel() {
    _goingAway |= _output != null;
    revision++;
    _wait?.cancel();
    _sync?.cancel();
    wants = false;
    _output?.halt();
    _output = null;
    source = null;
  }

  void detach({bool clear = false, bool save = true}) {
    if (save) _checkpoint();
    _cancel();
    phase = SongPhase.stopped;
    error = null;
    if (clear) {
      remaining = null;
      songs = [];
      index = 0;
      _original = null;
      repeat = MusicRepeat.none;
      lyrics = {};
      cues = {};
      stamps = [];
      plain = '';
      _progress(Duration.zero);
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> restore() async {
    final rev = revision;
    final a = accounts.current;
    final saved = accounts.saved;
    if (saved == null || a == null || current != null) return;
    final stored = (saved['ids'] as List).whereType<int>().where((id) => id > 0).take(4000).toList();
    final ids = stored.take(100).toList();
    if (ids.isEmpty) return;
    final ready = await api.details(a, ids);
    if (!valid(rev) || a != accounts.current || current != null || ready.isEmpty) return;
    final wanted = ids.elementAtOrNull(saved['index'] as int);
    songs = ready;
    index = max(0, ready.indexWhere((e) => e.id == wanted));
    final ms = current!.id == wanted ? saved['ms'] as int : 0;
    _progress(Duration(milliseconds: ms.clamp(0, max(0, current!.ms - 1))));
    duration = Duration(milliseconds: current!.ms);
    repeat = MusicRepeat.values[(saved['repeat'] as int).clamp(0, 2)];
    remaining = stored.length > 100 ? MusicPages(stored.skip(100).toList()) : null;
    if (saved['shuffle'] == true) {
      final order = saved['order'];
      _original = List.of(ready);
      if (order is List) {
        final positions = <int, int>{for (final (i, id) in order.whereType<int>().indexed) id: i};
        _original!.sort((a, b) => (positions[a.id] ?? positions.length).compareTo(positions[b.id] ?? positions.length));
      }
    }
    phase = SongPhase.stopped;
    notifyListeners();
  }

  void load(List<MusicSong> list, int at, {bool shuffle = false, Duration resume = Duration.zero}) {
    if (!available || list.isEmpty || at < 0 || at >= list.length) return;
    songs = List.of(list);
    _original = null;
    index = at;
    repeat = MusicRepeat.none;
    if (shuffle) {
      _original = List.of(songs);
      songs.shuffle();
      index = 0;
    }
    select(index, resume: resume);
  }

  void insert(List<MusicSong> group, {required bool next}) {
    if (group.isEmpty) return;
    if (songs.isEmpty) {
      index = 0;
      phase = SongPhase.stopped;
    }
    final at = next && songs.isNotEmpty ? index + 1 : songs.length;
    songs.insertAll(at, group);
    _original?.addAll(group);
    _checkpoint();
    notifyListeners();
  }

  void shuffle() {
    if (current == null) return;
    final track = current!;
    if (_original == null) {
      _original = List.of(songs);
      songs.removeAt(index);
      songs.shuffle();
      songs.insert(0, track);
      index = 0;
    } else {
      songs = _original!;
      _original = null;
      index = max(0, songs.indexOf(track));
    }
    _checkpoint();
    notifyListeners();
  }

  void cycle() {
    repeat = MusicRepeat.values[(repeat.index + 1) % 3];
    _checkpoint();
    notifyListeners();
  }

  void skip(int by) {
    if (songs.isNotEmpty) select((index + by) % songs.length);
  }

  void ended(int token) {
    if (!valid(token) || !wants || current == null) return;
    if (repeat == MusicRepeat.none && index + 1 == songs.length) {
      _progress(Duration.zero);
      detach();
      return;
    }
    select(repeat == MusicRepeat.one ? index : (index + 1) % songs.length);
  }

  void select(int at, {Duration resume = Duration.zero, bool automatic = false}) {
    if (!available || at < 0 || at >= songs.length) return;
    if (!automatic) _skipped = 0;
    index = at;
    _retried = false;
    plain = '';
    stamps = [];
    lyrics = {};
    cues = {};
    duration = Duration(milliseconds: current!.ms);
    _resolve(resume);
  }

  Future<void> _resolve(Duration resume) async {
    final song = current!;
    _cancel();
    final token = revision;
    wants = true;
    phase = SongPhase.resolving;
    error = null;
    start = resume;
    _progress(start);
    notifyListeners();
    _watch(token);
    try {
      final a = accounts.current;
      Uri uri;
      if (song.online) {
        if (a == null) throw MusicFault.expired;
        final lease = await api.lease(a, song);
        uri = lease.uri;
      } else {
        final path = song.local!.asset;
        uri =
            path.startsWith('assets/')
                ? Uri(scheme: 'asset', host: '', path: '/flutter_assets/$path')
                : Uri.parse(path);
      }
      // The Media3 view owns a single method channel, including on quick skips.
      if (_goingAway) {
        await WidgetsBinding.instance.endOfFrame;
        if (valid(token)) _goingAway = false;
      }
      if (!valid(token) || !wants || a != accounts.current) return;
      source = uri;
      notifyListeners();
      if (song.online && a != null) {
        try {
          final words = await api.lyrics(a, song.id);
          if (valid(token)) _lyric(words);
        } on Object {
          /* Missing lyrics never cancel the audio session. */
        }
      } else {
        _lyric(MusicWords.parse(song.local!.lyrics));
      }
    } on Object catch (e) {
      if (!valid(token)) return;
      final fault = MusicFault.of(e);
      if (fault == MusicFault.denied) {
        _cancel();
        final id = song.id;
        final before = songs.take(index).where((s) => s.id != id).length;
        songs.removeWhere((s) => s.id == id);
        _original?.removeWhere((s) => s.id == id);
        index = before < songs.length ? before : 0;
        removeDenied(id);
        Trial.event('music', 'skip', status: 'skip');
        if (songs.isNotEmpty && ++_skipped <= 4) {
          select(index, automatic: true);
          return;
        }
        _fail(revision, fault);
      } else {
        _fail(token, fault);
      }
    }
  }

  void _watch(int token) {
    _wait?.cancel();
    _wait = Timer(const Duration(seconds: 18), () => _fault(token));
  }

  void _fault(int token) {
    if (!valid(token) || !wants) return;
    if (!_retried && (current?.online ?? false) && source != null) {
      _retried = true;
      _resolve(position.value);
      return;
    }
    _fail(token, MusicFault.offline);
  }

  void _fail(int token, MusicFault problem) {
    if (!valid(token)) return;
    _cancel();
    phase = SongPhase.failed;
    error = problem;
    Trial.event('music', 'listen', status: 'error');
    notifyListeners();
  }

  void _status(int token, PlayerStatus status) {
    if (!valid(token)) return;
    if (status == PlayerStatus.error) {
      _fault(token);
      return;
    }
    if (status == PlayerStatus.ended) {
      ended(token);
      return;
    }
    if (!wants) return;
    if (status == PlayerStatus.playing) {
      if (!playing) {
        phase = SongPhase.playing;
        _watch(token);
        _checkpoint();
        _sync?.cancel();
        _sync = Timer.periodic(const Duration(seconds: 25), (_) => _checkpoint());
        notifyListeners();
      }
    } else if (status == PlayerStatus.paused && playing) {
      pause();
    } else if (status == PlayerStatus.buffering && playing) {
      phase = SongPhase.resolving;
      notifyListeners();
    }
  }

  void _tick(int token, Duration elapsed, Duration total) {
    if (!valid(token) || !wants) return;
    if (total > Duration.zero) duration = total;
    if (elapsed != position.value) {
      _watch(token);
      _progress(elapsed);
    }
  }

  void pause() {
    if (!wants) return;
    _checkpoint();
    _cancel();
    phase = SongPhase.paused;
    notifyListeners();
  }

  void toggle() {
    if (current == null || !available) return;
    if (wants) {
      pause();
      return;
    }
    select(index, resume: position.value);
  }

  Future<void> seek(Duration target) async {
    if (current == null || duration <= Duration.zero) return;
    final t = Duration(milliseconds: target.inMilliseconds.clamp(0, duration.inMilliseconds - 1));
    if (_output == null || !playing) {
      select(index, resume: t);
      return;
    }
    final token = revision;
    try {
      await const MethodChannel('com.ghosten.player/player').invokeMethod<void>('seekTo', t.inMilliseconds);
      if (valid(token)) _progress(t);
    } on Object {
      _fault(token);
    }
  }

  @override
  void dispose() {
    _checkpoint();
    _disposed = true;
    _cancel();
    position.dispose();
    lines.dispose();
    super.dispose();
  }
}

/// The existing native player is a singleton. Unmount the old view before
/// mounting a new one and ignore all events after the source generation ends.
class MusicOutput extends StatefulWidget {
  const MusicOutput(this.deck, this.token, {super.key});
  final MusicDeck deck;
  final int token;
  @override
  State<MusicOutput> createState() => _MusicOutputState();
}

class _MusicOutputState extends State<MusicOutput> {
  final p = PlayerController<String>();
  MusicDeck get deck => widget.deck;
  bool ready = false;
  bool get active => mounted && deck.valid(widget.token) && identical(deck._output, this) && deck.wants;
  @override
  void initState() {
    super.initState();
    deck._output = this;
    p.status.addListener(_changed);
    p.position.addListener(_progress);
    p.fatalError.addListener(_error);
  }

  void _changed() {
    if (active && ready) deck._status(widget.token, p.status.value);
  }

  void _progress() {
    if (active && ready) deck._tick(widget.token, p.position.value, p.duration.value);
  }

  void _error() {
    if (active && p.fatalError.value != null) deck._fault(widget.token);
  }

  Future<void> _start() async {
    if (!active) return;
    try {
      await p.enterFullscreen();
      if (!active) return;
      ready = true;
      await p.setSource(PlaylistItem(url: deck.source!, title: deck.current!.title, start: deck.start));
      if (active) await p.play();
    } on Object {
      if (active) deck._fault(widget.token);
    }
  }

  void halt() {
    if (ready) unawaited(p.pause().catchError((Object _) {}));
  }

  @override
  Widget build(BuildContext context) => PlayerPlatformView(
    playerType: PlayerType.media3,
    initialized: _start,
    initializeFailed: (_) {
      if (active) deck._fault(widget.token);
    },
  );
  @override
  void dispose() {
    p.status.removeListener(_changed);
    p.position.removeListener(_progress);
    p.fatalError.removeListener(_error);
    if (identical(deck._output, this)) deck._output = null;
    unawaited(p.dispose().catchError((Object _) {}));
    super.dispose();
  }
}
