part of 'watch_hub.dart';

/// The TV alone owns this binding. It never enters the provider or PC payload.
typedef VoiceDestination = ({String member, String grant, String account});

/// One film or one exact episode. Reuse rescue/start, the paired vault,
/// transfer journal, poll/ack, and current household's first Quark account.
class VoiceSaves {
  VoiceSaves(this.hub);
  final WatchHub hub;

  Future<VoiceDestination?> destination(String? grant) async {
    final member = hub.lib.member;
    if (grant == null || grant.isEmpty || hub.lib.kids || !hub.lib.networkSearch) return null;
    final account = await QuarkIndex.saveDestination(member);
    if (account == null || member != hub.lib.member) return null;
    return (member: member, grant: grant, account: account);
  }

  String label(Data job) {
    final title = '《${job['title']}》';
    final part = job['episode'] == 0 ? '' : '第${job['season']}季第${job['episode']}集';
    final result = switch (job['state']) {
      'pending' => '正在找片，核实后保存到夸克',
      'indexed' => '已保存到夸克并加入影视库',
      'saved' || 'saved_unverified' => '已保存到夸克，正在核对片库',
      'duplicate' => '已有保存记录，未重复转存',
      'account_unavailable' => '夸克账号已变更或登录已失效',
      'no_space' => '夸克空间不足，未能保存',
      'cancel' || 'cancelled' => '已停止查找，已提交的保存会保留',
      'failed' || 'unavailable' => '本次查找未完成，请稍后再试',
      _ => _message(job['state']),
    };
    return '$title$part · $result';
  }

  Future<String> recent({bool cancel = false}) async {
    await hub._ensure();
    final epoch = hub._epoch;
    if (!await hub._paired(epoch)) return '请先连接家庭电脑';
    final items = hub._tasks.values.where((j) => j['voice'] == true && (!cancel || j['state'] == 'pending'));
    final newest = items.lastOrNull;
    if (newest == null) return cancel ? '没有正在找片的任务' : '还没有语音转存记录';
    if (cancel) {
      newest['state'] = 'cancel';
      await hub._save();
      if (hub._active(epoch)) hub._schedule(0);
    }
    return label(newest);
  }

  Future<String> submit(
    VoiceDestination binding,
    String title,
    int year,
    int season,
    int episode,
    bool Function() active,
  ) async {
    final lib = hub.lib;
    if (!active() ||
        lib.kids ||
        !lib.networkSearch ||
        lib.member != binding.member ||
        year < 1888 ||
        year > DateTime.now().year ||
        !safeFragment(title, 64) ||
        season < 0 ||
        season > 999 ||
        episode < 0 ||
        episode > 9999 ||
        (season == 0) != (episode == 0)) {
      return '请先确认片名和集数';
    }
    await hub._ensure();
    final epoch = hub._epoch;
    bool valid() =>
        active() &&
        hub._active(epoch) &&
        lib.networkSearch &&
        hub._owner == binding.member &&
        hub._pair?['grantRef'] == binding.grant;
    if (!valid()) return '请先连接家庭电脑';
    final key = tag(['voice', hub._scope, binding.account, title, year, season > 0]);
    final lock = tag([key, season, episode, true]);
    if (!hub._pending.add(lock)) return '正在提交，请稍候';
    final span = Trial.start('rescue', 'request');
    var outcome = 'skip';
    try {
      final existing =
          hub._tasks.values
              .where(
                (v) =>
                    v['work'] == key &&
                    v['season'] == season &&
                    v['episode'] == episode &&
                    const {
                      'pending',
                      'indexed',
                      'saved',
                      'saved_unverified',
                      'duplicate',
                      'cancel',
                    }.contains(v['state']),
              )
              .lastOrNull;
      if (existing != null) return label(existing);
      return await hub._pc(epoch, (api, caps) async {
        if (!valid()) return '已取消';
        if (caps['rescue29'] != true || caps['importShares'] != true || caps['movies35'] != true) {
          return '请先在家庭电脑开启找片与夸克转存权限';
        }
        if (await QuarkIndex.saveDestination(binding.member) != binding.account || !valid()) return '夸克账号已变更，请重新确认';
        final body = <String, dynamic>{
          'ref': 'w_${key.substring(0, 32)}',
          'title': title,
          'year': year,
          'season': season,
          'episode': episode,
          'save': true,
        };
        final result = await api.call('POST', 'rescue/start', body, null, span.trace);
        final id = result['id'];
        if (result['status'] != 'pending' || id is! String || !RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) {
          throw const FormatException();
        }
        if (!valid()) {
          // No job in the TV vault means no possible transfer, even if the
          // paired computer already began a public, read-only search.
          if (hub._active(epoch) && !hub._tasks.containsKey(id)) {
            try {
              await api.call('POST', 'rescue/cancel', {'id': id});
            } on Object {
              /* expires independently */
            }
          }
          return '已取消';
        }
        final old = hub._tasks[id];
        if (old != null) return old['work'] == key ? label(old) : '已有查找任务，请稍后再试';
        final job = <String, dynamic>{
          ...body,
          'voice': true,
          'destination': binding.account,
          'work': key,
          'id': id,
          'since': _now,
          'state': 'pending',
        };
        hub._tasks[id] = job;
        hub._trialJobs[job] = Trial.start('rescue', 'complete', trace: span.trace);
        await hub._save();
        if (hub._active(epoch)) hub._schedule(0);
        outcome = 'ok';
        return label(job);
      });
    } on Object catch (error) {
      outcome = Trial.failure(error);
      return '连接家庭电脑失败，请稍后重试';
    } finally {
      hub._pending.remove(lock);
      span.end(status: outcome);
    }
  }
}
