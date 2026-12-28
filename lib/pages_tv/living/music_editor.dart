import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'art.dart';
import 'media_stream.dart';
import 'music_library.dart';
import 'phone_input.dart';
import 'tv_icons.dart';

/// Keep signed URLs out of the music list, history and validation errors.
class MusicEditor extends StatefulWidget {
  const MusicEditor({super.key, required this.songs, this.song, this.lyricsOnly = false});

  final List<MusicTrack> songs;
  final MusicTrack? song;
  final bool lyricsOnly;

  @override
  State<MusicEditor> createState() => _MusicEditorState();
}

class _MusicEditorState extends State<MusicEditor> {
  final _form = GlobalKey<FormState>();
  late String _title = widget.song?.title ?? '';
  late String _asset = widget.song?.asset ?? '';
  late String _artist = widget.song?.artist ?? '';
  late String _album = widget.song?.album ?? '';
  late String _lyrics = widget.song?.lyrics ?? '';
  late final _phoneText = TextEditingController(text: widget.lyricsOnly ? _lyrics : _asset);

  @override
  void dispose() {
    _phoneText.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    FocusScope.of(context).unfocus();
    final value = await phoneInput(context, title: widget.lyricsOnly ? '扫码填入 LRC 歌词' : '扫码填入音频直链');
    if (!mounted || value == null) return;
    _phoneText.text = value;
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    _form.currentState!.save();
    Navigator.pop(
      context,
      widget.lyricsOnly
          ? widget.song!.withLyrics(_lyrics)
          : MusicTrack(
            title: _title,
            asset: _asset,
            artist: _artist.isEmpty ? '未知歌手' : _artist,
            album: _album.isEmpty ? '未知专辑' : _album,
            lyrics: _lyrics,
          ),
    );
  }

  Widget _field(
    String label,
    String value,
    ValueChanged<String> save, {
    bool first = false,
    bool url = false,
    bool lrc = false,
    bool last = false,
    String? Function(String value)? validate,
  }) => TextFormField(
    initialValue: lrc || url ? null : value,
    controller: lrc || url ? _phoneText : null,
    autofocus: first,
    style: type(16),
    autocorrect: false,
    enableSuggestions: false,
    keyboardType:
        lrc
            ? TextInputType.multiline
            : url
            ? TextInputType.url
            : TextInputType.text,
    textInputAction:
        lrc
            ? TextInputAction.newline
            : last
            ? TextInputAction.done
            : TextInputAction.next,
    maxLines: lrc ? 5 : 1,
    minLines: lrc ? 5 : 1,
    inputFormatters: [
      LengthLimitingTextInputFormatter(
        lrc
            ? 65536
            : url
            ? 8192
            : 100,
      ),
    ],
    decoration: InputDecoration(
      isDense: true,
      labelText: label,
      labelStyle: type(15, color: muted),
      hintText: lrc ? '[00:01.00]第一行歌词\n[00:05.25]第二行歌词' : null,
    ),
    onFieldSubmitted: last ? (_) => _save() : null,
    onSaved: (text) => save(text?.trim() ?? ''),
    validator: (text) => validate?.call(text?.trim() ?? ''),
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.lyricsOnly
          ? '编辑歌词'
          : widget.song == null
          ? '添加网络歌曲'
          : '编辑歌曲',
      style: type(21, bold: true),
    ),
    scrollable: true,
    content: SizedBox(
      width: 450,
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children:
              widget.lyricsOnly
                  ? [
                    _field(
                      'LRC 歌词',
                      _lyrics,
                      (value) => _lyrics = value,
                      first: true,
                      lrc: true,
                      validate:
                          (text) =>
                              text.isNotEmpty && timedLyrics(text).values.every((line) => line.isEmpty)
                                  ? '请在歌词前加上时间，例如 [00:01.00]'
                                  : null,
                    ),
                    const SizedBox(height: 12),
                    Text('每行以时间开头。清空后保存可移除歌词。', style: type(13, color: muted)),
                  ]
                  : [
                    _field(
                      '歌名',
                      _title,
                      (value) => _title = value,
                      first: true,
                      validate: (text) => text.isEmpty ? '请输入歌名' : null,
                    ),
                    const SizedBox(height: 12),
                    _field(
                      '音频地址（HTTP 或 HTTPS）',
                      _asset,
                      (value) => _asset = value,
                      url: true,
                      validate: (text) {
                        if (!isSongUrl(text)) return '请输入有效的音频直链，地址中请勿包含账号或密码';
                        if (widget.songs.any((s) => s != widget.song && s.asset == text)) return '已添加过此地址';
                        return null;
                      },
                    ),
                    const SizedBox(height: 12),
                    _field('歌手（选填）', _artist, (value) => _artist = value),
                    const SizedBox(height: 12),
                    _field('专辑（选填）', _album, (value) => _album = value, last: true),
                  ],
        ),
      ),
    ),
    actions: [
      TextButton.icon(
        onPressed: _scan,
        icon: const Icon(TvIcons.qr_code_rounded),
        label: Text(widget.lyricsOnly ? '扫码填歌词' : '扫码填地址'),
      ),
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
      FilledButton(onPressed: _save, child: const Text('保存')),
    ],
  );
}
