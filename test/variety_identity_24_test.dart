import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_catalog.dart';
import 'package:ghosten_player/pages_tv/living/quark_index.dart';
import 'package:ghosten_player/pages_tv/living/variety_identity.dart';

const labels = ['2026-12-12 第10期上', '2026-12-13 第10期下', '2026-12-13 第10期下纯享·xx', '2026-12-15 第10期还有加更'];
IndexedVideo file(String label, {String show = '现在就出发', String hint = '', String manual = '', String extra = ''}) =>
    IndexedVideo(
      key: '$label$extra',
      name: '$label$extra.mp4',
      folders: ['来自：分享', show],
      hintTitle: hint,
      overrideTitle: manual,
    );
void main() {
  test('dated programme groups by date and segment, not by issue alone', () {
    final files = [for (final label in labels) file(label), file(labels.first, extra: ' 1080p')];
    final book = CinemaBook('家庭');
    final p = CinemaProjection(book)..build([], files);
    final t = p.titles.single;
    expect(t.name, '现在就出发');
    expect(t.episodes.map((e) => e.name), labels);
    expect(t.episodes.first.routes, hasLength(2));
    for (int i = 0; i < 4; i++) {
      book.mark(
        p.idFor(t),
        p.episodeFor(t, i),
        Duration(seconds: i + 5),
        const Duration(minutes: 5),
        file: files[i].key,
      );
    }
    final again = CinemaProjection(book)..build([], files.reversed.toList());
    expect(again.titles.single.episodes.map((e) => e.name), labels);
    expect(
      {for (final e in again.titles.single.episodes) e.name: e.position},
      {for (final (i, label) in labels.indexed) label: (i + 5) * 1000},
    );
    expect(varietyPart(files.first)!.season, isNull);
    expect(LocalMovie.parse(file(labels.first, show: '现在就出发 第四季'))!.title, '现在就出发 第4季');
    expect(varietyPart(file(labels.first, show: '视频', hint: '现在就出发'))!.title, '现在就出发');
  });
  test('do not guess another show, overwrite edits or discard older standalone bookmarks', () {
    final raw = file(labels[0]);
    for (final f in [
      file(labels[0], show: '我的私人目录'),
      file(labels[0], hint: '奔跑吧'),
      file('2026-02-31 第10期上'),
      file('2026-12-12 第10期上预告'),
      file(labels.first, manual: '我的节目'),
      raw.withNaming({'locked': true, 'title': '我改的'}),
    ]) {
      expect(varietyPart(f), isNull);
    }
    final book = CinemaBook('家庭');
    const id = '["20261212第10期上",false,"",""]';
    book.favorite(id, true, 1);
    book.mark(id, (0, 0, ''), const Duration(seconds: 45), const Duration(minutes: 5), file: raw.key);
    final p = CinemaProjection(book)..build([], [
      for (final label in labels) file(label).withNaming({'title': label, 'season': 0, 'episode': 0}),
    ]);
    expect(p.titles, hasLength(2));
    expect(p.titles.firstWhere((t) => t.favorite).episodes.single.position, 45000);
    expect(p.titles.firstWhere((t) => t.name == '现在就出发').episodes, hasLength(3));
  });
}
