import 'protocol.dart';
import 'relay.dart';

/// 待确认问题/权限的统一操作与解析（工作台、任务详情共用）。
class PromptActions {
  static bool questionGone(String e) =>
      e.contains('Question request not found') ||
      e.contains('FormNotFoundError') ||
      e.contains('FormAlreadySettled') ||
      e.contains('Form already settled') ||
      (e.contains('404') && e.contains('/questions/')) ||
      ((e.contains('409') || e.contains('404')) &&
          e.contains('already settled'));

  static bool permissionGone(String e) =>
      e.contains('Permission request not found') ||
      (e.contains('404') && e.contains('/permissions/') && !e.contains('('));

  static bool isLegacyQuestionPermission(Map<String, dynamic> props) {
    final pid = (props['id'] ?? '').toString();
    final meta = props['metadata'];
    return (props['permission'] ?? props['tool']) == 'question' &&
        pid.startsWith('frm_') &&
        meta is Map &&
        meta['fields'] is List;
  }

  static Future<CmdResult> submitQuestion(
    RelayApp app,
    String deviceId,
    QuestionAsk q,
    Map<String, dynamic> answers,
  ) =>
      app.cmd(
        deviceId,
        'POST',
        '/session/${q.sessionId}/questions/${q.id}/answer',
        {'answers': answers},
      );

  static Future<CmdResult> cancelQuestion(
    RelayApp app,
    String deviceId,
    QuestionAsk q,
  ) =>
      app.cmd(deviceId, 'DELETE', '/session/${q.sessionId}/questions/${q.id}');

  static Future<CmdResult> respondPermission(
    RelayApp app,
    String deviceId,
    PermissionAsk p,
    String response,
  ) =>
      app.cmd(
        deviceId,
        'POST',
        '/session/${p.sessionId}/permissions/${p.permissionId}',
        {'response': response},
      );

  static Future<List<QuestionAsk>> fetchPendingQuestions(
    RelayApp app,
    String deviceId, {
    String? sessionId,
  }) async {
    final out = <QuestionAsk>[];
    try {
      final r = await app.cmd(deviceId, 'GET', '/agent/questions');
      if (!r.ok || r.data is! Map) return out;
      final list = (r.data as Map)['questions'] as List? ?? const [];
      for (final e in list) {
        if (e is! Map) continue;
        final ev = e.cast<String, dynamic>();
        if (ev['type'] != 'question.asked') continue;
        final props = (ev['properties'] as Map?)?.cast<String, dynamic>() ?? {};
        if (sessionId != null && props['sessionID'] != sessionId) continue;
        final q = QuestionAsk.fromProps(props);
        if (q.id.isNotEmpty) out.add(q);
      }
    } catch (_) {}
    return out;
  }

  static Future<List<PermissionAsk>> fetchPendingPermissions(
    RelayApp app,
    String deviceId, {
    String? sessionId,
  }) async {
    final out = <PermissionAsk>[];
    try {
      final r = await app.cmd(deviceId, 'GET', '/agent/permissions');
      if (!r.ok || r.data is! Map) return out;
      final list = (r.data as Map)['permissions'] as List? ?? const [];
      for (final e in list) {
        if (e is! Map) continue;
        final ev = e.cast<String, dynamic>();
        if (ev['type'] != 'permission.asked') continue;
        final props = (ev['properties'] as Map?)?.cast<String, dynamic>() ?? {};
        if (sessionId != null && props['sessionID'] != sessionId) continue;
        if (isLegacyQuestionPermission(props)) continue;
        final p = PermissionAsk.fromProps(props);
        if (p.permissionId.isNotEmpty) out.add(p);
      }
    } catch (_) {}
    return out;
  }
}
