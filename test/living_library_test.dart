import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late SharedPreferences prefs;
  late LivingLibrary library;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    library = LivingLibrary(prefs);
  });

  tearDown(() => library.dispose());

  Future<void> reopen() async {
    library.dispose();
    await prefs.reload();
    library = LivingLibrary(prefs);
  }

  test('available clips and public online films, in home order', () {
    expect(library.films.map((work) => work.id), [
      'sintel',
      'spring',
      'charge',
      'wingit',
      'coffeerun',
      'bunny',
      'tearsofsteel',
    ]);
    expect(library.music.map((work) => work.id), ['dawn', 'orbit', 'rain']);
    expect(library.music.map((work) => work.image), [
      'assets/living/spring.png',
      'assets/living/singularity.webp',
      'assets/living/charge.png',
    ]);
    for (final work in library.films) {
      expect(work.isMusic, isFalse);
      if (work.hasClip) expect(work.asset, 'assets/living/${work.id}.mp4');
      if (work.movie != null) expect(Uri.parse(work.movie!).scheme, 'https');
    }
    for (final work in library.music) {
      expect(work.isMusic, isTrue);
      expect(work.asset, 'assets/living/${work.id}.m4a');
    }
  });

  test('search handles Chinese, mixed-case English, pinyin initials and genres', () {
    expect(library.search('   '), [...library.films, ...library.music]);
    expect(library.search('咖啡').single.original, 'Coffee Run');
    expect(library.search('  Big BUCKbunny ').single.title, '大雄兔');
    expect(library.search('F X t K').single.title, '飞向太空');
    expect(library.search('cw').single.title, '晨雾');
    expect(library.search('科幻').map((work) => work.title), ['电荷', '飞向太空', '钢铁之泪']);
    expect(library.search('Agent 327'), isEmpty);
  });

  test('favorites persist across reopen and can be removed independently', () async {
    final film = library.films.first;
    final track = library.music.last;
    var changes = 0;
    library.addListener(() => changes++);
    await library.toggle(film);
    await library.toggle(track);
    expect(changes, 2);
    await reopen();
    expect(library.saved(film), isTrue);
    expect(library.favorites, [track, film]);
    await library.toggle(film);
    await reopen();
    expect(library.saved(film), isFalse);
    expect(library.favorites, [track]);
    expect(library.recent, isEmpty);
  });

  test('resume survives reopen, history is most recent first and completion resets resume', () async {
    final film = library.films.first;
    final track = library.music.first;
    const total = Duration(seconds: 100);
    await library.record(film, const Duration(seconds: 5), total);
    await library.record(track, const Duration(seconds: 33), total);
    await library.record(film, const Duration(milliseconds: 12500), total);
    await reopen();
    expect(library.recent, [film, track]);
    expect(library.position(film), const Duration(milliseconds: 12500));
    expect(library.progress(film), 0.125);
    await library.record(film, const Duration(milliseconds: 99500), total);
    await reopen();
    expect(library.position(film), Duration.zero);
    expect(library.progress(film), 0);
    expect(library.recent, [film, track]);
    expect(library.position(track), const Duration(seconds: 33));
    expect(library.favorites, isEmpty);
  });

  test('invalid player readings cannot erase valid progress or add history', () async {
    final item = library.films.first;
    const total = Duration(minutes: 1);
    await library.record(item, const Duration(seconds: -1), total);
    expect(library.recent, isEmpty);
    await library.record(item, const Duration(seconds: 15), total);
    await library.record(item, Duration.zero, Duration.zero);
    expect(library.progress(item), 0.25);
  });

  test('overlapping IDs in other sources and stale bundled IDs stay isolated', () async {
    final film = library.films.first;
    await prefs.setStringList('living.nas.v1.saved', ['sintel']);
    await prefs.setStringList('living.cloud.v1.recent', ['sintel']);
    await prefs.setInt('living.cloud.v1.position.sintel', 3000);
    await prefs.setStringList('living.bundled.v1.saved', ['missing', 'nas:sintel']);
    await prefs.setStringList('living.bundled.v1.recent', ['cloud:sintel', 'spring', 'spring']);
    await reopen();
    expect(library.favorites, isEmpty);
    expect(library.recent, [library.films[1]]);
    expect(library.position(film), Duration.zero);
    expect(library.search('missing'), isEmpty);
    await library.toggle(film);
    await library.record(film, const Duration(seconds: 2), const Duration(seconds: 15));
    await reopen();
    expect(library.favorites, [film]);
    expect(library.recent, [film, library.films[1]]);
    expect(prefs.getStringList('living.nas.v1.saved'), ['sintel']);
    expect(prefs.getStringList('living.cloud.v1.recent'), ['sintel']);
    expect(prefs.getInt('living.cloud.v1.position.sintel'), 3000);
    expect(prefs.getStringList('living.bundled.v1.saved'), ['sintel']);
    expect(prefs.getStringList('living.bundled.v1.recent'), ['sintel', 'spring']);
    for (final key in prefs.getKeys()) {
      expect(prefs.get(key).toString(), isNot(contains('://')));
      expect(prefs.get(key).toString(), isNot(contains('assets/')));
    }
  });
}
