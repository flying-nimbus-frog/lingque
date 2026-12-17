import 'package:flutter_test/flutter_test.dart';

import 'package:lingque/api/protocol.dart';
import 'package:lingque/api/session_preview.dart';
import 'package:lingque/state/task_center.dart';

Session _s(String id, {int updated = 1, String title = ''}) =>
    Session(id: id, title: title, directory: '', updated: updated);

void main() {
  test('任务中心按状态分类并按更新时间倒序', () {
    final sessions = [
      _s('done1', updated: 100),
      _s('run1', updated: 200),
      _s('err1', updated: 150),
      _s('run2', updated: 300),
    ];
    final entries = buildTaskEntries(
      sessions: sessions,
      status: {'run1': 'busy', 'run2': 'busy', 'err1': 'error'},
      previews: {
        'done1': const SessionPreview(goal: '旧任务', result: '全部完成'),
      },
      actions: {'run1': '调用工具 shell', 'run2': '正在生成回复…'},
      pendingSessionIds: {'run1'},
    );
    expect(entries.map((e) => e.session.id).toList(),
        ['run2', 'run1', 'err1', 'done1']);
    expect(entries[0].category, TaskCategory.running);
    expect(entries[1].hasPending, isTrue);
    expect(entries[1].detail, '调用工具 shell');
    expect(entries[2].category, TaskCategory.error);
    expect(entries[3].category, TaskCategory.done);
    expect(entries[3].detail, '全部完成');
  });

  test('已完成只保留 doneLimit 条', () {
    final sessions = [
      for (var i = 0; i < 5; i++) _s('d$i', updated: i),
    ];
    final entries = buildTaskEntries(
      sessions: sessions,
      status: const {},
      previews: const {},
      actions: const {},
      pendingSessionIds: const {},
      doneLimit: 2,
    );
    expect(entries.map((e) => e.session.id).toList(), ['d4', 'd3']);
    expect(entries.every((e) => e.detail == '已完成'), isTrue);
  });
}
