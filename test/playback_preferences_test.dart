import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_plan.dart';
import 'package:ghosten_player/pages_tv/living/cinema_quality.dart';
import 'package:ghosten_player/pages_tv/living/playback_preferences.dart';
import 'package:ghosten_player/pages_tv/living/quark_api.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:video_player/player.dart';

MediaTrack track(String type, String name, String id, {bool supported = true}) =>
    MediaTrack.fromJson({'type': type, 'name': name, 'id': id, 'supported': supported, 'selected': false});

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const vault = MethodChannel('living/vault');
  final data = <String, String>{};
  final first = VodEpisode('S01E01', 'private:q.alpha.a', primary: '4K 粤语');
  final next = VodEpisode(
    '第1季 第2集',
    'private:q.beta.b',
    primary: '普通话 1080P',
    alternatives: const [VodRoute('4K 粤语', 'private:q.alpha.b')],
  );
  final other = VodEpisode('第2季 第1集', 'private:q.alpha.c');
  Future<PlaybackPreferences> open([String member = 'viewer A', String work = 'secret film']) async {
    final prefs = PlaybackPreferences(member, work);
    await prefs.load();
    return prefs;
  }

  setUp(() {
    data.clear();
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return data[call.arguments];
      if (call.method == 'delete') data.remove(call.arguments);
      if (call.method == 'write') {
        final args = call.arguments as Map;
        data[args['key'] as String] = args['value'] as String;
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(vault, null));

  test('only opted-in manual picks cross episodes; profile, work and seasons stay isolated', () async {
    final prefs = await open();
    final group = prefs.forEpisode(first)!;
    group.selectTrack('audio', track('audio', '粤语 - secret', 'old'));
    group.selectTrack('video', track('video', '1920 × 1080', 'old'));
    group.selectTrack('sub', track('sub', '简体中文', 'old'));
    group.selectVersion(first.routes.first, CinemaQuality.fingerprint(first.routes.first));
    await prefs.flush();
    expect(data, isEmpty);
    expect(prefs.forEpisode(next)!.match('audio', [track('audio', '粤语', 'b')]), isNull);
    group.remember(true);
    await prefs.flush();
    expect(data.keys.single.length, lessThanOrEqualTo(96));
    for (final raw in ['viewer', 'secret', 'private:', 'alpha', '粤语', '简体', 'old', '1920']) {
      expect(data.toString(), isNot(contains(raw)));
    }
    final fresh = await open();
    final picks = fresh.forEpisode(next)!;
    expect(picks.enabled, isTrue);
    expect(picks.match('audio', [track('audio', '普通话', 'old'), track('audio', 'Cantonese', 'new')])?.id, 'new');
    expect(picks.match('sub', [track('sub', '繁体', 'old'), track('sub', 'zh-Hans', 'new')])?.id, 'new');
    expect(picks.match('video', [track('video', '4K', 'old'), track('video', '1080p', 'new')])?.id, 'new');
    expect(fresh.forEpisode(other)!.enabled, isFalse);
    expect(fresh.forEpisode(VodEpisode('预告', 'test')), isNull);
    expect((await open('viewer B')).forEpisode(first)!.enabled, isFalse);
    expect((await open('viewer A', 'different')).forEpisode(first)!.enabled, isFalse);
    picks.remember(false);
    await fresh.flush();
    expect((await open()).forEpisode(first)!.enabled, isFalse);
    expect(data, isEmpty);
  });

  test(
    'unsupported, missing, duplicate and ambiguous tracks keep defaults; captions can be disabled explicitly',
    () async {
      final prefs = await open();
      final group = prefs.forEpisode(first)!..remember(true);
      group.selectTrack('audio', track('audio', '日语', '1'));
      group.selectTrack('sub', null);
      await prefs.flush();
      final nextChoice = (await open()).forEpisode(next)!;
      expect(nextChoice.match('sub', [track('sub', '英文', '2')]), (id: null));
      for (final candidates in [
        [track('audio', '普通话', '1')],
        [track('audio', '日语', '2', supported: false)],
        [track('audio', '日语', '2'), track('audio', '国语', '2')],
        [track('audio', 'ja', '2'), track('audio', 'Japanese', '3')],
        [track('audio', '日语', 'null')],
      ]) {
        expect(nextChoice.match('audio', candidates), isNull);
      }
    },
  );

  test('preflight favors manual edition after reorder, keeps fallback, and respects verified resume', () async {
    final prefs = await open();
    final group = prefs.forEpisode(first)!..remember(true);
    group.selectVersion(first.routes.first, CinemaQuality.fingerprint(first.routes.first));
    await prefs.flush();
    final choices = (await open()).forEpisode(next)!;
    final quality = CinemaQuality('viewer');
    final used = <String>[];
    final plan = CinemaPlan(
      next,
      quality,
      (r, t) async {
        used.add(r.url);
        return QuarkStream(r.url, const {});
      },
      valid: () => true,
      preflight: true,
      preferences: choices,
    );
    addTearDown(plan.cancel);
    await plan.prepare();
    expect(plan.index, 1);
    expect((await plan.open())!.url, next.routes[1].url);
    expect(used, [next.routes[1].url]);
    expect(plan.advance(unsupported: true), isTrue);
    expect(plan.index, 0);
    expect(quality.order(next, preferences: choices).first, 0);
    expect(next.position, 0);
    final resumed = VodEpisode(
      'S01E02',
      next.routes.first.url,
      primary: next.routes.first.name,
      alternatives: [next.routes[1]],
      position: 45000,
      duration: 120000,
    );
    expect(CinemaQuality('viewer').order(resumed, preferences: choices).first, 0);
    expect(choices.enabled, isTrue);
    expect(CinemaQuality('viewer').order(next, preferences: choices).first, 1);
  });
}
