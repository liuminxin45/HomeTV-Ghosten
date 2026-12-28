import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../components/setting.dart';
import 'settings_update.dart';

class SettingsAboutPage extends StatelessWidget {
  const SettingsAboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingPage(title: AppLocalizations.of(context)!.settingsItemInfo, child: const SettingsUpdate());
  }
}
