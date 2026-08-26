import 'package:flutter/material.dart';

import '../api/protocol.dart';
import 'message_bubble.dart' show ToolCard;

/// 回合级摘要：一次提问（用户消息到下一条用户消息之间）内的
/// 全部思考内容 + 全部工具执行，折叠为一个胶囊行。
class TurnSummary {
  String reasoning = '';
  final List<Part> tools = [];
  bool get hasReasoning => reasoning.trim().isNotEmpty;
  bool get hasTools => tools.isNotEmpty;
  bool get hasAny => hasReasoning || hasTools;
}

/// 按回合聚合思考/工具，返回与消息一一对应的数组：
/// summaries[i] != null 表示"第 i 条消息上方显示该回合的摘要行"。
/// 固定在回合第一条有内容的回复上方，避免随流式输出下移。
List<TurnSummary?> buildTurnSummaries(
  int count,
  String Function(int) roleAt,
  List<Part> Function(int) partsAt,
  bool Function(int) hasContentAt,
) {
  final summaries = List<TurnSummary?>.filled(count, null);
  TurnSummary? cur;
  var curFirst = -1;
  for (var i = 0; i < count; i++) {
    if (roleAt(i) == 'user') {
      if (cur != null && cur.hasAny && curFirst >= 0) {
        summaries[curFirst] = cur;
      }
      cur = null;
      curFirst = -1;
      continue;
    }
    cur ??= TurnSummary();
    for (final p in partsAt(i)) {
      if (p.type == 'reasoning' && (p.text ?? '').isNotEmpty) {
        cur.reasoning += '${p.text!}\n';
      }
      if (p.type == 'tool') {
        cur.tools.add(p);
      }
    }
    if (hasContentAt(i) && curFirst < 0) {
      curFirst = i;
    }
  }
  if (cur != null && cur.hasAny && curFirst >= 0) {
    summaries[curFirst] = cur;
  }
  return summaries;
}

/// 时间格式化：今天显示 HH:mm，跨天显示 M/D HH:mm
String fmtTime(int ms) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  String hm() =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  if (t.year == now.year && t.month == now.month && t.day == now.day) {
    return hm();
  }
  return '${t.month}/${t.day} $hm()';
}

/// 回合摘要胶囊行：💭 思考 / 🛠 工具×N，点击展开详情。
/// [trailingText] 放时间（最右）。
class TurnSummaryRow extends StatelessWidget {
  final TurnSummary summary;
  final VoidCallback onTap;
  final String? trailingText;
  const TurnSummaryRow({
    super.key,
    required this.summary,
    required this.onTap,
    this.trailingText,
  });

  @override
  Widget build(BuildContext context) {
    // 思考/工具合并为一个胶囊（点击进入同一个详情面板）
    final hasR = summary.hasReasoning;
    final hasT = summary.hasTools;
    if (!hasR && !hasT) return const SizedBox.shrink();
    final label = hasR && hasT
        ? '💭 思考 · 🛠 工具×${summary.tools.length}'
        : hasR
            ? '💭 思考'
            : '🛠 工具×${summary.tools.length}';
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Row(
        children: [
          InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFFEAF2FF),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFB6D4FF)),
              ),
              child: Text(label,
                  style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF1F6FEB))),
            ),
          ),
          if (trailingText != null) ...[
            const Spacer(),
            Text(trailingText!,
                style:
                    const TextStyle(fontSize: 10, color: Color(0xFF8C959F))),
          ],
        ],
      ),
    );
  }
}

/// 展开回合详情：思考全文 + 工具执行卡片（限高，可关闭）
Future<void> showTurnSummarySheet(BuildContext context, TurnSummary s) {
  final maxHeight = MediaQuery.of(context).size.height * 0.7;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (ctx) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('思考与工具过程',
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1F2328))),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    icon: const Icon(Icons.close,
                        size: 20, color: Color(0xFF57606A)),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const Divider(height: 1),
              const SizedBox(height: 4),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (s.hasReasoning) ...[
                        const SizedBox(height: 8),
                        const Text('💭 思考过程',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF57606A))),
                        const SizedBox(height: 6),
                        SelectableText(s.reasoning.trim(),
                            style: const TextStyle(
                                fontSize: 13,
                                height: 1.6,
                                color: Color(0xFF57606A))),
                      ],
                      if (s.hasTools) ...[
                        const SizedBox(height: 12),
                        const Text('🛠 工具执行',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF57606A))),
                        const SizedBox(height: 4),
                        for (final t in s.tools) ToolCard(part: t),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}