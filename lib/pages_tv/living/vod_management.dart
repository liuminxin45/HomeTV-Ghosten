part of 'vod.dart';

extension _Subscriptions on _LibraryState {
  Future<void> _addSearchSites() async {
    final input = await showDialog<String>(context: context, builder: (_) => const _Editor(mode: _Mode.box));
    if (input == null || !mounted) return;
    _discovery?.close();
    _change(() {
      _busy = true;
      _loading = '正在读取 TVBox 订阅';
    });
    try {
      final report = await VodBox.searchSubscription(input, existing: _store.sources);
      if (!mounted) return;
      if (report.sources.isEmpty) {
        _notice(report.failed > 0 ? '未读取到搜索站，请检查订阅地址。' : '没有可新增的搜索站。已跳过重复站点、插件和不支持的接口。');
        return;
      }
      final checked = <int>{};
      final names = ['', for (final site in report.sources) '${site.name}  ·  ${site.origin}'];
      final confirm = await showDialog<int>(
        context: context,
        builder: (_) => _Choices('选择搜索站点', names, 1, checked: checked),
      );
      if (!mounted || confirm == null || checked.isEmpty) return;
      final next = [..._store.sources, for (final i in checked) report.sources[i - 1]];
      await _store.replaceAll(next);
      if (!mounted) return;
      _showTitles();
      _part = _titles.isEmpty ? _Part.titles : _Part.nav;
      _nav = 1;
      _action = 2;
      _notice('已添加 ${checked.length} 个搜索站');
    } on Object catch (e) {
      if (mounted) _notice(e is FormatException ? e.message : '未能添加搜索站，请检查订阅和网络。');
    } finally {
      if (mounted) _change(() => _busy = false);
    }
  }

  Future<void> _sources() async {
    if (_busy || _failed) return;
    // Materialize per-site snapshots before managing a previously merged
    // selection, so removing its display owner leaves fallback sites intact.
    if (_store.online.any((t) => t.origins.length > 1)) {
      _change(() => _busy = true);
      try {
        await _store.loadSources();
      } on Object {
        if (mounted) _notice('未能读取订阅，请稍后再试。');
        return;
      } finally {
        if (mounted) _change(() => _busy = false);
      }
      if (!mounted) return;
    }
    final sources = _store.sources;
    final bundled = sources.any((s) => s.bundled);
    final choices = [
      if (!bundled) '订阅开放影院',
      '添加订阅地址  ·  TVBox / CMS',
      for (final source in sources)
        source.searchOnly ? '${source.name}  ·  TVBox 搜索' : '${source.name}  ·  ${source.titles.length} 部',
      'TVBox 搜索订阅',
      '公开片单',
      if (sources.isNotEmpty) '检查更新与追剧',
      if (sources.isNotEmpty) '备份订阅配置',
      '恢复本机订阅',
    ];
    final selection = await _pick('内容源', choices, start: bundled ? choices.indexOf('TVBox 搜索订阅') : 0);
    if (!mounted || selection == null) return;
    final index = selection - (bundled ? 1 : 2);
    final active = index < 0 || index >= sources.length ? null : sources[index];
    var removing = false;
    var more = false;
    String? address;
    var allOpen = false;
    final action = choices[selection];
    if (action == 'TVBox 搜索订阅') return _addSearchSites();
    if (active != null) {
      final choice = await _pick('${active.name}  ·  ${active.origin}', [
        if (active.searchOnly) '搜索影片' else '查看此片单',
        if (active.searchOnly) '刷新追剧' else '刷新片单',
        if (active.hasNext) '再载入一页',
        '取消订阅',
      ]);
      if (!mounted || choice == null) return;
      if (choice == 0) {
        if (active.searchOnly) return _navigate(1, site: active);
        if (active.titles.isEmpty) {
          _notice('此站暂无首页内容，请使用搜索。');
        } else {
          _change(() => _showTitles(filtered: active.titles, label: active.name));
        }
        return;
      }
      more = active.hasNext && choice == 2;
      removing = choice > 1 && !more;
      if (removing) {
        final ok = await _pick('移除片单、收藏和观看进度？', ['保留', '确认取消订阅']);
        if (!mounted || ok != 1) return;
      }
    } else if (index == -1) {
      address = await showDialog<String>(context: context, builder: (_) => const _Editor(mode: _Mode.source));
      if (!mounted || address == null) return;
    } else if (action == '公开片单') {
      final list = openFeeds.entries.toList();
      final picked = await _pick('公开片单', ['全部订阅', for (final entry in list) entry.key]);
      if (!mounted || picked == null) return;
      allOpen = picked == 0;
      if (!allOpen) address = list[picked - 1].value;
    } else if (action == '备份订阅配置') {
      final choice = await _pick('仅备份当前成员的点播订阅地址', ['保存到本机并替换旧备份', '取消']);
      if (!mounted || choice != 0) return;
    }
    if (address != null && sources.any((s) => s.address == address)) {
      _notice('此内容源已订阅。');
      return;
    }
    _discovery?.close();
    _change(() {
      _busy = true;
      _loading =
          removing
              ? '正在取消订阅'
              : action == '检查更新与追剧'
              ? '正在检查订阅更新'
              : '正在读取内容源';
    });
    try {
      final next = sources.toList();
      VodSource? current;
      String? notice;
      List<VodBoxLive> lives = [];
      if (action == '备份订阅配置') {
        await _store.backup();
        _notice('已备份到本机，不包含观看记录和私人链接。');
        return;
      } else if (action == '检查更新与追剧' || action == '恢复本机订阅') {
        final restore = action == '恢复本机订阅';
        final batch = restore ? await _store.restored() : await _store.checked(cancelled: () => !mounted);
        if (!mounted) return;
        notice = restore ? '已补回 ${batch.updated} 个来源，失败 ${batch.failed} 个' : batch.summary;
        next
          ..clear()
          ..addAll(batch.sources);
      } else if (removing) {
        next.removeAt(index);
      } else if (active != null) {
        current = await active.refresh(more: more);
        next[index] = current;
      } else if (address == null && !allOpen) {
        current = await VodSource.cinema();
        next.add(current);
      } else {
        final report =
            allOpen
                ? await VodBox.openCinema(existing: sources)
                : await VodBox.importAddress(address!, existing: sources);
        if (!mounted) return;
        next.addAll(report.sources);
        if (report.sources.length == 1) current = report.sources.first;
        notice = report.summary;
        lives = report.lives;
      }
      if (!mounted) return;
      await _store.replaceAll(next);
      if (!mounted) return;
      _showTitles(filtered: current?.titles, label: current?.name ?? '');
      if (lives.isNotEmpty) {
        final confirm = await _pick('另发现 ${lives.length} 个直播列表', ['仅导入点播', '添加到家庭共享直播']);
        if (mounted && confirm == 1) {
          _change(() => _loading = '正在检查直播列表');
          try {
            notice = '${notice ?? ""}  ·  ${await _saveLive(lives)}';
          } on Object {
            notice = '点播已保存，直播列表未能更新。';
          }
        }
      }
      if (notice != null) _notice(notice);
    } on Object catch (e) {
      _notice(e is FormatException ? e.message : '更新片单失败，已保留之前的内容。');
    } finally {
      if (mounted) {
        _change(() {
          _busy = false;
          _loading = '正在读取片单';
        });
      }
    }
  }

  Future<String> _saveLive(List<VodBoxLive> rows) async {
    final old = await LiveVault.read();
    final sources = [...old.sources];
    var failed = 0;
    for (final item in rows.take(10)) {
      if (!mounted) break;
      if (sources.any((s) => s.url == item.url)) continue;
      final source = LiveSource(
        id: 'box${DateTime.now().microsecondsSinceEpoch}',
        name: item.name,
        url: item.url,
        guide: item.epg,
      );
      try {
        final found = await compute(loadLiveSource, source);
        if (found.channels.isEmpty) {
          failed++;
          continue;
        }
        sources.add(found);
      } on Object {
        failed++;
      }
    }
    if (mounted && sources.length > old.sources.length) await LiveVault.saveSources(sources);
    return '新增直播 ${sources.length - old.sources.length} 个，失败 $failed 个${rows.length > 10 ? "，仅检查前 10 个" : ""}';
  }
}
