import 'dart:convert';
import 'package:flutter/services.dart';
import 'agent_client.dart';
import 'library.dart';
import 'naming_index.dart';
import 'naming_progress.dart';
import 'quark_index.dart';

abstract final class LivingBackground {
  static Duration get nextDelay =>
      DateTime.now().isBefore(LivingAgent.fastUntil) ? const Duration(milliseconds: 1500) : const Duration(seconds: 15);
  static bool _busy = false;
  static String? _member;
  static int _epoch = -1;
  static NamingIndex? _index;
  static Future<void> sync(LivingLibrary lib, {required bool Function() active}) async {
    if (_busy || lib.kids || !active()) return;
    _busy = true;
    final member = lib.member;
    bool current() => active() && member == lib.member && !lib.kids;
    try {
      try {
        await QuarkIndex.refresh(member, active: current);
      } on Object {
        /* use last trusted snapshot */
      }
      if (!current()) return;
      final generation = QuarkIndex.changes.value;
      bool valid() => current() && generation == QuarkIndex.changes.value;
      if (_index == null || _member != member || _epoch != generation) {
        final files = await QuarkIndex.read(member, ownedOnly: true, includeMissing: true);
        if (!valid()) return;
        final index = await NamingIndex.load(
          member,
          files,
          lib.agentWorks.where((w) => !(w.online?.id.startsWith('cinema.') ?? true)).map((w) => w.title).toList(),
        );
        if (!valid()) return;
        final changed = await index.commit(active: valid);
        if (!valid()) return;
        _index = index;
        _member = member;
        _epoch = generation;
        if (changed) await lib.refreshPublic();
      }
      if (!valid()) return;
      final raw = await NamingIndex.storage.invokeMethod<String>('pair');
      if (!valid()) return;
      var lookup = false;
      final config = raw == null ? null : jsonDecode(raw) as Data;
      if (config != null && config['owner'] == member) {
        lookup = await LivingAgent.run(config, lib, _index!, valid);
      } else {
        lib.reportNames(_index!, AiConnection.disabled);
      }
      if (valid() && DateTime.now().isAfter(LivingAgent.fastUntil)) {
        await lib.updateArtwork(_index!, lookup: lookup, active: valid);
      }
    } on PlatformException {
      return;
    } finally {
      _busy = false;
    }
  }
}
