import 'package:flutter_test/flutter_test.dart';

import 'package:lingque/api/protocol.dart';

void main() {
  test('解析 Relay 附件 part', () {
    final p = Part.fromJson({
      'id': 'msg:att:0',
      'type': 'attachment',
      'attachment': {
        'id': 'att_123',
        'name': 'photo.jpg',
        'mime': 'image/jpeg',
        'size': 12345,
      },
    });
    expect(p.isAttachment, isTrue);
    expect(p.attachment!.hasRelayId, isTrue);
    expect(p.attachment!.isImage, isTrue);
    expect(p.attachment!.toPromptJson()['id'], 'att_123');
  });

  test('解析桌面端图片 part（path / dataUrl）', () {
    final p = Part.fromJson({
      'type': 'image',
      'filename': 'shot.png',
      'mime': 'image/png',
      'path': '/tmp/shot.png',
      'size': 7,
    });
    expect(p.attachment!.name, 'shot.png');
    expect(p.attachment!.path, '/tmp/shot.png');
    expect(p.attachment!.isImage, isTrue);
    final d =
        Part.fromJson({'type': 'file', 'url': 'data:text/plain;base64,aGk='});
    expect(d.attachment!.dataUrl.startsWith('data:'), isTrue);
    expect(d.attachment!.isImage, isFalse);
  });
  test('从服务端旧附件注入文本中还原附件并清理路径', () {
    final msg = Message.fromJson({
      'info': {
        'id': 'm1',
        'role': 'user',
        'time': {'created': 1}
      },
      'parts': [
        {
          'id': 'p1',
          'type': 'text',
          'text':
              '给我看看这张图片里是啥\n[附件: 2026-12-17 15.12.26.png (image/png, 105522 bytes)]\n本机路径: /Users/example/.lingque/attachments/att_da077ff4510e8fc502ff_2026-12-17 15.12.26.png\n',
        }
      ],
    });
    expect(msg.parts.first.type, 'text');
    expect(msg.parts.first.text, '给我看看这张图片里是啥');
    final att = msg.parts.last.attachment!;
    expect(msg.parts.last.type, 'attachment');
    expect(att.name, '2026-12-17 15.12.26.png');
    expect(att.mime, 'image/png');
    expect(att.size, 105522);
    expect(att.path, contains('att_da077ff4510e8fc502ff_'));
  });
}
