import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'protocol.dart';
import 'relay.dart';

/// 附件上传/下载（走 Relay 附件服务）。
class AttachmentApi {
  static const int maxBytes = 20 * 1024 * 1024;

  static Future<Attachment> upload({
    required String relayUrl,
    required String token,
    required String name,
    required String mime,
    required Uint8List bytes,
  }) async {
    final uri = Uri.parse('$relayUrl/api/attachments');
    final res = await http
        .post(
          uri,
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/octet-stream',
            'X-File-Name': Uri.encodeComponent(name),
            'X-Mime-Type': mime,
          },
          body: bytes,
        )
        .timeout(const Duration(seconds: 60));
    final body = res.bodyBytes;
    final data = body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    if (res.statusCode >= 400) {
      throw ApiError((data['detail'] ?? 'HTTP ${res.statusCode}').toString());
    }
    return Attachment(
      id: data['id'] as String?,
      name: (data['name'] ?? name) as String,
      mime: (data['mime'] ?? mime) as String,
      size: (data['size'] as num?)?.toInt() ?? bytes.length,
      bytes: bytes,
    );
  }

  static Future<Uint8List> download(RelayApp app, String attachmentId) async {
    final res = await http.get(
      Uri.parse('${app.relayUrl}/api/attachments/$attachmentId'),
      headers: {'Authorization': 'Bearer ${app.token}'},
    ).timeout(const Duration(seconds: 60));
    if (res.statusCode >= 400) {
      throw ApiError('下载附件失败 HTTP ${res.statusCode}');
    }
    return res.bodyBytes;
  }
}
