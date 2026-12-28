part of 'watch_hub.dart';

/// Reuse the DUMP-only performance receiver. Fixed test ID and fixed public
/// file, no intent strings, credentials, user titles or progress writes.
extension PlaybackBenchmark on WatchHub {
  Future<void> benchmark(BuildContext context, int mode) async {
    if (_session != null || !_active(_epoch) || !const {63, 79, 95, 111, 127}.contains(mode)) return;
    final e = _epoch;
    final ticket = TvMotion.diagnosticEpoch;
    bool valid() => ticket == TvMotion.diagnosticEpoch && _active(e);
    try {
      if (!await _paired(e) || !valid()) return;
      final fromWish = mode == 127;
      final moon = DiscoverTitle.moon;
      final routes = fromWish ? discovery.playable(moon)?.online?.episodes.firstOrNull?.routes : null;
      // No caller-specified address, account, file or arbitrary media. Only
      // the exact silent edition already verified in this adult's queue.
      if (fromWish &&
          (discovery.status(moon) != 'ready' ||
              routes == null ||
              !routes.any((route) => route.url == LivingLibrary.moonUrl))) {
        debugPrintSynchronously('TVPLAY missing-fixture');
        return;
      }
      if (!fromWish && _nas == null) await _profile(e);
      if (!valid()) return;
      final nas = _nas;
      if (!fromWish &&
          (nas == null ||
              !(await nas.jobs()).any(
                (j) => j['id'] == LanCache.sampleId && j['state'] == 'ready' && j['kind'] == 'file',
              ))) {
        debugPrintSynchronously('TVPLAY missing-fixture');
        return;
      }
      if (!context.mounted ||
          !valid() ||
          !fromWish && nas != _nas ||
          _session != null ||
          !(ModalRoute.of(context)?.isCurrent ?? false)) {
        return;
      }
      const url = 'https://media.w3.org/2010/05/sintel/trailer.mp4';
      final title =
          fromWish
              ? VodTitle(moon.title, [VodEpisode('正片', LivingLibrary.moonUrl)])
              : VodTitle('Sintel · 预告片', [VodEpisode('正片', mode == 111 ? 'private:sample' : url)]);
      const perf = MethodChannel('living/perf');
      if (await perf.invokeMethod<bool>('silentFixture', true) != true) {
        debugPrintSynchronously('TVPLAY diagnostic-unavailable');
        return;
      }
      if (!context.mounted || !valid() || _session != null || !(ModalRoute.of(context)?.isCurrent ?? false)) {
        await perf.invokeMethod<bool>('silentFixture', false);
        return;
      }
      final session = _Sample(this, Work.result(title), mode);
      _session = session;
      if (mode == 79 || mode == 111) nas!.interruptSample();
      debugPrintSynchronously('TVPLAY mode=$mode begin');
      try {
        await playCinema(
          context,
          title: title,
          episode: 0,
          route: null,
          autoplay: false,
          active: valid,
          record: (_, _, _, _) async {},
          support: session,
          resolve: (_) async {
            // Controlled second transport in case the internet is unavailable.
            if (fromWish) throw const FormatException();
            nas!.release();
            return nas.stream(LanCache.sampleId, 'file')!;
          },
        );
      } finally {
        session.dispose();
        await perf.invokeMethod<bool>('silentFixture', false);
        debugPrintSynchronously('TVPLAY mode=$mode end');
      }
    } on Object {
      debugPrintSynchronously('TVPLAY diagnostic-unavailable');
    }
  }
}

final class _Sample extends _Session implements PlaybackSample {
  _Sample(super.hub, super.work, this.mode);
  final int mode;
  final elapsed = Stopwatch()..start();
  int previous = -1;
  @override
  Future<void> warm() async {}
  @override
  QuarkStream? cached(int episode, int route) =>
      mode == 127
          ? super.cached(episode, route)
          : mode == 95
          ? null
          : hub._nas?.stream(LanCache.sampleId, 'file');
  @override
  Future<String> rescue(int episode) async => '测试片段';
  @override
  Future<String> cache(int episode) async => '测试片段';
  @override
  void started(bool local, Duration startup, Duration start) {
    debugPrintSynchronously(
      'TVPLAY mode=$mode local=$local first=${startup.inMilliseconds} since=${elapsed.elapsedMilliseconds} resume=${start.inMilliseconds}',
    );
  }

  @override
  void progress(
    int episode,
    int route,
    Duration position,
    Duration total,
    Duration ahead,
    bool starving, {
    bool local = false,
  }) {
    if (position.inSeconds == previous && !starving) return;
    previous = position.inSeconds;
    debugPrintSynchronously(
      'TVPLAY mode=$mode local=$local pos=${position.inMilliseconds} ahead=${ahead.inMilliseconds} starving=$starving',
    );
  }
}
