part of 'vod_library.dart';

/// Network jobs are read-only until every source has returned. Navigation or
/// a foreground edit invalidates an in-flight background refresh.
class VodRefresh {
  const VodRefresh(this.sources, this.updated, this.failed);
  final List<VodSource> sources;
  final int updated;
  final int failed;
  String get summary {
    final added = sources.expand((s) => s.titles).where((t) => t.hasUpdate).length;
    return ['已刷新 $updated 个来源', if (failed > 0) '$failed 个失败，保留原片单', if (added > 0) '$added 部追剧有更新'].join('，');
  }
}

extension VodSync on VodLibrary {
  String get _backup => '$key.backup';
  String get _stamp => '$key.checked';

  // Never include personal links, cloud credentials or viewing records.
  Future<void> backup() async {
    if (sources.isEmpty) throw const FormatException('尚未订阅内容源。');
    final config = [
      for (final site in sources)
        {
          'address': site.address,
          'name': site.name,
          'cms': site.cms,
          'searchable': site.searchable,
          if (site.searchOnly) 'searchOnly': true,
        },
    ];
    await VodLibrary._vault.invokeMethod<void>('write', {'key': _backup, 'value': jsonEncode(config)});
  }

  Future<VodRefresh> restored({Future<VodSource> Function(String)? load}) async {
    final text = await VodLibrary._vault.invokeMethod<String>('read', _backup);
    if (text == null) throw const FormatException('没有当前成员的本机备份。');
    final records = (jsonDecode(text) as List<dynamic>).cast<Map<String, dynamic>>();
    final restored = [...sources];
    var failed = 0;
    for (final record in records) {
      final address = record['address'] as String;
      if (restored.any((s) => s.address == address)) continue;
      try {
        if (address == _asset) {
          restored.add(await VodSource.cinema());
        } else if (load != null) {
          restored.add(await load(address));
        } else if (record['searchOnly'] == true) {
          final result = await VodBox.searchSubscription(
            address,
            existing: restored,
            cms: true,
            name: record['name'] as String,
          );
          if (result.sources.isEmpty) failed++;
          restored.addAll(result.sources);
        } else {
          final result = await VodBox.importAddress(
            address,
            existing: restored,
            cms: record['cms'] == true,
            searchable: record['searchable'] != false,
            name: record['name'] as String,
          );
          if (result.sources.isEmpty) failed++;
          restored.addAll(result.sources);
        }
      } on Exception {
        failed++;
      }
    }
    return VodRefresh(restored, restored.length - sources.length, failed);
  }

  Future<VodRefresh> checked({
    bool background = false,
    Future<VodSource> Function(VodSource)? fetch,
    bool Function()? cancelled,
  }) async {
    final next = sources.toList();
    var cursor = 0;
    var good = 0;
    var bad = 0;
    final span = Trial.start('vod', 'sync');
    Future<void> worker() async {
      while (cursor < next.length && !(cancelled?.call() ?? false)) {
        final index = cursor++;
        final source = next[index];
        if (background && source.bundled) continue;
        try {
          next[index] = await (fetch?.call(source) ?? source.refresh());
          good++;
        } on Object {
          next[index] = VodSource.fromJson(jsonDecode(jsonEncode(source)) as Map<String, dynamic>)..stale = true;
          bad++;
        }
      }
    }

    try {
      await Future.wait([worker(), worker(), worker()]);
      span.end(
        status:
            cursor < next.length
                ? 'cancel'
                : bad > 0
                ? (good > 0 ? 'warn' : 'error')
                : good == 0
                ? 'skip'
                : 'ok',
        metrics: {'count': next.length, 'success': good, 'failures': bad, 'skipped': next.length - good - bad},
      );
      return VodRefresh(next, good, bad);
    } on Object catch (e) {
      span.end(status: Trial.failure(e));
      rethrow;
    }
  }

  Future<void> replaceAll(List<VodSource> values) async {
    final old = sources.toList();
    sources
      ..clear()
      ..addAll(values);
    try {
      await saveSources();
    } on Object {
      sources
        ..clear()
        ..addAll(old);
      rethrow;
    }
  }

  Future<bool> refreshIfDue(bool Function() current) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = int.tryParse(await VodLibrary._vault.invokeMethod<String>('read', _stamp) ?? '') ?? 0;
    if (!current() || (now >= last && now - last < const Duration(hours: 6).inMilliseconds)) return false;
    await loadSources();
    if (!current() || !sources.any((s) => !s.bundled)) return false;
    final revision = VodLibrary._edits[_publicKey];
    bool valid() => current() && revision == VodLibrary._edits[_publicKey];
    final batch = await checked(background: true, cancelled: () => !valid());
    if (!valid() || (batch.updated == 0 && batch.failed == 0)) return false;
    await replaceAll(batch.sources);
    if (batch.failed == 0 && !batch.sources.any((s) => s.stale)) {
      await VodLibrary._vault.invokeMethod<void>('write', {'key': _stamp, 'value': '$now'});
    }
    return true;
  }
}
