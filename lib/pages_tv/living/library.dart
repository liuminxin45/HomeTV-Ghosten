import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cinema_catalog.dart';
import 'cinema_metadata.dart';
import 'episode_inventory.dart';
import 'initials.dart';
import 'legacy_index.dart';
import 'naming_index.dart' show NamingIndex, tag;
import 'naming_progress.dart';
import 'open_feed.dart';
import 'quark_api.dart';
import 'quark_store.dart';
import 'release_visuals.dart';
import 'search_provider.dart';
import 'visual_feed.dart';
import 'vod_library.dart';
import 'work_identity.dart' show catalogWorkTitle;

export 'visual_feed.dart' show cachedVisualFile;

part 'watching.dart';
part 'work_visuals.dart';

@immutable
final class Work {
  factory Work.result(VodTitle title) => Work._subscription(title);
  Work._subscription(VodTitle title, {Map<String, String>? metadata})
    : info = metadata ?? title.info,
      online = title,
      privatePath = null,
      id = 'subscription:${title.id}',
      title = title.name,
      original = title.series ? 'SERIES' : 'CINEMA',
      _initials = '',
      _readings = [InitialsIndex(title.name), for (final a in title.aliases) InitialsIndex(a)],
      year = int.tryParse(title.year) ?? int.tryParse(metadata?['year'] ?? '') ?? 0,
      genre = metadata?['genre'] ?? (title.category.isEmpty ? (title.series ? '剧集' : '电影') : title.category),
      description =
          metadata?['description'] ??
          (title.description.isNotEmpty
              ? title.description
              : title.series
              ? '按确定查看选集。'
              : '按确定查看影片详情。'),
      image = metadata?['poster'] ?? title.poster ?? '',
      asset = '',
      isMusic = false;

  // The path stays in the private search view. It is never a public id,
  // preference key, thumbnail URL or network query.
  const Work.private(this.title, this.privatePath, this.description, int index)
    : info = const {},
      online = null,
      id = 'private:$index',
      original = '',
      _readings = const [],
      _initials = '',
      year = 0,
      genre = '网盘',
      image = '',
      asset = '',
      isMusic = false;
  const Work._(
    this.id,
    this.title,
    this.original,
    this._initials,
    this.year,
    this.genre,
    this.description,
    String cover, {
    this.isMusic = false,
  }) : _readings = const [],
       info = const {},
       online = null,
       privatePath = null,
       image = 'assets/living/$cover',
       asset = 'assets/living/$id.${isMusic ? 'm4a' : 'mp4'}';

  // A metadata tile is never a player input and never creates a library episode.
  Work.discovery(
    String key,
    this.title,
    this.original,
    this.year,
    this.genre,
    this.description,
    this.image,
    String hero,
  ) : id = 'discover:$key',
      _initials = '',
      _readings = const [],
      info = {'hero': hero},
      online = null,
      privatePath = null,
      asset = '',
      isMusic = false;
  bool get isDiscovery => id.startsWith('discover:');
  Work mergedResult(VodTitle title) => Work._subscription(title, metadata: info.isEmpty ? null : info);

  final String? privatePath;
  final VodTitle? online;
  final Map<String, String> info;
  String get displayTitle => _display(title);
  String get edition =>
      displayTitle == title
          ? ''
          : _versionSuffix.firstMatch(title)?.group(0)?.replaceFirst(RegExp(r'^\s*-\s*'), '').trim() ?? '';
  String get summary => _synopsis(description);
  bool get _wideSample => image.startsWith('assets/living/') && !image.startsWith('assets/living/role-');
  String get posterArt =>
      isDiscovery
          ? image
          : online == null || _wideSample
          ? ''
          : _safeVisual(image);
  String get landscape => online == null || _wideSample ? image : _safeVisual(info['landscape'] ?? info['backdrop']);
  String get backdrop =>
      isDiscovery
          ? info['hero']!
          : online == null
          ? image
          : _safeVisual(info['hero'] ?? (info['catalog'] == 'TVmaze' ? info['backdrop'] : null));
  String get clearLogo => _safeVisual(info['clearLogo']);
  List<String> get castNames => (info['actors'] ?? '')
      .split(_actorSplit)
      .map((n) => n.trim())
      .where(
        (n) =>
            n.isNotEmpty &&
            n.length <= 54 &&
            !const {'未知', '暂无', '无', 'null', '...', '…'}.contains(n) &&
            !RegExp(r'(:|www\.|[<>{}\x00-\x1f]|提取码|二维码|加群|公众号|添加微信)', caseSensitive: false).hasMatch(n),
      )
      .toSet()
      .toList(growable: false);

  String characterFor(String actor) {
    final part = info['character.$actor']?.trim() ?? '';
    if (part.isEmpty ||
        part == actor ||
        part.length > 96 ||
        RegExp(r'(:|www\.|[<>{}\x00-\x1f]|提取码|二维码|加群|公众号|添加微信)', caseSensitive: false).hasMatch(part)) {
      return '';
    }
    return part;
  }

  String episodeStill(int season, int number) => _safeVisual(info['still.$season.$number']);
  String actorPhoto(String name) => _safeVisual(info['actor.$name']);
  String get episodeLabel => online != null && online!.series ? _episodeText(online!, info) : '';

  String get ratingLabel =>
      info['ratingSource'] != null &&
              !_sourceRating.hasMatch(info['ratingSource']!) &&
              (double.tryParse(info['rating'] ?? '') ?? 0) > 0 &&
              (double.tryParse(info['rating'] ?? '') ?? 0) <= 10
          ? '${info['ratingSource']} ${info['rating']} 分'
          : '';
  VodEpisode? get current => online?.episodes.elementAtOrNull(online!.last);
  bool get continuing => current != null && current!.watched && online!.resumeIndex != online!.last;
  String get caption =>
      (online?.hasUpdate ?? false)
          ? '更新 ${online!.newCount} 集'
          : year > 0
          ? '$year'
          : (online?.series ?? false)
          ? episodeLabel
          : '电影';
  final String id;
  final String title;
  final String original;
  final String _initials;
  final List<InitialsIndex> _readings;
  String get initials => _readings.firstOrNull?.primary ?? _initials;
  bool matchesKey(String key) =>
      _readings.isEmpty
          ? _initials.contains(key) || matchesInitials(title, key)
          : _readings.any((entry) => entry.contains(key));
  final int year;
  final String genre;
  final String description;
  final String image;
  final String asset;
  final bool isMusic;
  String? get movie => switch (id) {
    'charge' => 'https://upload.wikimedia.org/wikipedia/commons/7/7a/Charge_-_Blender_Open_Movie-full_movie.webm',
    'coffeerun' =>
      'https://upload.wikimedia.org/wikipedia/commons/3/3f/Coffee_Run_-_Blender_Open_Movie-full_movie.webm',
    'spring' => 'https://upload.wikimedia.org/wikipedia/commons/a/a5/Spring_-_Blender_Open_Movie.webm',
    'wingit' => 'https://upload.wikimedia.org/wikipedia/commons/3/38/WING_IT%21_-_Blender_Open_Movie-full_movie.webm',
    'bunny' => 'https://media.w3.org/2010/05/bunny/movie.mp4',
    'tearsofsteel' => 'https://download.blender.org/demo/movies/ToS/tears_of_steel_720p.mov',
    _ => null,
  };
  bool get hasClip => !isDiscovery && online == null && id != 'tearsofsteel';
  bool get childFriendly => const ['bunny', 'wingit', 'spring'].contains(id);
}

const _films = [
  Work._('sintel', '辛特尔', 'Sintel', 'xte', 2010, '奇幻冒险', '为了找回失踪的幼龙，辛特尔独自踏上穿越雪山的旅程。', 'sintel.png'),
  Work._('spring', '春', 'Spring', 'c', 2019, '奇幻冒险', '牧羊女孩和她的小狗越过冰封的山谷，唤醒沉睡的古老精灵。', 'spring.png'),
  Work._('charge', '电荷', 'Charge', 'dh', 2022, '科幻动作', '能源即将耗尽，一个父亲潜入机器人看守的巨型工厂。', 'charge.png'),
  Work._('wingit', '飞向太空', 'Wing It!', 'fxtk', 2023, '科幻喜剧', '一只猫和一条狗共用一艘飞船，航行计划很快就乱了套。', 'wingit.jpg'),
  Work._('coffeerun', '咖啡快跑', 'Coffee Run', 'kfkp', 2020, '动画剧情', '一杯咖啡勾起往日恋情，城市的街道变成了一场回忆里的追逐。', 'coffeerun.png'),
  Work._('bunny', '大雄兔', 'Big Buck Bunny', 'dxt', 2008, '动画喜剧', '一只温柔的大兔子在林间散步，三只捣蛋鬼打破了午后的宁静。', 'bunny.jpg'),
  Work._(
    'tearsofsteel',
    '钢铁之泪',
    'Tears of Steel',
    'gtzl',
    2012,
    '科幻短片',
    '为了阻止机器人毁灭世界，一群科学家尝试重现一段往事。',
    'tearsofsteel.png',
  ),
];

const _music = [
  Work._('dawn', '晨雾', 'Morning Mist', 'cw', 0, '轻音乐', '柔和的晨间旋律', 'spring.png', isMusic: true),
  Work._('orbit', '环行', 'Orbit', 'hx', 0, '电子', '在星轨间漫游', 'singularity.webp', isMusic: true),
  Work._('rain', '雨后', 'After Rain', 'yh', 0, '氛围', '听雨声渐渐远去', 'charge.png', isMusic: true),
];

final _catalog = {
  for (final work in [..._films, ..._music]) work.id: work,
};
final _whitespace = RegExp(r'\s+');
String _normalize(String value) => value.toLowerCase().replaceAll(_whitespace, '');

class LivingLibrary extends ChangeNotifier implements LocalSearchProvider<Work> {
  LivingLibrary(this._prefs);

  // Only bundled IDs belong in this namespace. Each future private library
  // needs its own source and account scope, even if item IDs overlap.
  static const _memberKey = 'living.profile';
  static const _peopleKey = 'living.people';
  String? _unlocked;
  String get member {
    final name = _prefs.getString(_memberKey) ?? '家庭';
    return _unlocked ?? (protected(name) ? '家庭' : name);
  }

  static const _vault = MethodChannel('living/vault');
  String _pinKey(String name) => 'adult.pin.${base64Url.encode(utf8.encode(name)).replaceAll('=', '')}';
  bool protected(String name) => _prefs.getBool(_pinKey(name)) ?? false;
  Future<String?> readPin(String name) => _vault.invokeMethod<String>('read', _pinKey(name));
  Future<void> setPin(String name, String? pin) async {
    if (name == '家庭' || name == '儿童' || !members.contains(name)) throw ArgumentError('请选择个人档案');
    final key = _pinKey(name);
    if (pin == null) {
      await _vault.invokeMethod<void>('delete', key);
      await _prefs.remove(key);
    } else {
      if (!RegExp(r'^\d{4}$').hasMatch(pin)) throw ArgumentError('请使用四位数字');
      await _vault.invokeMethod<void>('write', {'key': key, 'value': pin});
      if (member == name) _unlocked = name;
      await _prefs.setBool(key, true);
    }
  }

  final _progress = ValueNotifier<NamingProgress?>(null);
  ValueListenable<NamingProgress?> get namingProgress => _progress;
  void reportNames(NamingIndex index, AiConnection connection) {
    if (kids || index.member != member) return;
    final progress = ProgressCounter();
    index.items.values.forEach(progress.add);
    _progress.value = progress.snapshot(connection);
  }

  Map<String, int> get metadataStats {
    final owned = agentWorks.where((w) => _cinema?.hasPrivate(w.online!) ?? false).toList();
    return {
      'privateWorks': owned.length,
      'posters': owned.where((w) => w.posterArt.isNotEmpty).length,
      'landscapes': owned.where((w) => w.landscape.isNotEmpty).length,
      'logos': owned.where((w) => w.clearLogo.isNotEmpty).length,
      'missingArt': owned.where((w) => w.posterArt.isEmpty && w.landscape.isEmpty && w.backdrop.isEmpty).length,
      'backdrops': owned.where((w) => w.backdrop.isNotEmpty).length,
      'details': owned.where((w) => w.info['description']?.isNotEmpty ?? false).length,
    };
  }

  final prepared = <String>{};
  void setPrepared(Set<String> next) {
    if (setEquals(prepared, next)) return;
    prepared
      ..clear()
      ..addAll(next);
    notifyListeners();
  }

  List<Work> get agentWorks => kids ? const [] : _online.values.toList(growable: false);
  void _watchChanged() => notifyListeners();
  bool get personalized => !kids && (_prefs.getBool('$_scope.recommend') ?? true);
  Future<void> togglePersonalized() async {
    if (kids) return;
    await _prefs.setBool('$_scope.recommend', !personalized);
    notifyListeners();
  }

  bool get networkSearch => !kids && (_prefs.getBool('$_scope.network') ?? true);
  Future<void> toggleNetwork() async {
    clearQueries();
    if (kids) return;
    await _prefs.setBool('$_scope.network', !networkSearch);
    _revision++;
    notifyListeners();
  }

  CinemaBook? _ledger;
  CinemaBook get book => _ledger ??= CinemaBook(member);
  List<Duration> choices(VodTitle title, int episode) => _cinema?.choices(title, episode) ?? [];
  Future<QuarkStream> openRoute(VodRoute route, {QuarkTicket? ticket}) {
    final file = _cinema?.privateFiles[route.url];
    if (file == null || kids) throw StateError('资源不再可用');
    return file.key.startsWith('dav.') ? LegacyIndex.open(member, file) : QuarkIndex.open(member, file, ticket: ticket);
  }

  Future<void> setSkip(Work work, int intro, int ending) async {
    final data = _cinema;
    final title = resolve(work)?.online;
    if (kids || data == null || title == null || !title.series || !data.groups.containsKey(title.id)) {
      throw StateError('当前剧集已不可用');
    }
    final key = data.idFor(title);
    final before = (title.introSeconds, title.endingSeconds);
    _generation++;
    data.book.setSkip(key, intro, ending);
    try {
      await data.book.save();
    } on Object {
      data.book.setSkip(key, before.$1, before.$2);
      rethrow;
    }
    if (data != _cinema) return;
    title.introSeconds = intro.clamp(0, 300);
    title.endingSeconds = ending.clamp(0, 300);
    notifyListeners();
  }

  Future<void> recordCinema(VodTitle title, int index, int route, Duration position, Duration total) async {
    final profile = member;
    final data = _cinema;
    if (kids || data == null || total <= Duration.zero || position.isNegative) return;
    // A newly responding site may become the primary id while playback
    // continues. Keep the same edition, episode and route or decline the write.
    final current =
        data.titles.where((t) => t.id == title.id).firstOrNull ??
        data.titles.where((t) => data.idFor(t) == CinemaProjection.keyOf(title)).singleOrNull;
    if (current == null || !data.groups.containsKey(current.id)) return;
    final selection = CinemaProjection.remap(title, current, index, route);
    if (selection == null || selection.route == null) return;
    title = current;
    index = selection.episode;
    route = selection.route!;
    _generation++;
    final ledger = data.book;
    final episode = title.episodes[index];
    final choice = episode.routes[route];
    final file = data.privateFiles[choice.url];
    final slot = data.episodeFor(title, index);
    if (choice.url.startsWith('private:') && file == null) return;
    ledger.mark(data.idFor(title), slot, position, total, file: file?.key);
    if (position > Duration.zero) _afterPlayback(data, title, index);
    await ledger.save();
    if (profile != member) return;
    if (file != null) {
      if (file.key.startsWith('dav.')) {
        await LegacyIndex.record(profile, file, position, total);
      } else {
        await QuarkIndex.record(profile, file, position, total);
      }
    } else {
      final store = VodLibrary(profile);
      await store.editSources(() {
        if (profile != member) return false;
        for (final original in VodBox.merge(store.online)) {
          if (!(data.sources[title.id] ?? []).any((t) => t.id == original.id)) continue;
          final updated = VodBox.retain(store.sources, original);
          final location = CinemaProjection.remap(title, updated, index, route);
          if (location == null || location.route == null) continue;
          final i = location.episode;
          final target = updated.episodes[i];
          target.route = location.route!;
          target.position = position.inMilliseconds;
          target.duration = total.inMilliseconds;
          updated.last = i;
          updated.updatedAt = DateTime.now().millisecondsSinceEpoch;
          updated.seenEpisodes = updated.episodes.length;
          return true;
        }
        return false;
      });
    }
  }

  bool get kids => member == '儿童';
  List<String> get members => ['家庭', ...?_prefs.getStringList(_peopleKey), '儿童'];
  String get _scope => member == '家庭' ? 'living.bundled.v1' : 'living.person.$member.v1';
  String get _savedKey => '$_scope.saved';
  String get _recentKey => '$_scope.recent';
  static const _motionKey = 'living.ui.motion';
  final SharedPreferences _prefs;
  // Public subscriptions are projections of the member's encrypted VOD
  // record. Never copy their URLs, history or IDs into bundled preferences.
  Map<String, Work> _online = const {};
  List<Work> _subRecent = const [];
  List<Work> _subSaved = const [];
  Map<String, List<Work>> _groups = const {};
  Map<String, List<Work>> get groups => kids ? const {} : _groups;
  List<VodSource> _subscriptions = const [];
  List<VodSource> get providers => kids ? const [] : _subscriptions;
  int _generation = 0;
  int _revision = 0;
  int get catalogRevision => _revision;
  Object? _searchOwner;
  int _searchRevision = -1;
  bool isSearchUpdate(SearchSession<Work>? job) =>
      job != null && _searchRevision == _revision && identical(_searchOwner, job.identity);

  // Only the selected detail may use this immediate, in-memory snapshot.
  // Shelves, search and other profiles continue to see the committed catalogue.
  final _previews = Expando<({String member, Future<void> ready})>();
  void previewSearch(Work item, Future<void> ready) {
    _previews[item] = (member: member, ready: ready);
    ready.whenComplete(() {
      if (identical(_previews[item]?.ready, ready)) _previews[item] = null;
    });
  }

  Future<void>? pendingSearch(Work item) {
    final preview = _previews[item];
    return preview != null && preview.member == member && networkSearch ? preview.ready : null;
  }

  Work? resolve(Work item) {
    if (item.online == null || pendingSearch(item) != null) return item;
    return _online[item.id] ??
        _online.values
            .where(
              (w) => w.online!.origins.containsValue(item.online!.id) || CinemaProjection.same(w.online!, item.online!),
            )
            .firstOrNull;
  }

  @override
  void dispose() {
    _revision++;
    _generation++;
    _progress.dispose();
    super.dispose();
  }

  static const moonUrl = 'https://upload.wikimedia.org/wikipedia/commons/5/59/Le_Voyage_dans_la_lune_(1902).webm';
  Future<void> attachOpenEdition(bool Function() valid) async {
    if (!valid() || !networkSearch) return;
    final key = '$_scope.moon1902';
    if (!await _prefs.setBool(key, true)) throw StateError('save');
    if (valid()) await refreshPublic(active: valid);
  }

  Future<void> refreshPublic({SearchSession<Work>? search, Work? preview, bool Function()? active}) async {
    if (kids) return;
    final profile = member;
    final request = ++_generation;
    bool current() => request == _generation && profile == member && (active?.call() ?? true);
    final store = VodLibrary(profile);
    await store.loadSources();
    final snapshot = store.online.toList();
    final sources = [...store.sources];
    if (networkSearch && (_prefs.getBool('$_scope.moon1902') ?? false)) {
      final archive = VodSource.parse(
        jsonEncode({
          'name': 'Wikimedia Commons',
          'titles': [
            {
              'id': 'moon1902',
              'name': '月球旅行记',
              'year': '1902',
              'category': '电影',
              'url': moonUrl,
              'description': '乔治·梅里爱的科幻短片，天文学家乘炮弹前往月球。',
            },
          ],
        }),
        address: 'https://commons.wikimedia.org/wiki/File:Le_Voyage_dans_la_lune_(1902).webm',
        id: 'open34',
      );
      sources.add(archive);
      snapshot.addAll(archive.titles);
    }
    if (!current()) return;
    if (_artwork?.member != profile) _artwork = CinemaMetadata(profile);
    final ledger = _ledger ?? CinemaBook(profile);
    if (_ledger == null) await ledger.load();
    final count = ProgressCounter();
    final files = await QuarkIndex.read(profile, onOwnedName: count.add);
    final legacy = await LegacyIndex.read(profile);
    if (!current()) return;
    final private = files.isNotEmpty || legacy.isNotEmpty;
    final artwork = _artwork!;
    if (private) await artwork.load();
    if (_visuals == null && (_prefs.getBool(_visualKey(profile)) ?? false) && current()) {
      final cache = VisualFeed();
      try {
        await cache.restore(await _vault.invokeMethod<String>('read', _visualKey(profile)));
      } on Object {
        // A missing encrypted pointer does not prevent booting from packaged art.
      }
      if (current()) _visuals = cache;
    }
    if (!current()) return;
    _ledger = ledger;
    final combined = await CinemaProjection.compose(ledger, snapshot, [...files, ...legacy]);
    if (!current()) return;
    if (!identical(ledger, combined.book)) {
      if (combined.book.dirty) {
        ledger.rows
          ..clear()
          ..addAll(combined.book.rows);
        ledger.dirty = true;
      }
      combined.book = ledger;
    }
    if (ledger.dirty) await ledger.save();
    if (!current()) return;
    _cinema = combined;
    _subscriptions = sources;
    _projectWatching(combined);
    if (ledger.dirty) await ledger.save();
    if (!current()) return;
    if (preview != null) _previews[preview] = null;
    _project(combined.titles, search: search);
    _progress.value = count.snapshot(_progress.value?.connection ?? AiConnection.waiting);
    notifyListeners();
    // Don't delay the first shelf or read the private vault for subscriptions.
    if (!private && !artwork.hasSeries && snapshot.any((t) => t.series)) {
      await artwork.loadSeries();
      if (!current() || !artwork.hasSeries) return;
      if (combined.titles.any((t) => t.series && artwork.packaged(t) != null)) {
        _project(combined.titles, search: search);
        notifyListeners();
      }
    }
  }

  VisualFeed? _visuals;
  bool get moreVisuals => _visuals?.more ?? false;
  String _visualKey(String profile) => 'visuals.v1.${tag(profile)}';

  Future<void> syncVisuals(ReadVisual read, {required bool Function() active}) async {
    final data = _cinema;
    final generation = _generation;
    final profile = member;
    bool current() => active() && !kids && generation == _generation && member == profile && data == _cinema;
    if (data == null || !current()) return;
    final wanted = <String, VodTitle>{};
    for (final w in _online.values) {
      if (w.online case final title? when _readState(title)?['infoId'] == null) {
        if (w.info['source.catalog'] case final id?) wanted[id] = title;
      }
    }
    final feed = _visuals ??= VisualFeed();
    final old = feed.snapshot;
    if (!await feed.sync(read, wanted, active: current) || !current()) return;
    _project(data.titles);
    notifyListeners();
    if (old != feed.snapshot) {
      final key = _visualKey(profile);
      try {
        await _vault.invokeMethod<void>('write', {'key': key, 'value': feed.snapshot});
        await _prefs.setBool(key, true);
      } on Object {
        // Only the in-memory projection changes if persistent storage is full.
      }
    }
  }

  Map<String, String> _displayInfo(VodTitle title) {
    final info = _infoFor(title);
    if (title.episodes.any((e) => e.routes.any((r) => r.url == moonUrl))) {
      info['poster'] = 'assets/living/moon-face.jpg';
      info['hero'] = 'assets/living/moon-scene.jpg';
      info['director'] = '乔治·梅里爱';
    }
    if (!kids && _readState(title)?['infoId'] == null) _visuals?.apply(title, info);
    return info;
  }

  void _project(List<VodTitle> titles, {SearchSession<Work>? search}) {
    _revision++;
    _searchOwner = search?.identity;
    if (search != null) _searchRevision = _revision;
    final works =
        titles
            .where((t) => t.episodes.isNotEmpty && t.last >= 0 && t.last < t.episodes.length)
            .map((t) => Work._subscription(t, metadata: _displayInfo(t)))
            .toList();
    _online = {for (final work in works) work.id: work};
    _hasPrivate = works.any(
      (w) => (_cinema?.hasPrivate(w.online!) ?? false) && _cinema?.shelfExclusions[w.online!.id] == null,
    );
    final sampleSources =
        _subscriptions.where((s) => s.bundled || openFeeds.containsValue(s.address)).map((s) => s.id).toSet();
    _demoIds = {
      for (final work in works)
        if (!(_cinema?.hasPrivate(work.online!) ?? false) &&
            ((work.online!.origins.isNotEmpty && work.online!.origins.keys.every(sampleSources.contains)) ||
                work.image.startsWith('assets/living/') && work._wideSample))
          work.id,
    };
    _subRecent =
        works.where((w) => w.current!.duration > 0 || w.current!.position > 0 || _state(w)?['manual'] != null).toList()
          ..sort((a, b) => b.online!.updatedAt.compareTo(a.online!.updatedAt));
    _subSaved = works.where((w) => w.online!.favorite).toList();
    works.removeWhere((w) => !_inBrowse(w) || (_cinema?.sources[w.online!.id]?.isEmpty ?? false));
    if (works.isEmpty) {
      _groups = const {};
      return;
    }
    final day = DateTime.now();
    final start = DateTime.utc(day.year, day.month, day.day).difference(DateTime.utc(2020)).inDays % works.length;
    final daily = [for (var i = 0; i < works.length && i < 20; i++) works[(start + i) % works.length]];
    final groups = <String, List<Work>>{'今日推荐': daily};
    for (final w in works) {
      final key = switch (w.genre) {
        final g when g.contains('少儿') || g.contains('儿童') => '少儿',
        final g when g.contains('动漫') || g.contains('动画') => '动漫',
        final g when g.contains('综艺') => '综艺',
        final g when g.contains('纪录') => '纪录片',
        _ => w.online!.series ? '电视剧' : '电影',
      };
      final group = groups.putIfAbsent(key, () => []);
      if (group.length < 30) group.add(w);
    }
    groups.removeWhere((key, items) => key != '今日推荐' && items.length == works.length);
    // Keep the category order stable even when an upstream feed reorders titles.
    _groups = {
      for (final label in const ['今日推荐', '电影', '电视剧', '动漫', '综艺', '少儿', '纪录片'])
        if (groups[label] case final items?) label: items,
    };
  }

  bool get largeText => !kids && (_prefs.getBool('$_scope.largeText') ?? false);
  bool get showLive => !kids && (_prefs.getBool('$_scope.showLive') ?? true);
  Future<void> toggleLargeText() => _toggleView('largeText', largeText);
  Future<void> toggleLive() => _toggleView('showLive', showLive);

  Future<void> _toggleView(String flag, bool current) async {
    if (kids) return;
    final write = _prefs.setBool('$_scope.$flag', !current);
    notifyListeners();
    await write;
  }

  // Only a keyboard submit can add an entry. No voice, proposed title,
  // file query or private profile data is written to disk.
  final _terms = <String>[];
  String? _termsOwner;
  List<String> get recentQueries => _termsOwner == member && !kids ? List.unmodifiable(_terms) : const [];
  void clearQueries() {
    _termsOwner = null;
    _terms.clear();
  }

  void submittedText(String input) {
    if (_termsOwner != member) clearQueries();
    final term = input.trim();
    if (kids || term.isEmpty || term.length > 40 || RegExp(r'[:/\\@?=&\x00-\x1f]').hasMatch(term)) return;
    _termsOwner = member;
    _terms.remove(term);
    _terms.insert(0, term);
    if (_terms.length > 5) _terms.removeLast();
  }

  bool get motion => _prefs.getBool(_motionKey) ?? true;

  Future<void> toggleMotion() async {
    final write = _prefs.setBool(_motionKey, !motion);
    notifyListeners();
    await write;
  }

  Future<void> switchMember(String name) async {
    if (name.trim().isEmpty || name.length > 12) throw ArgumentError('姓名长度无效');
    if (!members.contains(name)) {
      if (members.length >= 8) throw StateError('成员已满');
      await _prefs.setStringList(_peopleKey, [...?_prefs.getStringList(_peopleKey), name]);
    }
    clearQueries();
    _unlocked = protected(name) ? name : null;
    await _prefs.setString(_memberKey, protected(name) ? '家庭' : name);
    _progress.value = null;
    _ledger = null;
    _cinema = null;
    _hasPrivate = false;
    _demoIds = const {};
    _artwork = null;
    _visuals = null;
    _metadata.clear();
    _generation++;
    _subscriptions = const [];
    _project([]);
    notifyListeners();
  }

  Future<void> clearHistory() async {
    clearQueries();
    if (!kids && (_subRecent.isNotEmpty || book.rows.isNotEmpty)) {
      await VodLibrary.clearPublicHistory(member);
      await QuarkStore.clearHistory(member);
      await LegacyIndex.clearHistory(member);
      book.clearHistory();
      for (final row in book.rows.values.cast<Map<String, dynamic>>()) {
        final watch = row['watch'] as Map<String, dynamic>?;
        watch?.remove('watched');
        watch?.remove('manual');
        watch?.remove('hidden');
      }
      await book.save();
      await refreshPublic();
    }
    for (final item in _catalog.values) {
      await _prefs.remove('$_scope.position.${item.id}');
      await _prefs.remove('$_scope.length.${item.id}');
      await _prefs.remove('$_scope.last.${item.id}');
      await _prefs.remove('$_scope.hidden.${item.id}');
      await _prefs.remove('$_scope.watched.${item.id}');
    }
    await _prefs.remove(_recentKey);
    notifyListeners();
  }

  // The sample switch affects presentation only. Never clear stored playback or subscriptions.
  bool get showSamples => !kids && (_prefs.getBool('$_scope.samples') ?? false);
  bool get hasPrivateLibrary => !kids && _hasPrivate;
  bool _hasPrivate = false;
  Set<String> _demoIds = const {};
  bool _inBrowse(Work w) =>
      kids || w.isMusic || !hasPrivateLibrary || showSamples || (w.online != null && !_demoIds.contains(w.id));
  Future<void> toggleSamples() async {
    if (kids) return;
    final profile = member;
    await _prefs.setBool('$_scope.samples', !showSamples);
    if (member != profile) return;
    if (_cinema case final data?) _project(data.titles);
    notifyListeners();
  }

  List<Work> get films =>
      kids
          ? _films.where((work) => work.childFriendly).toList()
          : hasPrivateLibrary && !showSamples
          ? const []
          : _films;
  List<Work> get music => kids ? const [] : _music;
  // The built-in sample and the subscription's full feature may have
  // different running times. Keep both playback records, and a single card.
  Work? bundledClip(Work work) {
    if (work.online == null) return work.hasClip ? work : null;
    if (work.online!.series || work.year == 0) return null;
    return films.where((f) => f.title == work.title && f.year == work.year && f.hasClip).firstOrNull;
  }

  List<Work> _unique(Iterable<Work> rows) {
    final workList = rows.toList();
    final features = {
      for (final w in workList)
        if (w.online != null && !w.online!.series && w.year > 0) (w.title, w.year),
    };
    final ids = <String>{};
    return [
      for (final w in workList)
        if (ids.add(w.id) && (w.online != null || w.isMusic || !features.contains((w.title, w.year)))) w,
    ];
  }

  List<Work> get shelfWorks {
    return _unique(
      [
        ...recent,
        ...favorites.where((w) => !w.isMusic),
        ...tracked,
        ..._online.values.where((w) => _cinema?.hasPrivate(w.online!) ?? false),
        ...films,
      ].where((w) => !w.isMusic && _inBrowse(w) && _cinema?.shelfExclusions[w.online?.id] == null),
    );
  }

  CinemaProjection? _cinema;
  final _metadata = <String, VodTitle>{};
  CinemaMetadata? _artwork;
  Map<String, dynamic> artworkReport(Work work) {
    final t = work.online;
    if (kids || t == null) return {};
    final inventory = EpisodeInventory.fromTitle(t, work.info);
    final pinned = metadataSelection(work);
    final status =
        pinned == ''
            ? 'hidden'
            : pinned != null
            ? 'pinned'
            : (_cinema?.hasPrivate(t) ?? false)
            ? null
            : 'public';
    return {
      if (status == null) ...?_artwork?.report(t) else 'artState': status,
      if (_cinema?.shelfExclusions[t.id] case final reason?) 'shelfReason': reason,
      'hasPoster': work.posterArt.isNotEmpty,
      'hasBackdrop': work.backdrop.isNotEmpty,
      'hasLandscape': work.landscape.isNotEmpty,
      'hasLogo': work.clearLogo.isNotEmpty,
      'hasCast': work.castNames.isNotEmpty,
      'hasStills': work.info.keys.any((k) => k.startsWith('still.')),
      'onShelf':
          _inBrowse(work) &&
          ((_cinema?.hasPrivate(t) ?? false) || saved(work) || following(work) || _subRecent.contains(work)) &&
          _cinema?.shelfExclusions[t.id] == null,
      'hasDetails': work.info['description']?.isNotEmpty ?? false,
      if (t.series) ...{
        'recorded': inventory.recorded,
        // Count the same numbered season slots as the detail rail, never
        // versions, specials, adjacent stills or the catalogue's full total.
        'matchedStills':
            {
              for (final ep in t.episodes)
                if (EpisodeInventory.numberOf(ep.name) case final slot?)
                  if (work.episodeStill(slot.season, slot.number).isNotEmpty) slot,
            }.length,
        if (inventory.total case final count?) 'episodeTotal': count,
        if (inventory.updated case final n?) 'episodeUpdated': n,
      },
    };
  }

  Future<void> updateArtwork(NamingIndex index, {required bool lookup, required bool Function() active}) async {
    final data = _cinema;
    final art = _artwork;
    final g = _generation;
    bool current() => active() && g == _generation && !kids && index.member == member && art?.member == member;
    if (data == null || art == null || !current()) return;
    final jobs = <MovieQuery, bool>{};
    for (final t in data.titles) {
      if (!data.hasPrivate(t) || _readState(t)?['infoId'] == '') continue;
      final q = CinemaMetadata.query(t);
      // Only this member's trusted work titles. Never pass a file, directory,
      // identifier or another member's shared media into the lookup client.
      var confirmed = false;
      for (final ep in t.episodes) {
        for (final route in ep.routes) {
          final f = data.privateFiles[route.url];
          if (f == null) continue;
          final item = index.items[f.key];
          if (item != null && item.available && item.canLookupTitle(q.title)) confirmed = true;
        }
      }
      jobs[q] = confirmed || (jobs[q] ?? false);
    }
    final changed = await art.update(jobs, lookup: lookup, active: current);
    if (current() && changed) {
      _project(data.titles);
      notifyListeners();
    }
  }

  List<Work> get favorites => _unique([..._subSaved, ..._readWorks(_savedKey)]);
  int lastViewed(Work w) => w.online?.updatedAt ?? _prefs.getInt('$_scope.last.${w.id}') ?? 0;

  String resumeLabel(Work w) {
    final t = w.online;
    final ep = t?.episodes.elementAtOrNull(t.resumeIndex);
    final elapsed = position(w).inMilliseconds;
    final length = w.current?.duration ?? _prefs.getInt('$_scope.length.${w.id}') ?? 0;
    return [
      if ((t?.series ?? false) && ep != null) ep.name,
      if (!w.continuing && elapsed > 0 && elapsed < length)
        length - elapsed < 60000
            ? '剩 ${((length - elapsed) / 1000).ceil()} 秒'
            : '剩 ${((length - elapsed) / 60000).ceil()} 分钟',
    ].join('  ·  ');
  }

  List<Work> get recent {
    final works = _unique([..._subRecent, ..._readWorks(_recentKey)]);
    final rank = {for (final (i, w) in works.indexed) w.id: i};
    final stamp = lastViewed;
    works.sort((a, b) {
      final order = stamp(b).compareTo(stamp(a));
      return order != 0 ? order : rank[a.id]!.compareTo(rank[b.id]!);
    });
    return works;
  }

  List<Work> _readWorks(String key) {
    final ids = _prefs.getStringList(key) ?? const <String>[];
    return [
      for (final id in ids.toSet())
        if (_catalog[id] case final work? when !kids || work.childFriendly) work,
    ];
  }

  // Snapshot-scoped weak keys keep the index independent from bookmark,
  // playback and focus changes. Replacing a work invalidates its text. An
  // artwork-only refresh reuses the same title and episodes. No warmup scan.
  final _localNames = Expando<String>();
  final _localInfo = Expando<String>();
  final _localEpisodes = Expando<String>();

  String _indexInfo(Work work, VodTitle title) => _normalize(
    [
      work.title,
      work.genre,
      title.year,
      work.description,
      ...[work.info['director'], work.info['actors'], work.info['genres']].whereType<String>(),
    ].join('\u0000'),
  );

  @override
  List<Work> search(String query) {
    final key = _normalize(query);
    if (key.isEmpty) return _unique([..._online.values, ...films, ...music]);
    if (key.contains('\u0000')) return [];
    final nameKey = VodBox.localQueryKey(key);
    const aliases = <String, String>{
      '科幻片': '科幻',
      '动画片': '动画',
      '适合孩子': '少儿',
      '小朋友': '少儿',
      '儿童': '少儿',
      '适合小朋友': '少儿',
      '搞笑': '喜剧',
      '太空': '太空',
      '电影': '短片',
      '歌曲': '音乐',
      '纯音乐': '音乐',
    };
    final term = aliases[key] ?? key;
    return _unique(
      [..._online.values, ...films, ...music].where((work) {
        if (work.online case final title?) {
          if (work.matchesKey(key)) return true;
          if (nameKey.isNotEmpty && (_localNames[title] ??= VodBox.localNames(title)).contains(nameKey)) return true;
          if (key == '电影') return !title.series;
          if (key == '剧集' || key == '电视剧') return title.series;
          if (key == '追剧') return following(work);
          if ((_localInfo[work] ??= _indexInfo(work, title)).contains(term)) return true;
          final labels = _localEpisodes[title] ??= _normalize(title.episodes.map((e) => e.name).join('\u0000'));
          return labels.contains(term);
        }
        if (term == '少儿') return work.childFriendly;
        if (term == '短片') return !work.isMusic;
        if (term == '音乐') return work.isMusic;
        if (work.matchesKey(key)) return true;
        final terms = [work.title, work.original, work.genre, work.id];
        return terms.any((value) => _normalize(value).contains(term)) ||
            (term.length >= 2 && work.description.contains(term));
      }),
    );
  }

  bool saved(Work item) =>
      item.online != null
          ? (_online[item.id]?.online?.favorite ?? false)
          : (_prefs.getStringList(_savedKey)?.contains(item.id) ?? false);

  Future<void> toggle(Work item) async {
    if (item.online case final title?) {
      if (kids || !_online.containsKey(item.id)) return;
      final data = _cinema;
      if (data == null) return;
      _generation++;
      final desired = !saved(item);
      final primary = data.sources[title.id]?.firstOrNull;
      if (primary != null && primary.favorite != desired) await VodLibrary.togglePublicFavorite(member, primary.id);
      if (_cinema != data) return;
      final watching = following(item);
      data.book.favorite(data.idFor(title), desired, title.episodes.length);
      if (title.series) _writable(item)['follow'] = watching;
      await data.book.save();
      await refreshPublic();
      return;
    }
    final items = _readWorks(_savedKey);
    if (!items.remove(item)) {
      items.insert(0, item);
    }
    final write = _prefs.setStringList(_savedKey, [for (final work in items) work.id]);
    notifyListeners();
    await write;
  }

  Duration position(Work item) =>
      item.current?.resume ??
      (watched(item, 0) ? Duration.zero : Duration(milliseconds: _prefs.getInt('$_scope.position.${item.id}') ?? 0));

  double progress(Work item) {
    if (watched(item, item.online?.last ?? 0)) return 0;
    if (item.current case final episode?) return episode.watched ? 0 : episode.progress;
    final total = _prefs.getInt('$_scope.length.${item.id}') ?? 0;
    return total > 0 ? (position(item).inMilliseconds / total).clamp(0.0, 1.0) : 0;
  }

  Future<void> record(Work item, Duration position, Duration total) async {
    final length = total.inMilliseconds;
    if (item.online != null || position.isNegative || length <= 0) {
      return;
    }
    // Players may report their final position a fraction before the end.
    final resume = position.inMilliseconds >= length - 700 ? 0 : position.inMilliseconds;
    final history = _readWorks(_recentKey);
    final lengthKey = '$_scope.length.${item.id}';
    final writes = [
      if (position > Duration.zero) ...[
        if (hidden(item)) _prefs.remove('$_scope.hidden.${item.id}'),
        _prefs.setBool('$_scope.watched.${item.id}', resume == 0 && position.inMilliseconds >= length - 700),
        _prefs.setInt('$_scope.last.${item.id}', DateTime.now().millisecondsSinceEpoch),
      ],
      if (history.firstOrNull != item)
        _prefs.setStringList(_recentKey, [
          item.id,
          for (final work in history)
            if (work != item) work.id,
        ]),
      if (_prefs.getInt(lengthKey) != length) _prefs.setInt(lengthKey, length),
      if (this.position(item).inMilliseconds != resume) _prefs.setInt('$_scope.position.${item.id}', resume),
    ];
    if (writes.isNotEmpty) {
      notifyListeners();
      await Future.wait(writes);
    }
  }
}
