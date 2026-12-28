import 'dart:convert';

// Official public catalogues only. No login, script, proxy or custom headers.
const _nasa = 'https://images-api.nasa.gov/search?q=solar%20system&media_type=video&page_size=20';
const _blender = 'https://video.blender.org/api/v1/video-channels/blender_open_movies/videos?count=100';
const _cast = 'https://storage.googleapis.com/cpe-sample-media/content.json';

const openFeeds = <String, String>{'星空影院 · NASA': _nasa, 'Blender 开放电影': _blender, 'Google Cast 试映': _cast};

/// Match exact picker URLs. Intersect known film IDs with live catalogue items,
/// excluding ads, trailers, and new uploads without verified playback URLs.
String normalizeOpenFeed(String text, String address) {
  if (!openFeeds.containsValue(address)) return text;
  final data = jsonDecode(text);
  if (data is! _Record) throw const FormatException('公开片单暂时无法读取。');
  final titles = switch (address) {
    _nasa => _space(data),
    _blender => _animation(data),
    _cast => _screenings(data),
    _ => const <_Record>[],
  };
  if (titles.isEmpty) throw const FormatException('公开片单暂时没有可用的影片，请稍后再试。');
  final name = openFeeds.entries.firstWhere((entry) => entry.value == address).key;
  return jsonEncode({'name': name, 'titles': titles});
}

typedef _Record = Map<String, dynamic>;

Iterable<_Record> _records(Object? rows) => rows is List<dynamic> ? rows.whereType<_Record>().take(100) : const [];

const _spaceFilms = {
  'GSFC_20170905_Solar_m12639_System': ('太阳系的边界在哪里', '跟随旅行者号向外飞行，看看太阳风在哪里遇见星际空间。'),
  'GSFC_20130710_IBEX_m11306_Heliotail': ('太阳系也有尾巴', '星际边界探测器绘出太阳系身后看不见的长尾。'),
  'GSFC_20190522_M13212_NSL': ('太阳系的风暴', '从地球到其他行星，科学家怎样追踪风暴？'),
  '298_MU69': ('飞越太阳系的过去', '新视野号飞越遥远的小天体，寻找太阳系形成时的线索。'),
  'GSFC_20130516_OSIRIS-REx_m10793_Overview': ('小行星采样之旅', '探测器如何靠近小行星贝努并带回样本？'),
  'GSFC_20121017_LynnCarter_m11113_Profile': ('行星科学家的一天', '跟随行星科学家琳恩·卡特，认识雷达探索行星的工作。'),
  'GSFC_20190422_M13191_NSL03': ('奇妙的地球', '从太空观察我们共同的家园。'),
};

// The selected IDs have both MP4 profiles in NASA's per-video collection.json.
List<_Record> _space(_Record data) {
  final collection = data['collection'];
  if (collection is! _Record) return [];
  final available = <String, String>{};
  for (final item in _records(collection['items'])) {
    for (final row in _records(item['data'])) {
      final id = row['nasa_id'];
      final date = row['date_created'];
      if (id is! String || !_spaceFilms.containsKey(id) || row['media_type'] != 'video') continue;
      available[id] = date is String ? RegExp(r'^\d{4}').stringMatch(date) ?? '' : '';
    }
  }
  final result = <_Record>[];
  for (final entry in _spaceFilms.entries) {
    final id = entry.key;
    if (!available.containsKey(id)) continue;
    final prefix = 'https://images-assets.nasa.gov/video/$id/$id';
    // Two timeouts on the Heliotail small rendition. Its mobile edition is playable.
    final fallback = id == 'GSFC_20130710_IBEX_m11306_Heliotail' ? 'mobile' : 'small';
    result.add({
      'id': id,
      'name': entry.value.$1,
      'description': 'NASA · ${entry.value.$2}',
      'category': '纪录片',
      'year': available[id],
      'poster': '$prefix~large.jpg',
      'url': '$prefix~medium.mp4',
      'alternatives': [
        {'name': '流畅', 'url': '$prefix~$fallback.mp4'},
      ],
    });
  }
  return result;
}

// In the older PeerTube archive the media key equals the video UUID. These
// editions have 720p and 480p MP4 renditions. Do not assume this for new uploads.
const _films = {
  '264ff760-803e-430e-8d81-15648e904183': ('特工 327：理发店行动', '2017', '特工走进理发店，迎接他的却是一场意外追逐。'),
  'fb70d459-48d2-4db5-adba-813c84f9200a': ('羊驼历险记 2', '2013', '为了吃到围栏外的一片嫩草，小羊驼想尽了办法。'),
  '64222c8a-c4c7-4b3b-9850-7fb2078edcf6': ('半杯水', '2015', '两个意见相反的艺术评论家在画廊中狭路相逢。'),
  '7b2eff2a-35f2-4403-9d88-d0dd6e4b5ba1': ('小狗的日常', '2017', '一条小狗、一张沙发和一个总是滚走的球。'),
  '23f3ef79-15dc-44c5-aa45-cf92e78a4509': ('羊驼历险记 3', '2016', '羊驼和企鹅一起盯上了一颗红果子。'),
  '3d95fb3d-c866-42c8-9db1-fe82f48ccb95': ('春', '2019', '牧羊女孩走进冰封的山谷，唤醒春天。'),
  'ff8fe61b-026f-4f07-b66b-2a790d6f6ab1': ('咖啡快跑', '2020', '一杯咖啡让往日记忆在城市里飞奔。'),
  'bf1f3fb5-b119-4f9f-9930-8e20e892b898': ('大雄兔', '2008', '悠闲的大兔子遭遇了森林里的三个捣蛋鬼。'),
  'cccc3e60-0291-4ecc-aa56-39b2e2c7d0d5': ('大象之梦', '2006', '两名旅人进入一台复杂的巨型机器。'),
  '0eb052d0-fd51-43e6-aa33-ecdbf77a5d40': ('辛特尔', '2010', '女孩穿越冰雪与荒原，寻找失踪的幼龙。'),
  '8533ea43-4271-4a57-9694-e9d0b35e1aa1': ('钢铁之泪', '2012', '科学家试图在未来的阿姆斯特丹阻止机器人。'),
  'f507dfdc-e73e-45a4-9778-d758cbe1ce96': ('宇宙洗衣店', '2015', '一只孤独的羊意外获得了体验另一种生活的机会。'),
};

_Record _film(String id) {
  final film = _films[id]!;
  return {
    'id': id,
    'name': film.$1,
    'year': film.$2,
    'description': 'Blender · ${film.$3}',
    'category': film.$1 == '钢铁之泪' ? '科幻电影' : '动画电影',
  };
}

List<_Record> _animation(_Record data) {
  final available = <String, _Record>{};
  for (final row in _records(data['data'])) {
    final id = row['uuid'];
    if (id is String && row['nsfw'] != true && row['isLive'] != true) available[id] = row;
  }
  final result = <_Record>[];
  for (final id in _films.keys) {
    final row = available[id];
    if (row == null) continue;
    final image = row['previewPath'];
    final prefix = 'https://video.blender.org/object-storage/web_videos/$id';
    result.add({
      ..._film(id),
      if (image is String && RegExp(r'^/lazy-static/thumbnails/[a-f0-9-]+\.(jpg|png|webp)$').hasMatch(image))
        'poster': 'https://video.blender.org$image',
      'url': '$prefix-720.mp4',
      'alternatives': [
        {'name': '流畅 480p', 'url': '$prefix-480.mp4'},
      ],
    });
  }
  return result;
}

String? _googleAsset(Object? value, String suffix) =>
    value is String &&
            value.startsWith('https://storage.googleapis.com/cpe-sample-media/content/') &&
            !value.contains('..') &&
            !value.contains(RegExp(r'[\s\\?#%]')) &&
            value.endsWith(suffix)
        ? value
        : null;

List<_Record> _screenings(_Record data) {
  const movies = {
    'bbb': 'bf1f3fb5-b119-4f9f-9930-8e20e892b898',
    'sintel': '0eb052d0-fd51-43e6-aa33-ecdbf77a5d40',
    'ed': 'cccc3e60-0291-4ecc-aa56-39b2e2c7d0d5',
    'tos': '8533ea43-4271-4a57-9694-e9d0b35e1aa1',
  };
  final results = <_Record>[];
  for (final entry in movies.entries) {
    final movie = data[entry.key];
    if (movie is! _Record) continue;
    final mp4 = _googleAsset(movie['prog'], '.mp4');
    if (mp4 == null) continue;
    final streams = movie['stream'];
    final hls =
        streams is _Record ? _googleAsset(streams['hls_ts'], '.m3u8') ?? _googleAsset(streams['hls'], '.m3u8') : null;
    results.add({
      ..._film(entry.value),
      'id': entry.key,
      'poster': _googleAsset(movie['poster'], '.png'),
      'url': mp4,
      if (hls != null)
        'alternatives': [
          {'name': '自适应', 'url': hls},
        ],
    });
  }
  return results;
}
