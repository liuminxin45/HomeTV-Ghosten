import 'dart:async';

import 'package:flutter/material.dart';

import '../../const.dart';
import '../../l10n/app_localizations.dart';
import '../components/setting.dart';
import '../utils/lan_updates.dart';

/// The same controls stay available if the media service cannot start.
class SettingsUpdate extends StatefulWidget {
  const SettingsUpdate({super.key});

  @override
  State<SettingsUpdate> createState() => _SettingsUpdateState();
}

class _SettingsUpdateState extends State<SettingsUpdate> with WidgetsBindingObserver {
  LanUpdate? _status;
  String? _pending;
  Timer? _timer;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    } else {
      _timer?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    if (_pending != null) unawaited(LanUpdate.cancel(manual: true));
    super.dispose();
  }

  Future<void> _refresh() async {
    final generation = _generation;
    final status = await LanUpdate.status();
    if (mounted && generation == _generation) _show(status);
  }

  void _show(LanUpdate status) {
    _timer?.cancel();
    setState(() => _status = status);
    if (status.busy && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      _timer = Timer(const Duration(seconds: 1), _refresh);
    }
  }

  Future<void> _run(String message, Future<LanUpdate> Function() operation) async {
    if (_pending != null || (_status?.busy ?? false)) return;
    _generation++;
    _timer?.cancel();
    setState(() => _pending = message);
    final result = await operation();
    if (!mounted) return;
    _generation++;
    _pending = null;
    _show(result);
  }

  @override
  Widget build(BuildContext context) {
    final state = _status;
    final busy = _pending != null || (state?.busy ?? false);
    final available = state != null && state.available;
    final version = state?.version ?? '';
    final message = _pending ?? state?.message ?? '';
    return ListView(
      padding: const EdgeInsets.only(left: 12, right: 12, top: 12, bottom: 32),
      children: [
        ButtonSettingItem(
          autofocus: true,
          title: Text(available ? '下载并安装' : AppLocalizations.of(context)!.checkForUpdates),
          subtitle: Text(message.isEmpty ? '通过家庭局域网更新' : message),
          trailing:
              busy ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)) : null,
          onTap: () {
            if (available) {
              _run('正在下载并校验…', () => LanUpdate.install(manual: !state.supported));
            } else {
              _run('正在检查更新…', () => LanUpdate.check(automatic: false));
            }
          },
        ),
        if (state?.needsConfirmation ?? false)
          ButtonSettingItem(
            title: const Text('手动安装'),
            subtitle: const Text('在系统安装器中确认更新'),
            onTap: () => _run('正在下载并校验…', () => LanUpdate.install(manual: true)),
          ),
        if (state != null && state.supported)
          SwitchSettingItem(
            title: const Text('自动更新'),
            value: state.enabled,
            onChanged: (enabled) => _run('正在保存…', () => LanUpdate.setEnabled(enabled)),
          ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              const Divider(),
              Text('$appName  ${version.isEmpty ? appVersion : version}'),
              if (state != null && state.server.isNotEmpty)
                Text('更新服务器  ${state.server}', style: Theme.of(context).textTheme.bodySmall),
              Text('构建 ${state?.code ?? ''}  ·  $buildDate', style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ],
    );
  }
}
