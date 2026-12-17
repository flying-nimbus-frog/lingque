import 'package:flutter_test/flutter_test.dart';

import 'package:lingque/api/protocol.dart';
import 'package:lingque/widgets/turn_summary.dart';

/// 新版 opencode 把一次回复拆成多条 assistant 消息（每条一个 step）：
/// 断言 mergeTurnAssistantTexts 合并出与桌面端一致的单气泡。
void main() {
  test('同回合多个 assistant step 合并为一个气泡', () {
    // 构造：user → assistant(text A) → assistant(text B) → assistant(text C)
    // 模拟新版 opencode step 拆分（每条消息 text 各一段）
    final items = <TurnMergeItem>[
      (
        id: 'u1',
        role: 'user',
        turn: 'u:u1',
        parts: [
          const Part(id: 'p0', type: 'text', text: '测试一下'),
        ],
        time: 100
      ),
      (
        id: 'a1',
        role: 'assistant',
        turn: 'u:u1',
        parts: [
          const Part(id: 'p1', type: 'step-start', text: ''),
          const Part(id: 'p2', type: 'text', text: '第一段内容。'),
        ],
        time: 110
      ),
      (
        id: 'a2',
        role: 'assistant',
        turn: 'u:u1',
        parts: [
          const Part(id: 'p3', type: 'step-start', text: ''),
          const Part(id: 'p4', type: 'text', text: '第二段内容。'),
        ],
        time: 120
      ),
      (
        id: 'a3',
        role: 'assistant',
        turn: 'u:u1',
        parts: [
          const Part(id: 'p5', type: 'text', text: '第三段内容。'),
          const Part(
              id: 'p6',
              type: 'tool',
              tool: 'bash',
              state: {'status': 'completed'}),
        ],
        time: 130
      ),
    ];
    final merged = mergeTurnAssistantTexts(items);

    // 起点气泡 = 组内最后一条消息的 id/time，文本完整拼接
    final bubble = merged[1];
    expect(bubble, isNotNull);
    expect(merged[2], same(bubble), reason: '被并入的 step 填充同一气泡对象');
    expect(merged[3], same(bubble));
    expect(bubble!.id, 'a3');
    expect(bubble.time, 130);
    final texts = bubble.parts
        .where((p) => p.type == 'text' && (p.text ?? '').isNotEmpty)
        .map((p) => p.text)
        .join();
    expect(texts, '第一段内容。\n\n第二段内容。\n\n第三段内容。');
    // 用户消息本身不被合并
    expect(merged[0]!.role, 'user');
  });

  test('不同 userId（user 隔断）不合并', () {
    final items = <TurnMergeItem>[
      (
        id: 'u1',
        role: 'user',
        turn: 'u:u1',
        parts: [
          const Part(id: 'p0', type: 'text', text: 'q1'),
        ],
        time: 1
      ),
      (
        id: 'a1',
        role: 'assistant',
        turn: 'u:u1',
        parts: [
          const Part(id: 'p1', type: 'text', text: '答1'),
        ],
        time: 2
      ),
      (
        id: 'u2',
        role: 'user',
        turn: 'u:u2',
        parts: [
          const Part(id: 'p2', type: 'text', text: 'q2'),
        ],
        time: 3
      ),
      (
        id: 'a2',
        role: 'assistant',
        turn: 'u:u2',
        parts: [
          const Part(id: 'p3', type: 'text', text: '答2'),
        ],
        time: 4
      ),
    ];
    final merged = mergeTurnAssistantTexts(items);
    expect(merged[1], isNot(same(merged[3])));
    expect(merged[1]!.parts.first.text, '答1');
    expect(merged[3]!.parts.first.text, '答2');
  });

  test('多会话（turn 不同）的同角色消息不合并', () {
    final items = <TurnMergeItem>[
      (
        id: 's1|a1',
        role: 'assistant',
        turn: 's1|u:x',
        parts: [
          const Part(id: 'p1', type: 'text', text: '会话1 内容'),
        ],
        time: 1
      ),
      (
        id: 's2|a2',
        role: 'assistant',
        turn: 's2|u:y',
        parts: [
          const Part(id: 'p2', type: 'text', text: '会话2 内容'),
        ],
        time: 2
      ),
    ];
    final merged = mergeTurnAssistantTexts(items);
    expect(merged[0], isNot(same(merged[1])));
    expect(merged[0]!.parts.first.text, '会话1 内容');
    expect(merged[1]!.parts.first.text, '会话2 内容');
  });

  test('纯工具/思考消息不产生气泡（起点仍为原消息）', () {
    final items = <TurnMergeItem>[
      (
        id: 'a1',
        role: 'assistant',
        turn: 'u:u1',
        parts: [
          const Part(id: 'p1', type: 'step-start', text: ''),
          const Part(
              id: 'p2',
              type: 'tool',
              tool: 'bash',
              state: {'status': 'running'}),
        ],
        time: 1
      ),
    ];
    final merged = mergeTurnAssistantTexts(items);
    expect(merged[0]!.parts.any((p) => p.type == 'text'), isFalse);
  });
}
