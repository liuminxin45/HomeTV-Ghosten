part of 'clip_player.dart';

/// Bound to one native session. Closing twice, changing profiles, changing
/// sources or backgrounding the app can never resume another player.
final class _ClipVoice implements VoicePlayer {
  _ClipVoice(this._owner, this._clip);
  final _ClipPlayerState _owner;
  final ClipPlayer _clip;
  bool _used = false, _ready = false, _resume = false;
  VoidCallback? _handoff;

  static const _expired = '播放状态已变，请重试';
  bool get _owns => identical(_owner._voice, this) && _owner._sameClip(_clip);
  bool get _valid => _ready && _owns && _owner._deferred == null;

  @override
  Future<void> suspend() async {
    if (_used || _owner._voice != null || !_owner._sameClip(_clip) || _owner._deferred != null || _owner._pausing) {
      throw StateError(_expired);
    }
    _used = true;
    _owner._voice = this;
    _resume = !_owner._manuallyPaused && (_owner._playing || _owner._loading);
    _owner._manuallyPaused = true;
    _owner._okHeld.value = false;
    _owner._resetScan();
    _clip.onPaused?.call(true);
    _owner._showControls();
    try {
      // Pause even during buffering so Media3 doesn't start mid-utterance.
      if (_owner._player.status.value != PlayerStatus.paused) await _owner._player.pause();
      if (!_owns || _owner._deferred != null) throw StateError(_expired);
      _ready = true;
    } catch (_) {
      release(restore: true);
      rethrow;
    }
  }

  void _stop() {
    _resume = false;
    _handoff = null;
  }

  @override
  void release({required bool restore}) {
    if (!identical(_owner._voice, this)) return;
    final current = _owns;
    _owner._voice = null;
    if (!current) return;
    if (!restore) {
      _owner._showControls();
      return;
    }
    if (_handoff != null && _owner._deferred == null) {
      _owner._reportProgress();
      if (_owner._sameClip(_clip)) _handoff!();
      return;
    }
    if (_resume) {
      unawaited(_owner._toggle());
    } else {
      _owner._showControls();
    }
  }

  @override
  Future<String> execute(VoiceCommand command) async {
    if (!_valid) return _expired;
    if (command.index != 0) return '请在选片页面选择';
    final cinema = _clip.cinema;
    try {
      switch (command.action) {
        case VoiceAction.pause:
          _stop();
          return '已暂停';
        case VoiceAction.resume:
          _resume = true;
          return '继续播放';
        case VoiceAction.play:
        case VoiceAction.next:
          final next = command.action == VoiceAction.next;
          if (!next && command.season == 0 && command.episode == 0) {
            _resume = true;
            return '继续播放';
          }
          if (_clip.videoParts && _clip.onChannel != null && command.season == 0) {
            final list = _clip.playbackList?.call();
            if (list == null) return '当前内容不支持选集';
            final target = next ? list.current + 1 : command.episode - 1;
            if (target < 0 || target >= list.names.length) return '没有这个分集';
            if (target == list.current) {
              _resume = true;
              return '继续播放本集';
            }
            _handoff = () => _clip.onChannel!(target - list.current);
            return '正在切换分集';
          }
          if (cinema == null || _clip.onChannel == null) return '当前内容不支持选集';
          final target = cinema.episodeFor(command);
          if (target == null) return next ? '没有可确认的同季下一集' : '未找到唯一匹配的剧集';
          if (target == cinema.episode) {
            _resume = true;
            return '继续播放本集';
          }
          _handoff = () => _clip.onChannel!(target - cinema.episode);
          return next ? '正在切换到下一集' : '正在切换到第 ${command.episode} 集';
        case VoiceAction.seek:
        case VoiceAction.skipIntro:
          return await _seek(command);
        case VoiceAction.switchSource:
        case VoiceAction.higherQuality:
          return await _switch(command.action == VoiceAction.higherQuality);
        case VoiceAction.hideSubtitles:
          if (_owner._audio) return '当前没有字幕';
          await _owner._selectTrack('sub', null);
          return _valid ? '已关闭字幕' : _expired;
        case VoiceAction.mandarin:
          final audio = mandarinAudio(_owner._player.trackGroup.value.audio);
          if (audio == null) return '没有可确认的国语音轨';
          if (!audio.selected) await _owner._selectTrack('audio', audio);
          return _valid ? '已选择国语' : _expired;
        case VoiceAction.subtitles:
          final track = chineseSubtitles(_owner._player.trackGroup.value.sub);
          if (track == null || _owner._audio) return '当前没有可用的中文字幕';
          if (track.selected && _owner._untilCaption == null) return '已在使用中文字幕';
          await _owner._selectTrack('sub', track);
          return _valid ? '已选择中文字幕' : _expired;
        case VoiceAction.sleep:
          if (command.seconds < 1 || command.seconds > 86400) return '请选择 24 小时以内的时间';
          _owner._sleep.schedule(Duration(seconds: command.seconds));
          final delay = command.seconds % 60 == 0 ? '${command.seconds ~/ 60} 分钟' : '${command.seconds} 秒';
          return '$delay后暂停播放';
        case VoiceAction.cancelSleep:
          return _owner._sleep.cancel() ? '已取消定时暂停' : '当前没有定时暂停';
        default:
          return '请说明要执行的播放操作';
      }
    } on Exception {
      return '播放器暂时无法完成，请重试';
    }
  }

  Future<String> _seek(VoiceCommand command) async {
    final total = _owner._player.duration.value;
    if (_clip.isLive || total <= Duration.zero) return '当前无法跳转';
    final at = _owner._player.position.value;
    final intro = command.action == VoiceAction.skipIntro;
    final Duration target;
    if (intro) {
      final mark = Duration(seconds: _clip.cinema?.title.introSeconds ?? 0);
      if (mark <= Duration.zero || mark >= total) return '当前没有可用的片头标记';
      if (mark <= at) return '已过片头';
      target = mark;
    } else {
      if (command.seconds == 0 || command.seconds.abs() > 86400) return '请说明要跳转的时长';
      target = _owner._clamp(at + Duration(seconds: command.seconds));
      if (target >= total) return '已超出本集时长';
    }
    _owner._pendingSeek = target;
    if (!await _owner._seek(target)) return '播放器暂时无法跳转';
    if (!_valid) return _expired;
    if (command.replay && !_owner._audio) {
      _resume = true;
      await _owner._replayCaption(at);
      return _valid ? '回看上一句' : _expired;
    }
    return intro ? '已跳过片头' : '跳转到 ${_playTime(target)}';
  }

  Future<String> _switch(bool higher) async {
    final cinema = _clip.cinema;
    int baseline = 0;
    if (higher) {
      final tracks = _owner._player.trackGroup.value.video;
      for (final track in tracks.where((t) => t.selected)) {
        final width = trackResolution(track);
        if (width > baseline) baseline = width;
      }
      if (baseline == 0 && cinema != null) baseline = videoResolution(cinema.current.routes[cinema.route].name);
      if (baseline == 0 || _owner._audio) return '无法确认当前清晰度';
      MediaTrack? best;
      var width = baseline;
      for (final track in selectableTracks(tracks)) {
        final resolution = trackResolution(track);
        if (resolution <= width) continue;
        width = resolution;
        best = track;
      }
      if (best != null) {
        await _owner._selectTrack('video', best);
        return _valid ? '已选择更高清画质' : _expired;
      }
    }
    final alternative = cinema?.alternate(higher: higher, playingResolution: baseline);
    if (cinema == null || alternative == null) return higher ? '当前版本没有更高清画质' : '当前版本没有其他线路';
    if (_owner._lastGood == null || _owner._seekTarget != null) return '请在播放稳定后再切换';
    _handoff = () => cinema.selectRoute(alternative, !_resume);
    if (cinema.manual) return higher ? '本次临时尝试更高清画质' : '本次临时切换线路';
    return higher ? '正在尝试更高清画质' : '正在切换线路';
  }
}
