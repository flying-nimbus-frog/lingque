import '../api/protocol.dart';

/// 待处理项的统一视图：权限优先于问题，同类中新到优先。
class PendingItem {
  final PermissionAsk? permission;
  final QuestionAsk? question;

  const PendingItem.permission(PermissionAsk this.permission) : question = null;
  const PendingItem.question(QuestionAsk this.question) : permission = null;

  bool get isPermission => permission != null;

  String get key =>
      isPermission ? 'perm:${permission!.permissionId}' : 'q:${question!.id}';

  String get sessionId =>
      isPermission ? permission!.sessionId : question!.sessionId;

  String get title {
    if (isPermission) {
      return permission!.tool == 'question'
          ? '允许 OpenCode 向你提问？'
          : '需要你的授权：${permission!.tool}';
    }
    return question!.title;
  }
}

/// 待处理队列：只负责排序、计数与进度标签，不触发网络请求。
class PendingCenter {
  final List<PermissionAsk> _permissions = []; // 新到在前
  final List<QuestionAsk> _questions = []; // 新到在前

  int get count => _permissions.length + _questions.length;

  bool get isEmpty => count == 0;

  List<PendingItem> get ordered => [
        for (final p in _permissions) PendingItem.permission(p),
        for (final q in _questions) PendingItem.question(q),
      ];

  String? progressLabel(PendingItem item) {
    final all = ordered;
    final i = all.indexWhere((e) => e.key == item.key);
    if (i < 0 || all.isEmpty) return null;
    return '待处理 ${i + 1}/${all.length}';
  }

  bool hasPendingForSession(String sessionId) {
    if (sessionId.isEmpty) return false;
    for (final p in _permissions) {
      if (p.sessionId == sessionId) return true;
    }
    for (final q in _questions) {
      if (q.sessionId == sessionId) return true;
    }
    return false;
  }

  void replaceAll({
    required List<QuestionAsk> questions,
    required List<PermissionAsk> permissions,
  }) {
    _permissions
      ..clear()
      ..addAll(permissions);
    _questions
      ..clear()
      ..addAll(questions);
  }

  void addQuestion(QuestionAsk q) {
    if (q.id.isEmpty) return;
    _questions.removeWhere((x) => x.id == q.id);
    _questions.insert(0, q);
  }

  void addPermission(PermissionAsk p) {
    if (p.permissionId.isEmpty) return;
    _permissions.removeWhere((x) => x.permissionId == p.permissionId);
    _permissions.insert(0, p);
  }

  bool removeQuestion(String id) {
    final before = _questions.length;
    _questions.removeWhere((x) => x.id == id);
    return _questions.length != before;
  }

  bool removePermission(String id) {
    final before = _permissions.length;
    _permissions.removeWhere((x) => x.permissionId == id);
    return _permissions.length != before;
  }
}
