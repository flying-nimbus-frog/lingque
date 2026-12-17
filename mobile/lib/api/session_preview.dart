import 'protocol.dart';
import 'relay.dart';

/// 任务回执摘要（从会话最近消息提取，不保存服务端）。
class SessionPreview {
  final String goal;
  final String result;
  final int files;

  const SessionPreview({
    this.goal = '',
    this.result = '',
    this.files = 0,
  });
}

String sessionDisplayTitle(Session session, SessionPreview? preview) {
  if (preview != null && preview.goal.isNotEmpty) return preview.goal;
  final t = session.title.trim();
  return t.isEmpty ? '未命名任务' : t;
}

/// 拉取指定会话的回执摘要（并发请求，失败静默跳过）。
Future<Map<String, SessionPreview>> loadSessionPreviews(
  RelayApp app,
  String deviceId,
  List<Session> sessions, {
  int limit = 4,
  Set<String> extraIds = const {},
}) async {
  final ids = <String>{...extraIds};
  for (final s in sessions.take(limit)) {
    ids.add(s.id);
  }
  final out = <String, SessionPreview>{};
  await Future.wait(ids.map((sid) async {
    try {
      final r =
          await app.cmd(deviceId, 'GET', '/session/$sid/message?limit=24');
      if (!r.ok || r.data is! List) return;
      final session = sessions.firstWhere(
        (s) => s.id == sid,
        orElse: () => Session(id: sid, title: '', directory: '', updated: 0),
      );
      out[sid] = buildSessionPreview(session, r.data as List);
    } catch (_) {}
  }));
  return out;
}

/// 从会话消息中提取目标、最后结果和涉及文件数。
SessionPreview buildSessionPreview(Session session, List raw) {
  var goal = '';
  var result = '';
  final files = <String>{};
  for (final item in raw) {
    if (item is! Map) continue;
    final msg = Message.fromJson(item.cast<String, dynamic>());
    final text = msg.parts
        .where((p) => p.type == 'text' && (p.text ?? '').trim().isNotEmpty)
        .map((p) => p.text!.trim())
        .join(' ');
    if (msg.role == 'user') {
      if (text.isNotEmpty) goal = summarizeLine(text, 60);
      continue;
    }
    if (text.isNotEmpty) result = summarizeLine(text, 140);
    for (final p in msg.parts) {
      if (p.type != 'tool') continue;
      final input = p.input;
      if (input is! Map) continue;
      for (final k in const ['path', 'filePath', 'file_path', 'file']) {
        final v = input[k];
        if (v is String && v.trim().isNotEmpty) files.add(v.trim());
      }
    }
  }
  if (goal.isEmpty) goal = summarizeLine(session.title, 60);
  return SessionPreview(goal: goal, result: result, files: files.length);
}

String summarizeLine(String s, int maxLen) {
  final one = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (one.length <= maxLen) return one;
  return '${one.substring(0, maxLen)}…';
}
