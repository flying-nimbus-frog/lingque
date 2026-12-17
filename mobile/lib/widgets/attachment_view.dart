import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../api/attachments.dart';
import '../api/protocol.dart';
import '../api/relay.dart';
import '../theme/lingque_theme.dart';

String formatAttachmentSize(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// 聊天消息里的附件：图片缩略图（点开全屏缩放）/ 文件卡片（点开预览）。
class AttachmentView extends StatefulWidget {
  final RelayApp app;
  final String deviceId;
  final Attachment attachment;

  const AttachmentView({
    super.key,
    required this.app,
    required this.deviceId,
    required this.attachment,
  });

  @override
  State<AttachmentView> createState() => _AttachmentViewState();
}

class _AttachmentViewState extends State<AttachmentView> {
  Future<Uint8List>? _future;

  Attachment get _a => widget.attachment;

  Future<Uint8List> _loadBytes() {
    return _future ??= _resolveBytes();
  }

  Future<Uint8List> _resolveBytes() async {
    final a = widget.attachment;
    if (a.bytes != null && a.bytes!.isNotEmpty) return a.bytes!;
    if (a.dataUrl.startsWith('data:')) {
      final comma = a.dataUrl.indexOf(',');
      if (comma >= 0) return base64Decode(a.dataUrl.substring(comma + 1));
    }
    if (a.hasRelayId) {
      return AttachmentApi.download(widget.app, a.id!);
    }
    if (a.url.startsWith('http://') || a.url.startsWith('https://')) {
      final res = await http.get(Uri.parse(a.url));
      if (res.statusCode >= 400) {
        throw ApiError('下载附件失败 HTTP ${res.statusCode}');
      }
      return res.bodyBytes;
    }
    if (a.path.isNotEmpty) {
      final local = File(a.path);
      if (await local.exists()) return local.readAsBytes();
      final r = await widget.app.cmd(
        widget.deviceId,
        'GET',
        '/file?path=${Uri.encodeQueryComponent(a.path)}',
      );
      if (!r.ok) throw ApiError(r.error ?? '读取附件失败');
      final d = (r.data as Map).cast<String, dynamic>();
      if (d['kind'] == 'text') {
        return Uint8List.fromList(utf8.encode(d['content'] as String? ?? ''));
      }
      final b64 = d['content'] as String? ?? '';
      if (b64.isEmpty) {
        throw ApiError(d['truncated'] == true ? '附件过大，无法预览' : '读取附件失败');
      }
      return base64Decode(b64);
    }
    throw ApiError('附件没有可用内容');
  }

  @override
  Widget build(BuildContext context) {
    if (_a.isImage) return _buildImage();
    return _buildFileCard();
  }

  Widget _buildImage() {
    return FutureBuilder<Uint8List>(
      future: _loadBytes(),
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return _placeholder(
            child: const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation(LqColors.accent),
              ),
            ),
          );
        }
        if (snap.hasError || snap.data == null) {
          return _placeholder(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.broken_image_outlined,
                    size: 22, color: LqColors.dim2),
                const SizedBox(height: 4),
                Text(_a.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 10, color: LqColors.dim2)),
              ],
            ),
          );
        }
        final bytes = snap.data!;
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _showFullImage(bytes),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.memory(
              bytes,
              width: 200,
              height: 140,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, __, ___) => _placeholder(
                child: const Icon(Icons.broken_image_outlined,
                    size: 22, color: LqColors.dim2),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _placeholder({required Widget child}) {
    return Container(
      width: 200,
      height: 140,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: LqColors.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: LqColors.line),
      ),
      child: child,
    );
  }

  Widget _buildFileCard() {
    final size = formatAttachmentSize(_a.size);
    return Material(
      color: LqColors.surfaceAlt,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: _openFilePreview,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 230),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: LqColors.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.insert_drive_file_outlined,
                  size: 20, color: LqColors.accent),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _a.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: LqColors.fg),
                    ),
                    if (size.isNotEmpty || _a.mime.isNotEmpty)
                      Text(
                        [size, _a.mime].where((e) => e.isNotEmpty).join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 10.5, color: LqColors.dim2),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showFullImage(Uint8List bytes) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: EdgeInsets.zero,
        child: Stack(
          children: [
            Positioned.fill(
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 5,
                child: Center(
                  child: Image.memory(bytes, fit: BoxFit.contain),
                ),
              ),
            ),
            SafeArea(
              child: Align(
                alignment: Alignment.topRight,
                child: IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(ctx),
                  icon: const Icon(Icons.close, color: Colors.white),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openFilePreview() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _FilePreviewSheet(
        title: _a.name,
        sizeLabel: formatAttachmentSize(_a.size),
        mime: _a.mime,
        load: _loadBytes,
      ),
    );
  }
}

class _FilePreviewSheet extends StatelessWidget {
  final String title;
  final String sizeLabel;
  final String mime;
  final Future<Uint8List> Function() load;

  const _FilePreviewSheet({
    required this.title,
    required this.sizeLabel,
    required this.mime,
    required this.load,
  });

  bool get _looksText {
    final m = mime.toLowerCase();
    return m.startsWith('text/') ||
        m.contains('json') ||
        m.contains('xml') ||
        m.contains('javascript') ||
        m.contains('yaml');
  }

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.of(context).size.height * 0.75;
    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(maxHeight: maxH),
        decoration: const BoxDecoration(
          color: LqColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          border: Border(
            top: BorderSide(color: LqColors.line),
            left: BorderSide(color: LqColors.line),
            right: BorderSide(color: LqColors.line),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
              child: Row(
                children: [
                  const Icon(Icons.insert_drive_file_outlined,
                      size: 17, color: LqColors.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    onPressed: () => Navigator.pop(context),
                    icon:
                        const Icon(Icons.close, size: 17, color: LqColors.dim),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  [sizeLabel, mime].where((e) => e.isNotEmpty).join(' · '),
                  style: const TextStyle(fontSize: 11, color: LqColors.dim2),
                ),
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: FutureBuilder<Uint8List>(
                future: load(),
                builder: (context, snap) {
                  if (snap.connectionState != ConnectionState.done) {
                    return const SizedBox(
                      height: 140,
                      child: Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    );
                  }
                  if (snap.hasError || snap.data == null) {
                    return SizedBox(
                      height: 140,
                      child: Center(
                        child: Text(
                          '无法预览：${snap.error ?? '读取失败'}',
                          style: const TextStyle(
                              fontSize: 12, color: LqColors.dim2),
                        ),
                      ),
                    );
                  }
                  final bytes = snap.data!;
                  if (_looksText) {
                    final text = utf8.decode(bytes, allowMalformed: true);
                    return SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: SelectableText(
                        text,
                        style: const TextStyle(
                            fontSize: 12.5,
                            height: 1.55,
                            fontFamily: 'monospace',
                            color: LqColors.fg),
                      ),
                    );
                  }
                  return SizedBox(
                    height: 140,
                    child: Center(
                      child: Text(
                        '暂不支持在手机内预览该类型（${formatAttachmentSize(bytes.length)}）',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            fontSize: 12.5, color: LqColors.dim2),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }
}
