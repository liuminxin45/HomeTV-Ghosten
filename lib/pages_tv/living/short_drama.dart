import 'dart:async';

import 'package:flutter/services.dart';

import 'initials.dart';
import 'library.dart';
import 'trial.dart';
import 'vod_library.dart';
import 'vod_quality.dart';

// The editorial shelf contains public metadata only. Never ship a stream,
// a personal subscription, a signed poster URL, or a household identifier.
const shortPremieres = [
  DramaEdition('执笔', 2024, 24, '古装 · 奇幻', '李沐宸   叶盛佳', '苏云绮在命书里读到了自己的结局。她决定拿起笔，替自己改写这一生。', 0, 0xff6e4547),
  DramaEdition('有花在洲', 2024, 28, '古装 · 轻喜', '李艺彤   梁雪峰', '女扮男装的花惜玉遇上了来做质子的宁玄洲。两个藏着秘密的人，偏偏成了室友。', 1, 0xff3e5757),
  DramaEdition('时限三天爱上我', 2022, 24, '都市 · 奇幻', '郑艺彬   谭盐盐', '和别人接触五秒，他就会变成对方三天。直到一个例外打乱了他的生活。', 2, 0xff42496c),
  DramaEdition('盲心千金', 2023, 30, '都市 · 悬疑', '陈芳彤   代高政', '订婚当日，林心桐突闻父亲离世。一个突然出现的陌生人，成了她追查真相的线索。', 3, 0xff754e40),
  DramaEdition('心动的他', 2023, 20, '都市 · 爱情', '谢伊博   郭嘉语', '一场替嫁让夏渺渺走进冷家。朝夕相处，她发现眼前的人和传闻里很不一样。', 4, 0xff544467),
  DramaEdition('卿卿三思', 2023, 24, '古装 · 爱情', '赵嘉敏   李菲', '重新站在人生的岔路口，柳月卿试图避开旧日情缘，却一次次和裴巡重逢。', 5, 0xff546450),
  DramaEdition('以爱为契', 2024, 24, '都市 · 爱情', '陆妍淇   严子贤', '一次身份交换，一份婚姻约定。夏天和季成轩各有所求，却在相处中渐渐动了真心。', 6, 0xff604954),
  DramaEdition('千年情劫', 2024, 22, '仙侠 · 奇幻', '于轩晨   屠芷莹', '风若瑶把一见倾心的墨辰渊带回魔界，却不知道两人的命运早已交织。', 7, 0xff3b5775),
  DramaEdition('噬心', 2024, 22, '古装 · 爱情', '李沐宸   邓凯', '和亲公主殷若水改换容貌逃离旧日生活。追寻她的人，却循着记忆再度出现。', 8, 0xff70444c),
  DramaEdition('前男友成了我上司', 2023, 24, '都市 · 轻喜', '靳骁   李佳佳', '因误会分开的青梅竹马再次相逢。如今，一个是上司，一个是下属。', 9, 0xff4a536d),
];

final class DramaEdition {
  const DramaEdition(this.name, this.year, this.count, this.genre, this.cast, this.summary, this.poster, this.tint);
  final String name, genre, cast, summary;
  final int year, count, poster, tint;
  String get key => '$name/$year/$count';
  bool matches(VodTitle title) =>
      title.episodes.length == count &&
      ConfirmedWork(name, const [], year, true).accepts(title) &&
      numberedDrama(title);
}

final _excluded = RegExp('预告|解说|番外|花絮|混剪|精选片段|片段|推广|成人|情色|福利|直播|综艺|写真|写真集|合集|解說|速看');
final _categories = RegExp('短剧|短劇|微剧|微劇|微型剧|微短片剧');
final _publicNames = {for (final e in shortPremieres) e.name: e};

/// Require actual consecutive numbers, not "episode" slots invented from
/// array positions. A single complete cut must never turn into 80 copies.
bool numberedDrama(VodTitle title) {
  if (title.episodes.length < 2 || title.episodes.length > 500 || _excluded.hasMatch(title.name + title.category)) {
    return false;
  }
  final unique = <String>{};
  for (final (i, e) in title.episodes.indexed) {
    final n = episodeNumber(e.name);
    if (n == null || n.season != 1 || n.number != i + 1 || !unique.add(e.url)) return false;
  }
  return true;
}

bool isShortDrama(VodTitle title) {
  final known = _publicNames[title.name];
  return known != null ? known.matches(title) : _categories.hasMatch(title.category) && numberedDrama(title);
}

final class DramaCard {
  const DramaCard(this.edition, [this.work]);
  final DramaEdition edition;
  final Work? work;
  VodTitle? get title => work?.online;
  int get resume => title?.resumeIndex ?? 0;
  int get stamp => title?.updatedAt ?? 0;
  bool get continuing => stamp > 0 && !(resume == edition.count - 1 && title!.episodes.last.watched);
  bool matches(String query) {
    final key = query.trim().toUpperCase();
    return key.isEmpty ||
        edition.name.toUpperCase().contains(key) ||
        (RegExp(r'^[A-Z]+$').hasMatch(key) && matchesInitials(edition.name, key));
  }
}

List<DramaCard> dramaShelf(Iterable<Work> library) {
  final items = {for (final e in shortPremieres) e.key: DramaCard(e)};
  for (final work in library) {
    final title = work.online;
    if (title == null) continue;
    final known = _publicNames[work.title] ?? _publicNames[title.name];
    if (known != null ? !known.matches(title) : !isShortDrama(title)) continue;
    final edition =
        known ??
        DramaEdition(
          work.title,
          work.year,
          title.episodes.length,
          '短剧',
          work.castNames.take(3).join('   '),
          work.summary,
          -1,
          0xff364968,
        );
    if ((items[edition.key]?.stamp ?? 0) > title.updatedAt) continue;
    items[edition.key] = DramaCard(edition, work);
  }
  final recent = items.values.where((c) => c.continuing).toList()..sort((a, b) => b.stamp.compareTo(a.stamp));
  return [...recent, ...items.values.where((c) => !c.continuing)];
}

/// One request per explicit choice. A slow station never delays the first
/// complete matching edition. Per-site snapshots stay separate until the
/// existing library's identity and route checks have run.
final class DramaLookup {
  DramaLookup({VodBoxReader? read, VodProbe Function()? probe}) : _read = read, _makeProbe = probe ?? VodHttpProbe.new;
  final VodProbe Function() _makeProbe;
  final _probes = <VodProbe>{};
  final _done = Completer<VodTitle?>();
  bool unavailable = false;
  // Only a member explicitly choosing sources in the empty library can
  // enable one of these search-only entries. No initial feed is requested.
  static Future<List<VodSource>> options(LivingLibrary lib, {bool additional = false}) async {
    if (!lib.networkSearch || !additional && lib.providers.any((s) => s.cms)) return [];
    final text = await rootBundle.loadString('docs/living/v132/three-sites.json');
    final report = await VodBox.searchSubscription(text, existing: lib.providers);
    return report.sources.where((s) => s.searchOnly && s.cms && s.searchable).toList();
  }

  static Future<bool> enable(
    LivingLibrary lib,
    List<VodSource> chosen,
    bool Function() active, {
    bool additional = false,
  }) async {
    final owner = lib.member;
    bool valid() => active() && lib.networkSearch && lib.member == owner;
    if (chosen.isEmpty || !valid() || !chosen.every((s) => s.searchOnly && s.searchable && s.cms)) return false;
    final store = VodLibrary(owner);
    if (!await store.editSources(() {
          if (!valid() ||
              (!additional && store.sources.any((s) => s.cms)) ||
              chosen.any((s) => store.sources.any((old) => old.address == s.address))) {
            return false;
          }
          store.sources.addAll(chosen);
          return true;
        }) ||
        !valid()) {
      return false;
    }
    await lib.refreshPublic(active: valid);
    return valid();
  }

  Future<bool> _sample(VodTitle title, int episode) async {
    if (episode < 0 || episode >= title.episodes.length) return false;
    final slot = title.episodes[episode];
    final candidates = [slot.routes[slot.route], ...slot.routes.where((r) => r != slot.routes[slot.route])];
    for (final route in candidates.take(2)) {
      if (_cancelled || _done.isCompleted) return false;
      final uri = Uri.tryParse(route.url);
      if (uri == null || !RegExp(r'\.(m3u8|mp4)$', caseSensitive: false).hasMatch(uri.path)) continue;
      final probe = _makeProbe();
      _probes.add(probe);
      try {
        final sample = await probe.sample(uri).timeout(const Duration(seconds: 5));
        if (sample != null) {
          if (!slot.pinned) slot.route = slot.routes.indexOf(route);
          return true;
        }
      } on Exception {
        /* A failed prefix may still have a healthy alternative. */
      } finally {
        _probes.remove(probe);
        probe.cancel();
      }
    }
    return false;
  }

  final VodBoxReader? _read;
  final _jobs = <VodBoxSearch>{};
  bool _cancelled = false;
  void cancel() {
    _cancelled = true;
    if (!_done.isCompleted) _done.complete(null);
    for (final job in _jobs.toList()) {
      try {
        job.cancel();
      } on Object {
        /* Continue cancelling sibling stations. */
      }
    }
    for (final probe in _probes.toList()) {
      try {
        probe.cancel();
      } on Object {
        /* Close every remaining probe. */
      }
    }
  }

  static bool playable(DramaEdition edition, VodTitle title) =>
      edition.matches(title) &&
      title.episodes.every(
        (e) => e.routes.any((r) {
          final uri = Uri.tryParse(r.url);
          return uri != null &&
              uri.scheme == 'https' &&
              uri.host.isNotEmpty &&
              RegExp(r'\.(?:m3u8|mp4)$', caseSensitive: false).hasMatch(uri.path);
        }),
      );

  Future<VodTitle?> find(DramaEdition ed, Iterable<VodSource> sources, {int? episode}) async {
    final stations = sources.where((s) => s.searchable && s.cms).toList();
    if (stations.isEmpty || _cancelled || ed.poster < 0) return null;
    final answer = _done;
    var responded = false, hadEdition = false;
    var cursor = 0;
    final span = Trial.start('video', 'search');
    Future<void> worker() async {
      while (!_cancelled && !answer.isCompleted && cursor < stations.length) {
        final site = stations[cursor++];
        final job = VodBoxSearch(
          read: _read,
          roundBudget: const Duration(seconds: 5),
          siteTimeout: const Duration(seconds: 5),
        );
        _jobs.add(job);
        try {
          await for (final batch in job.search(
            [site],
            ed.name,
            confirmed: ConfirmedWork(ed.name, const [], ed.year, true),
          )) {
            if (_cancelled || answer.isCompleted) return;
            responded |= batch.titles.isNotEmpty || batch.completed > batch.failed;
            for (final title in batch.titles) {
              if (!playable(ed, title)) continue;
              hadEdition = true;
              if (episode != null && !await _sample(title, episode)) continue;
              if (_cancelled || answer.isCompleted) return;
              answer.complete(title);
              return;
            }
          }
        } on Exception {
          // Keep the other stations alive.
        } finally {
          job.cancel();
          _jobs.remove(job);
        }
      }
    }

    unawaited(
      Future.wait([for (var i = 0; i < 3; i++) worker()]).then<void>(
        (_) {
          if (!answer.isCompleted) answer.complete(null);
        },
        onError: (Object error) {
          if (!answer.isCompleted) answer.completeError(error);
        },
      ),
    );
    var status = 'error';
    try {
      final result = await answer.future.timeout(const Duration(seconds: 8), onTimeout: () => null);
      unavailable = !responded || (hadEdition && result == null);
      status =
          _cancelled
              ? 'cancel'
              : result == null
              ? unavailable
                  ? 'error'
                  : 'skip'
              : 'ok';
      return _cancelled ? null : result;
    } finally {
      cancel();
      span.end(status: status);
    }
  }

  Future<Work?> resolve(LivingLibrary library, DramaCard card, int episode, bool Function() valid) async {
    final owner = library.member;
    bool current() => valid() && owner == library.member && !library.kids;
    if (!current()) return null;
    final cached = card.work == null ? null : library.resolve(card.work!);
    final ed = card.edition;
    if (!library.networkSearch) return null;
    if (ed.poster < 0 ||
        (cached?.online?.episodes.elementAtOrNull(episode)?.routes.any((r) => r.url.startsWith('private:')) ?? false) ||
        library.providers.every((s) => !s.searchable || !s.cms)) {
      return cached;
    }
    final hit = await find(ed, library.providers, episode: episode);
    if (!current() || !library.networkSearch) return null;
    if (hit != null) {
      final store = VodLibrary(owner);
      bool allowed() => current() && library.networkSearch;
      final saved = await store.editSources(() {
        if (!allowed() ||
            !store.sources.any(
              (s) =>
                  s.searchable &&
                  s.cms &&
                  (hit.origins.containsKey(s.id) || hit.id.startsWith('${s.id}:')) &&
                  library.providers.any((old) => old.id == s.id && old.address == s.address && old.searchable),
            )) {
          return false;
        }
        return store.retainSearch([hit]);
      });
      if (!allowed() || !saved) return null;
      await library.refreshPublic(active: allowed);
      if (!allowed()) return null;
      final selected = library.resolve(Work.result(hit));
      if (selected?.online != null && ed.matches(selected!.online!)) return selected;
    }
    return cached == null ? null : library.resolve(cached);
  }
}
