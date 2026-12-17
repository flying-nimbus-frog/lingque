import 'package:flutter_test/flutter_test.dart';

import 'package:lingque/api/protocol.dart';
import 'package:lingque/state/pending_center.dart';

QuestionAsk _q(String id, {String sid = 's1', String title = '问题'}) =>
    QuestionAsk(id: id, sessionId: sid, title: title, fields: const []);

PermissionAsk _p(String id, {String sid = 's1', String tool = 'bash'}) =>
    PermissionAsk(permissionId: id, sessionId: sid, tool: tool);

void main() {
  test('权限优先于问题，同类中新到优先', () {
    final c = PendingCenter();
    c.addQuestion(_q('q1'));
    c.addPermission(_p('p1'));
    c.addQuestion(_q('q2'));
    c.addPermission(_p('p2'));

    expect(c.count, 4);
    expect(c.ordered.map((e) => e.key).toList(), [
      'perm:p2',
      'perm:p1',
      'q:q2',
      'q:q1',
    ]);
  });

  test('移除与进度标签', () {
    final c = PendingCenter();
    c.addPermission(_p('p1'));
    c.addQuestion(_q('q1'));
    final item = c.ordered.last;
    expect(c.progressLabel(item), '待处理 2/2');

    expect(c.removeQuestion('q1'), isTrue);
    expect(c.count, 1);
    expect(c.progressLabel(c.ordered.first), '待处理 1/1');
    expect(c.hasPendingForSession('s1'), isTrue);
    expect(c.hasPendingForSession('s2'), isFalse);
  });

  test('replaceAll 替换全部待处理项', () {
    final c = PendingCenter();
    c.addPermission(_p('p1'));
    c.replaceAll(questions: [_q('q1')], permissions: const []);
    expect(c.count, 1);
    expect(c.ordered.first.key, 'q:q1');
  });
}
