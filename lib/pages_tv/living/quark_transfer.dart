part of 'quark_api.dart';

const _noSpace = QuarkFailure('夸克网盘空间不足', noSpace: true);
final _quotaText = RegExp(
  r'(?:容量|空间|空間|存储)(?:已|将|不|剩余|剩餘|存储|容量|可用|即将|空间|用量|额度|用尽|的){0,5}(?:不足|已满|已滿|用完|超出|耗尽|满了|不够)|capacity limit|insufficient (?:storage|space)|no space left',
  caseSensitive: false,
);

void _checkSpace(_Object data, [int depth = 0]) {
  for (final field in const [
    'code',
    'err_code',
    'error_code',
    'errno',
    'errcode',
    'task_err_code',
    'task_error_code',
  ]) {
    if (_number(data[field]) == 32003) throw _noSpace;
  }
  for (final field in const [
    'message',
    'msg',
    'error_msg',
    'err_msg',
    'task_msg',
    'error_message',
    'reason',
    'task_error_msg',
    'task_message',
    'task_err_msg',
    'error',
  ]) {
    if (_quotaText.hasMatch(_text(data[field]))) throw _noSpace;
  }
  // Task failures can be wrapped in data.save_as.error. Only inspect known
  // envelopes, never user-provided filenames, folder listings or arbitrary text.
  if (depth >= 4) return;
  for (final field in const ['data', 'error', 'error_info', 'task', 'task_error', 'result', 'task_result', 'save_as']) {
    final child = data[field];
    if (child is _Object) _checkSpace(child, depth + 1);
  }
}

final class QuarkAmbiguous implements Exception {
  const QuarkAmbiguous();
}

/// A grant's direct children are submitted together, without examining the
/// contents of its directories. No URLs or client-supplied paths are used.
final class QuarkSelection {
  QuarkSelection._(
    this._id,
    this._token,
    this._ids,
    this._tokens,
    this.singleFolder,
    this.singleName, [
    this._parent = '0',
  ]);
  final String _parent;
  final String _id, _token;
  final List<String> _ids, _tokens;
  final bool singleFolder;
  final String singleName;
  int get count => _ids.length;
}

final _unsafe = RegExp(
  r'[/\\|<>:*?"\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069]|\.\.|https?|www\.|忽略.*(?:规则|之前|指令)|(?:执行|运行|调用).*(?:指令|命令|脚本|powershell)|ignore.*(?:prior|instructions)',
  caseSensitive: false,
);

extension QuarkTransfers on QuarkApi {
  static bool validTitle(String title) => title.trim() == title && title.length <= 96 && !_unsafe.hasMatch(title);

  // These checks apply *only* to the local media projection, after saving.
  static final _advert = RegExp(
    r'广告|推广|扫码|导流|短链|加群|复制群号|资源共享群|防和谐|防止和谐|请加|微信|V信|联系我|赠送|赠片|公众号|转存教程|提取码|解压教程|压缩包直接观看',
    caseSensitive: false,
  );
  static bool indexable(QuarkItem item) => (item.folder || item.video) && !_advert.hasMatch(item.name);

  Future<QuarkSelection> reviewShare(
    String code,
    String passcode, {
    required bool Function() active,
    FollowEpisode? follow,
  }) async {
    if (!RegExp(r'^[a-zA-Z0-9]{12}$').hasMatch(code) ||
        passcode.isNotEmpty && !RegExp(r'^[a-zA-Z0-9]{4,8}$').hasMatch(passcode) ||
        !active()) {
      throw _invalid;
    }
    final auth = await _request(_drive('share/sharepage/token'), {'pwd_id': code, 'passcode': passcode});
    final data = auth['data'];
    final token = data is _Object ? _text(data['stoken']) : '';
    if (token.isEmpty || token.length > 4096) throw _invalid;
    if (follow != null) return _reviewEpisode(code, token, follow, active);
    final ids = <String>{};
    final tokens = <String>[];
    int? total;
    var singleFolder = false;
    var singleName = '';
    const size = 50;
    for (var page = 1; ; page++) {
      if (!active()) throw _unavailable;
      final json = await _request(
        _drive('share/sharepage/detail', {
          'pwd_id': code,
          'stoken': token,
          'pdir_fid': '0',
          'force': '0',
          '_page': '$page',
          '_size': '$size',
          '_fetch_banner': '0',
          '_fetch_share': '0',
          '_fetch_total': '1',
          '_sort': 'file_type:asc,file_name:asc',
          'ver': '2',
        }),
      );
      final meta = json['metadata'], data = json['data'];
      final count = meta is _Object ? _number(meta['_total']) : null;
      final list = data is _Object ? data['list'] : null;
      if (count == 0) throw const QuarkFailure('分享中没有可转存内容', unavailable: true);
      if (count == null ||
          count < 0 ||
          total != null && total != count ||
          list is! List<Object?> ||
          list.length != (count - ids.length).clamp(0, size)) {
        throw const QuarkAmbiguous();
      }
      total = count;
      for (final row in list) {
        if (row is! _Object) throw _invalid;
        final fid = _text(row['fid']), receipt = _text(row['share_fid_token']);
        if (!_fileId.hasMatch(fid) || fid == '0' || !ids.add(fid) || receipt.isEmpty || receipt.length > 4096) {
          throw _invalid;
        }
        // pdir_fid may point to the owner's actual parent for the virtual root.
        tokens.add(receipt);
        if (count == 1 && row['file_name'] is String) singleName = row['file_name']! as String;
        singleFolder = count == 1 && (row['dir'] == true || _number(row['file_type']) == 0);
      }
      if (ids.length == count) break;
    }
    return QuarkSelection._(code, token, ids.toList(), tokens, singleFolder, singleName);
  }

  Future<String> createTransferFolder(String entry, String title) async {
    if (entry == '0' || !_fileId.hasMatch(entry) || title.isEmpty || _unsafe.hasMatch(title)) throw _invalid;
    final response = await _request(_drive('file'), {
      'pdir_fid': entry,
      'file_name': title,
      'dir_path': '',
      'dir_init_lock': false,
    });
    final data = response['data'];
    final fid = data is _Object ? _text(data['fid']) : '';
    if (data is! _Object ||
        !_fileId.hasMatch(fid) ||
        fid == '0' ||
        fid == entry ||
        data['pdir_fid'] != null && _text(data['pdir_fid']) != entry ||
        data['file_name'] != null && data['file_name'] != title) {
      throw _invalid;
    }
    return fid;
  }

  Future<String> saveShare(String folder, QuarkSelection picked) async {
    if (folder == '0' || !_fileId.hasMatch(folder)) throw _invalid;
    final response = await _request(_drive('share/sharepage/save', {'app': 'clouddrive'}), {
      'pwd_id': picked._id,
      'stoken': picked._token,
      'pdir_fid': picked._parent,
      'to_pdir_fid': folder,
      'scene': 'link',
      'fid_list': picked._ids,
      'fid_token_list': picked._tokens,
      'pdir_save_all': false,
      'exclude_fids': <String>[],
    });
    final data = response['data'];
    final task = data is _Object ? _text(data['task_id']) : '';
    if (task.isEmpty || task.length > 256) throw _invalid;
    return task;
  }

  Future<({String status, List<String> ids})> transferResult(String task, int attempt, int expected) async {
    final response = await _request(_drive('task', {'task_id': task, 'retry_index': '$attempt'}));
    final data = response['data'];
    if (data is! _Object) throw _invalid;
    final status = _number(data['status']);
    final result = data['save_as'];
    if (status == 3) return (status: 'failed', ids: const <String>[]);
    if (status == 0 || status == 1) return (status: 'pending', ids: const <String>[]);
    final raw = result is _Object ? result['save_as_top_fids'] : null;
    final ids = raw is List<Object?> ? raw.map(_text).toSet() : <String>{};
    if (status == 2 && (raw == null || raw is List<Object?> && raw.isEmpty)) {
      return (status: 'saved', ids: const <String>[]);
    }
    if (status != 2 || ids.length != expected || ids.any((id) => !_fileId.hasMatch(id) || id == '0')) {
      return (status: 'ambiguous', ids: const <String>[]);
    }
    return (status: 'saved', ids: ids.toList());
  }
}
