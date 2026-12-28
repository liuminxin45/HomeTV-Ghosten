import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'naming_index.dart';
import 'quark_api.dart';
import 'trial.dart';

part 'quark_scan.dart';
part 'quark_share.dart';
part 'quark_import.dart';

final class QuarkStoreError implements Exception {
  const QuarkStoreError(this.message);
  final String message;

  @override
  String toString() => message;
}

final class QuarkBookmark {
  const QuarkBookmark._(this.id, this.name, this.position, this.total);

  factory QuarkBookmark._decode(List<dynamic> row) => QuarkBookmark._(
    row[0] as String,
    row[1] as String,
    Duration(milliseconds: row[2] as int),
    Duration(milliseconds: row[3] as int),
  );

  final String id;
  final String name;
  final Duration position;
  final Duration total;

  List<Object> toJson() => [id, name, position.inMilliseconds, total.inMilliseconds];
}

final class QuarkBinding {
  QuarkBinding._(
    this._slot,
    this._version,
    this.id,
    this.name,
    this._session,
    this._alias,
    this._folderId,
    this._folderName,
    this._recent,
  );

  factory QuarkBinding._decode(String slot, String raw) {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    return QuarkBinding._(
      slot,
      data['version'] as int,
      data['id'] as String,
      data['name'] as String,
      data['session'] as String,
      data['alias'] as String,
      data['folderId'] as String,
      data['folderName'] as String,
      List.unmodifiable((data['recent'] as List<dynamic>).cast<List<dynamic>>().map(QuarkBookmark._decode)),
    );
  }

  final String _slot;
  final int _version;
  final String id;
  final String name;
  String _alias;
  String _session;
  String _folderId;
  String _folderName;
  List<QuarkBookmark> _recent;

  String get alias => _alias;
  String get session => _session;
  String get folderId => _folderId;
  String get folderName => _folderName;
  bool get expired => _session.isEmpty;
  String get label => alias.isEmpty ? name : alias;
  List<QuarkBookmark> get recent => _recent;

  bool _matches(QuarkBinding other) => _slot == other._slot && _version == other._version && id == other.id;

  void _update(QuarkBinding next) {
    _session = next.session;
    _alias = next.alias;
    _folderId = next.folderId;
    _folderName = next.folderName;
    _recent = next.recent;
  }

  // Private so jsonEncode(account) cannot accidentally serialize credentials.
  String _encode() => jsonEncode({
    'version': _version,
    'id': id,
    'name': name,
    'session': session,
    'alias': alias,
    'folderId': folderId,
    'folderName': folderName,
    'recent': recent,
  });
}

/// One encrypted index per viewer, with a separate vault entry per binding.
/// Slots change after removal. Versions change at each new authorization.
final class QuarkStore {
  QuarkStore(String member) : _key = 'quark.v1.${_encode(utf8.encode(member))}', _kids = member == '儿童';

  static const _vault = MethodChannel('living/vault');
  static const _historyLimit = 100;
  static final _random = Random.secure();
  final String _key;
  String get _turnKey => 'qi.turn.${tag(_key)}';
  final bool _kids;
  List<QuarkBinding> _accounts = const [];
  List<QuarkBinding> get accounts => _accounts;

  static String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
  static String _slot() => _encode(List.generate(16, (_) => _random.nextInt(256)));

  // Serialize across routes and stores, retaining no credentials in static state.
  static Future<void>? _pending;

  static Future<T> _serial<T>(Future<T> Function() operation) {
    final result = (_pending ?? Future<void>.value()).then((_) async {
      try {
        return await operation();
      } on QuarkStoreError {
        rethrow;
      } catch (_) {
        // Platform and parser exceptions can contain the value being processed.
        throw const QuarkStoreError('无法读取或保存电视上的网盘数据，请稍后再试');
      }
    });
    final pending = result.then<void>((_) {}, onError: (Object _) {});
    _pending = pending;
    return result.whenComplete(() {
      // Release the completed future and its zone when the queue drains.
      if (identical(_pending, pending)) _pending = null;
    });
  }

  Future<List<String>> _slots() async {
    if (_kids) return [];
    final raw = await _vault.invokeMethod<String>('read', _key);
    if (raw == null) return [];
    return (jsonDecode(raw) as List<dynamic>).cast<String>();
  }

  Future<List<QuarkBinding>> _read() async {
    final result = <QuarkBinding>[];
    for (final slot in await _slots()) {
      final raw = await _vault.invokeMethod<String>('read', '$_key.$slot');
      // A power loss between index and entry commits can leave an empty slot.
      if (raw != null) result.add(QuarkBinding._decode(slot, raw));
    }
    return result;
  }

  Future<void> _index(List<QuarkBinding> list) async {
    if (list.isEmpty) return _vault.invokeMethod<void>('delete', _key);
    await _vault.invokeMethod<void>('write', {'key': _key, 'value': jsonEncode(list.map((a) => a._slot).toList())});
  }

  Future<void> _write(QuarkBinding a) =>
      _vault.invokeMethod<void>('write', {'key': '$_key.${a._slot}', 'value': a._encode()});

  // Keep existing handles current only within the same authorization.
  void _publish(List<QuarkBinding> next) {
    for (final old in _accounts) {
      final index = next.indexWhere(old._matches);
      if (index < 0) {
        old._session = '';
        old._recent = const [];
      } else {
        old._update(next[index]);
        next[index] = old;
      }
    }
    _accounts = List.unmodifiable(next);
  }

  Future<void> load() => _serial(() async => _publish(await _read()));

  static Future<bool> bound(String member) => _serial(() async {
    final store = QuarkStore(member);
    for (final slot in await store._slots()) {
      if (await _vault.invokeMethod<bool>('contains', '${store._key}.$slot') ?? false) return true;
    }
    return false;
  });

  static Future<void> clearHistory(String member) => _serial(() async {
    final store = QuarkStore(member);
    for (final a in await store._read()) {
      if (a.recent.isEmpty) continue;
      a._recent = const [];
      await store._write(a);
    }
  });

  Future<QuarkBinding> bind(String id, String name, String session, {String? expectedId}) => _serial(() async {
    if (_kids) throw const QuarkStoreError('儿童档案无法连接网盘');
    if (id.trim().isEmpty || session.trim().isEmpty) throw const QuarkStoreError('未获得有效授权，请重新登录');
    if (expectedId != null && expectedId != id) throw const QuarkStoreError('登录的账号与原账号不同，请使用原账号');
    final list = await _read();
    final index = list.indexWhere((a) => a.id == id);
    final old = index < 0 ? null : list[index];
    if (expectedId != null) {
      if (old == null) throw const QuarkStoreError('账号已移除，请重新添加');
      final known = accounts.where((a) => a.id == expectedId).firstOrNull;
      if (known != null && !old._matches(known)) throw const QuarkStoreError('账号已重新授权，请刷新后再试');
    }
    final account = QuarkBinding._(
      old?._slot ?? _slot(),
      (old?._version ?? 0) + 1,
      id,
      name.trim().isEmpty ? '我的网盘' : name.trim(),
      session,
      old?.alias ?? '',
      old?.folderId ?? '0',
      old?.folderName ?? '全部文件',
      old?.recent ?? const [],
    );
    if (old == null) {
      // Reserve the slot first so a crash can never orphan a saved session.
      await _index([...list, account]);
      try {
        await _write(account);
      } catch (_) {
        await _index(list);
        rethrow;
      }
      list.add(account);
    } else {
      await _write(account);
      list[index] = account;
    }
    if (old != null) QuarkIndex._interrupt(old._slot);
    _publish(list);
    if (old != null) QuarkIndex._notify();
    return account;
  });

  Future<void> remove(QuarkBinding account) => _serial(() async {
    final list = await _read();
    final index = list.indexWhere(account._matches);
    if (index < 0) return _publish(list);
    await QuarkIndex._detach(account._slot);
    list.removeAt(index);
    if (list.length < 2) await QuarkIndex._delete(_turnKey);
    await _vault.invokeMethod<void>('delete', '$_key.${account._slot}');
    _publish(list);
    await _index(list);
  });

  Future<void> _edit(QuarkBinding account, void Function(QuarkBinding) update) => _serial(() async {
    final list = await _read();
    final active = list.where(account._matches).firstOrNull;
    if (active != null) {
      update(active);
      await _write(active);
    }
    _publish(list);
  });

  Future<void> refreshSession(QuarkBinding account, String session) => _edit(account, (a) {
    if (a.expired || a.session != account.session || session.trim().isEmpty) return;
    a._session = session;
  });

  Future<void> expire(QuarkBinding account) async {
    var changed = false;
    await _edit(account, (a) {
      if (a.session == account.session) {
        a._session = '';
        changed = true;
        QuarkIndex._interrupt(a._slot);
      }
    });
    if (changed) QuarkIndex._notify();
  }

  Future<void> rename(QuarkBinding account, String alias) => _edit(account, (a) => a._alias = alias.trim());

  Future<void> setFolder(QuarkBinding account, String folderId, String folderName) => _edit(account, (a) {
    if (folderId.trim().isEmpty) throw const QuarkStoreError('请选择有效的目录');
    a._folderId = folderId;
    a._folderName = folderId == '0' ? '全部文件' : folderName;
  });

  Future<void> record(QuarkBinding account, String fileId, String name, Duration position, Duration total) {
    if (fileId.trim().isEmpty || total <= Duration.zero || position.isNegative) return Future.value();
    final resume = position.inMilliseconds >= total.inMilliseconds - 700 ? Duration.zero : position;
    return _edit(account, (a) {
      a._recent = List.unmodifiable([
        QuarkBookmark._(fileId, name, resume, total),
        ...a.recent.where((b) => b.id != fileId).take(_historyLimit - 1),
      ]);
    });
  }

  Duration position(QuarkBinding account, String fileId) {
    final active = accounts.where(account._matches).firstOrNull;
    return active?.recent.where((b) => b.id == fileId).firstOrNull?.position ?? Duration.zero;
  }
}
