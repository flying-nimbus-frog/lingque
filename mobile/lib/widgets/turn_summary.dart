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
) =>
    buildTurnSummariesLive(count, roleAt, partsAt, hasContentAt).$1;

/// 同 [buildTurnSummaries]，额外返回"进行中回合"的实时摘要（live）。
/// live != null 表示最后一轮尚未被下一条用户消息封闭——
/// 供界面以滚动日志框形式实时展示思考/工具流水。
(List<TurnSummary?>, TurnSummary?) buildTurnSummariesLive(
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
  TurnSummary? live;
  if (cur != null && cur.hasAny) {
    if (curFirst >= 0) {
      summaries[curFirst] = cur;
    }
    live = cur; // 最后一轮始终作为 live 返回：屏幕运行中时以滚动日志框展示
  }
  return (summaries, live);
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

/// 渲染层消息项的最小视图（id/role/回合标识/parts/时间）
typedef TurnMergeItem = ({
  String id,
  String role,
  String turn,
  List<Part> parts,
  int time,
});

/// 新版 opencode 把一次回复按 step 拆成多条 assistant 消息
/// （每条以 step-start/step-finish 标记，工具调用后继续生成时新开一条）。
///
/// 把同回合（同 [TurnMergeItem.turn]、中间无 user 消息）内连续 assistant
/// 消息的正文合并为一个气泡：返回与原列表一一对应的映射，
/// 被并入非起点位置填充同一个气泡对象（identical 相同），调用方跳过重复项。
/// 合并气泡取组内最后一条消息的 id/time（流式时组内持续新增，起点稳定）。
List<TurnMergeItem?> mergeTurnAssistantTexts(List<TurnMergeItem> items) {
  final out = List<TurnMergeItem?>.filled(items.length, null);
  var i = 0;
  while (i < items.length) {
    final m = items[i];
    final hasText =
        m.parts.any((p) => p.type == 'text' && (p.text ?? '').isNotEmpty);
    if (m.role != 'assistant' || !hasText) {
      out[i] = m;
      i++;
      continue;
    }
    // 各 step 的文本分别拼接，step 之间用空行隔开（markdown 段落），
    // 避免多段回复粘成一大段、视觉无分隔。
    final stepTexts = <String>[];
    final step = <String>[];
    void flush() {
      if (step.isNotEmpty) {
        stepTexts.add(step.join('\n'));
        step.clear();
      }
    }

    step
      ..clear()
      ..addAll(m.parts
          .where((p) => p.type == 'text')
          .map((p) => p.text ?? ''));
    flush();

    var last = m;
    var j = i + 1;
    while (j < items.length &&
        items[j].role != 'user' &&
        items[j].turn == m.turn) {
      final nx = items[j];
      if (nx.parts.any((p) => p.type == 'text' && (p.text ?? '').isNotEmpty)) {
        step
          ..clear()
          ..addAll(nx.parts
              .where((p) => p.type == 'text')
              .map((p) => p.text ?? ''));
        flush();
        last = nx;
      }
      j++;
    }
    final mergedText = stepTexts.join('\n\n');
    final bubble = (
      id: last.id,
      role: 'assistant',
      turn: m.turn,
      parts: [Part(id: last.id, type: 'text', text: mergedText)],
      time: last.time,
    );
    for (var k = i; k < j; k++) {
      out[k] = bubble;
    }
    i = j;
  }
  return out;
}

/// 回合摘要行：💭 思考 / 🛠 工具×N 折叠胶囊；[live] 时变为终端滚动日志框。
/// [trailingText] 放时间（最右，仅胶囊态显示）。
class TurnSummaryRow extends StatelessWidget {
  final TurnSummary summary;
  final VoidCallback onTap;
  final String? trailingText;
  final bool live;
  const TurnSummaryRow({
    super.key,
    required this.summary,
    required this.onTap,
    this.trailingText,
    this.live = false,
  });

  @override
  Widget build(BuildContext context) {
    if (live && summary.hasAny) {
      return TerminalLogBox(summary: summary, onTap: onTap);
    }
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

/// 终端日志行：思考文本行 / 工具执行行（带状态标记）
class _LogLine {
  final bool isTool;
  final String text;
  final String? status; // 工具状态：pending/running/completed/error
  const _LogLine._tool(this.text, this.status) : isTool = true;
  const _LogLine._reason(this.text)
      : isTool = false,
        status = null;
}

/// 实时滚动日志框（深色终端风）：
/// 新内容逐行滚入、自动滚到底部；可点击进入完整复盘面板。
class TerminalLogBox extends StatefulWidget {
  final TurnSummary summary;
  final VoidCallback onTap;
  const TerminalLogBox({
    super.key,
    required this.summary,
    required this.onTap,
  });

  @override
  State<TerminalLogBox> createState() => _TerminalLogBoxState();
}

class _TerminalLogBoxState extends State<TerminalLogBox>
    with SingleTickerProviderStateMixin {
  static const _lineH = 17.0;
  static const _maxVisible = 6; // 框内可见行数（超出的旧行丢弃）
  final _scroll = ScrollController();
  late final AnimationController _blink;
  int _lastCount = 0;
  List<_LogLine> _lines = const [];

  @override
  void initState() {
    super.initState();
    _blink = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 520))
      ..repeat(reverse: true);
    _rebuildLines(animate: false);
  }

  @override
  void didUpdateWidget(TerminalLogBox old) {
    super.didUpdateWidget(old);
    if (old.summary != widget.summary ||
        old.summary.reasoning != widget.summary.reasoning ||
        old.summary.tools.length != widget.summary.tools.length) {
      _rebuildLines(animate: true);
    }
  }

  @override
  void dispose() {
    _blink.dispose();
    _scroll.dispose();
    super.dispose();
  }

  static String _toolShort(Part t) {
    final raw = t.toolInput;
    if (raw == null) return '';
    if (raw is Map) {
      for (final k in const ['path', 'file', 'command', 'query', 'id']) {
        final v = raw[k];
        if (v is String && v.isNotEmpty) return v;
      }
      return raw.keys.isEmpty ? '' : raw.keys.first.toString();
    }
    return raw.toString();
  }

  static String _statusMark(String? st) {
    switch (st) {
      case 'pending':
        return '…';
      case 'running':
      case 'queued':
        return '···';
      case 'completed':
      case 'done':
      case 'succeeded':
        return '✓';
      case 'error':
      case 'failed':
        return '✗';
      default:
        return st == null || st.isEmpty ? '' : '·';
    }
  }

  void _rebuildLines({required bool animate}) {
    final out = <_LogLine>[];
    for (final l in widget.summary.reasoning.split('\n')) {
      final s = l.trim();
      if (s.isEmpty) continue;
      out.add(_LogLine._reason(s));
    }
    for (final t in widget.summary.tools) {
      final name = t.tool ?? 'tool';
      final short = _toolShort(t);
      final tail =
          t.toolStatus == 'completed' ? ' ✓' : ' ${_statusMark(t.toolStatus)}';
      out.add(_LogLine._tool(
          short.isEmpty ? '$name$tail' : '$name ${short.substring(0, short.length > 46 ? 46 : short.length)}$tail',
          t.toolStatus));
    }
    if (out.isEmpty) return;
    if (out.length > _maxVisible * 4) {
      out.removeRange(0, out.length - _maxVisible * 4);
    }
    setState(() => _lines = out);
    _lastCount = out.length;
    if (animate) _autoScroll();
  }

  void _autoScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final showMore = _lines.length > _maxVisible;
    final lines = showMore
        ? _lines.sublist(_lines.length - _maxVisible)
        : _lines;
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xF2101C33),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFF2A3B66), width: 1),
            boxShadow: const [
              BoxShadow(
                color: Color(0x22101C33),
                blurRadius: 8,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
                child: Row(
                  children: [
                    AnimatedBuilder(
                      animation: _blink,
                      builder: (_, __) => Container(
                        width: 6,
                        height: 6,
                        margin: const EdgeInsets.only(top: 2, right: 5),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color.lerp(
                              const Color(0xFF37D67A),
                              const Color(0x0037D67A),
                              _blink.value),
                        ),
                      ),
                    ),
                    const Text('live · 思考与工具进行中',
                        style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.4,
                            color: Color(0xFF7F93C4))),
                    const Spacer(),
                    const Icon(Icons.expand_more,
                        size: 13, color: Color(0xFF7F93C4)),
                  ],
                ),
              ),
              SizedBox(
                height: _lineH * _maxVisible,
                child: ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  itemCount: lines.length,
                  itemBuilder: (_, i) {
                    final l = lines[i];
                    final isNew = i >= lines.length - 3; // 最近 3 行滚入效果
                    final row = SizedBox(
                      height: _lineH,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (l.isTool)
                            const Padding(
                              padding: EdgeInsets.only(right: 5, top: 2),
                              child: Text('🛠',
                                  style: TextStyle(
                                      fontSize: _lineH - 6,
                                      height: 1.0,
                                      color: Color(0xFFFFC94D))),
                            )
                          else
                            const Padding(
                              padding: EdgeInsets.only(right: 5, top: 2),
                              child: Text('·',
                                  style: TextStyle(
                                      fontSize: _lineH - 6,
                                      height: 1.0,
                                      fontWeight: FontWeight.w800,
                                      color: Color(0xFF4F63A8))),
                            ),
                          Expanded(
                            child: Text(
                              l.text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: 'Menlo, Courier, monospace',
                                fontSize: 11.5,
                                height: _lineH / 11.5,
                                color: l.isTool
                                    ? const Color(0xFFFFD27A)
                                    : const Color(0xFFA9C2F5),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                    return isNew
                        ? TweenAnimationBuilder<double>(
                            key: ValueKey('${i}_${l.text}_$_lastCount'),
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOut,
                            tween: Tween<double>(begin: 0, end: 1),
                            builder: (_, v, child) => Opacity(
                                opacity: 0.15 + 0.85 * v,
                                child: Transform.translate(
                                    offset: Offset(0, (1 - v) * 7),
                                    child: child)),
                            child: row,
                          )
                        : row;
                  },
                ),
              ),
            ],
          ),
        ),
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