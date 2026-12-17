import '../api/protocol.dart';
import '../api/session_preview.dart';

/// 任务中心分类。
enum TaskCategory { running, done, error }

class TaskEntry {
  final Session session;
  final TaskCategory category;
  final String title;
  final String detail;
  final bool hasPending;

  const TaskEntry({
    required this.session,
    required this.category,
    required this.title,
    required this.detail,
    required this.hasPending,
  });
}

/// 把会话按状态归入任务中心：进行中 / 已完成 / 出错；各自按更新时间倒序。
/// 已完成最多保留 [doneLimit] 条，完整历史仍走 HistoryScreen。
List<TaskEntry> buildTaskEntries({
  required List<Session> sessions,
  required Map<String, String> status,
  required Map<String, SessionPreview> previews,
  required Map<String, String> actions,
  required Set<String> pendingSessionIds,
  int doneLimit = 20,
}) {
  final running = <TaskEntry>[];
  final done = <TaskEntry>[];
  final error = <TaskEntry>[];

  for (final s in sessions) {
    final st = status[s.id];
    final title = sessionDisplayTitle(s, previews[s.id]);
    final pending = pendingSessionIds.contains(s.id);
    if (st == 'busy') {
      running.add(TaskEntry(
        session: s,
        category: TaskCategory.running,
        title: title,
        detail: actions[s.id] ?? '正在处理…',
        hasPending: pending,
      ));
    } else if (st == 'error') {
      error.add(TaskEntry(
        session: s,
        category: TaskCategory.error,
        title: title,
        detail: '执行出错，点击查看详情',
        hasPending: pending,
      ));
    } else {
      final result = previews[s.id]?.result ?? '';
      done.add(TaskEntry(
        session: s,
        category: TaskCategory.done,
        title: title,
        detail: result.isEmpty ? '已完成' : result,
        hasPending: pending,
      ));
    }
  }

  int byUpdated(TaskEntry a, TaskEntry b) =>
      b.session.updated.compareTo(a.session.updated);
  running.sort(byUpdated);
  error.sort(byUpdated);
  done.sort(byUpdated);
  return [
    ...running,
    ...error,
    ...done.take(doneLimit),
  ];
}
