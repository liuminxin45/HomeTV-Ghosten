import 'dart:async';

import 'package:flutter/material.dart';
import 'agent_client.dart';
import 'art.dart';
import 'library.dart';
import 'naming_index.dart';
import 'voice_session.dart';

/// A task may outlive the microphone. No conversational state is written to disk.
final voiceResearch = VoiceResearch();

class VoiceResearch extends ChangeNotifier {
  String? _owner, _grant, _id;
  String? label;
  String? _answer;
  String _status = 'empty';
  int _token = 0;
  Timer? _hide;
  AgentTransport? _api;
  LivingLibrary? _lib;
  bool get pending => _status == 'pending';
  void Function(String)? speak;

  void _changed() {
    if (_lib?.member != _owner || _lib?.networkSearch != true || (_lib?.kids ?? true)) cancel();
  }

  void _show(String? msg) {
    _hide?.cancel();
    label = msg;
    if (msg != null && !pending) {
      _hide = Timer(const Duration(seconds: 12), () => _show(null));
    }
    notifyListeners();
  }

  Future<Data> status(LivingLibrary lib) async {
    if (_owner != lib.member ||
        _grant == null ||
        _grant != (await voicePair(lib.member))?['grantRef'] ||
        !lib.networkSearch ||
        lib.kids) {
      return {'status': 'empty'};
    }
    return {'status': _status, if (_answer != null) 'answer': _answer};
  }

  void cancel() {
    final api = _api;
    final id = _id;
    _token++;
    _id = null;
    _api = null;
    _lib?.removeListener(_changed);
    _lib = null;
    _grant = _owner = _answer = null;
    _status = 'cancelled';
    _show(null);
    if (api != null && id != null) unawaited(_cancel(api, id));
  }

  Future<void> _cancel(AgentTransport api, String id) async {
    try {
      await api.call('POST', 'research/cancel', {'id': id});
    } on Object {
      /* The PC also expires every unfinished request. */
    } finally {
      api.client.close(force: true);
    }
  }

  Future<Data> start(LivingLibrary lib, String question, bool Function() active) async {
    if (pending || !safeFragment(question) || lib.kids || !lib.networkSearch || !active()) return {'status': 'denied'};
    final owner = lib.member;
    final pair = await voicePair(owner);
    if (pair == null || !active() || pending || owner != lib.member) return {'status': 'denied'};
    cancel();
    final token = ++_token;
    _lib = lib;
    _owner = owner;
    lib.addListener(_changed);
    final api = _api = AgentTransport(pair);
    _grant = api.grant;
    _status = 'pending';
    _show('AI 正在查资料 · 约 1–2 分钟');
    unawaited(_run(token, api, owner, question));
    return {'status': 'pending'};
  }

  Future<void> _run(int token, AgentTransport api, String owner, String question) async {
    String? task;
    var finished = false;
    try {
      final flags = await api.capabilities();
      if (token != _token) return;
      if (flags['grantRef'] != api.grant || flags['movies35'] != true) throw const FormatException();
      final initial = await api.call('POST', 'research/start', {'question': question});
      task = initial['id'] as String;
      if (token != _token) {
        await _cancel(api, task);
        return;
      }
      _id = task;
      final start = Stopwatch()..start();
      while (token == _token && start.elapsed.inSeconds < 134) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (token != _token) return;
        if ((await voicePair(owner))?['grantRef'] != api.grant) {
          if (token == _token) cancel();
          return;
        }
        if (token != _token) return;
        final reply = await api.call('POST', 'research/poll', {'id': task});
        if (token != _token) return;
        if (reply['id'] != task) throw const FormatException();
        if (reply['status'] == 'pending') continue;
        if ((await voicePair(owner))?['grantRef'] != api.grant) {
          if (token == _token) cancel();
          return;
        }
        if (token != _token) return;
        finished = true;
        final text = reply['answer'];
        if (reply['status'] == 'done' && safeFragment(text, 120)) {
          _answer = text as String;
          _status = 'done';
          _show(text);
          speak?.call(text);
        } else if (reply['status'] == 'empty') {
          _status = 'empty';
          _show('暂未查到可靠资料');
        } else {
          throw const FormatException();
        }
        return;
      }
      throw TimeoutException('research');
    } on Object {
      if (token == _token) {
        _status = 'failed';
        _show('这次没查完，请稍后再试');
      }
    } finally {
      if (token == _token) {
        _api = null;
        _id = null;
        if (!finished && task != null) await _cancel(api, task);
        api.client.close(force: true);
      } else if (task == null) {
        api.client.close(force: true);
      }
    }
  }
}

class ResearchNotice extends StatelessWidget {
  const ResearchNotice({super.key, required this.library});
  final LivingLibrary library;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: voiceResearch,
    builder: (_, _) {
      final text = voiceResearch.label;
      if (text == null || library.kids || library.member != voiceResearch._owner || !library.networkSearch) {
        return const SizedBox.shrink();
      }
      return IgnorePointer(
        child: Align(
          alignment: Alignment.topCenter,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 690),
            margin: const EdgeInsets.only(top: 10),
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 18),
            decoration: BoxDecoration(color: const Color(0xf21c1d24), borderRadius: BorderRadius.circular(18)),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: type(13),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      );
    },
  );
}
