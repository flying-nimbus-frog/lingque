import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import '../api/protocol.dart';
import '../theme/lingque_theme.dart';
import 'linkified_text.dart';
import 'rich_blocks.dart';

const _stateColors = {
  'pending': Color(0xFF6B7385),
  'running': Color(0xFFD99A2B),
  'completed': Color(0xFF35C07A),
  'error': Color(0xFFE5544B),
  'cancelled': Color(0xFF6B7385),
};

/// 全局展开状态注册：屏幕级悬浮「收起」按钮用
class BubbleExpansion {
  static final ValueNotifier<int> count = ValueNotifier(0);
  static final List<VoidCallback> _collapseFns = [];

  static void register(VoidCallback fn) {
    if (!_collapseFns.contains(fn)) {
      _collapseFns.add(fn);
      count.value = _collapseFns.length;
    }
  }

  static void unregister(VoidCallback fn) {
    _collapseFns.remove(fn);
    count.value = _collapseFns.length;
  }

  /// 折叠所有展开的回答
  static void collapseAll() {
    for (final fn in _collapseFns.toList()) {
      fn();
    }
  }
}

class ToolCard extends StatelessWidget {
  final Part part;
  const ToolCard({super.key, required this.part});

  @override
  Widget build(BuildContext context) {
    final status = part.toolStatus;
    final color = _stateColors[status] ?? const Color(0xFF6B7385);
    String body = '';
    final input = part.toolInput;
    if (input != null) {
      body = _pretty(input);
      if (body.length > 400) body = '${body.substring(0, 400)}…';
    }
    final output = (part.state is Map) ? part.state!['output'] : null;
    if (status == 'completed' && output != null) {
      var out = _pretty(output);
      if (out.length > 200) out = '${out.substring(0, 200)}…';
      body = body.isEmpty ? '输出: $out' : '$body\n\n输出: $out';
    }
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFF111319),
        border: Border.all(color: color.withAlpha(90)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  part.tool ?? 'tool',
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
              Text(status,
                  style: TextStyle(
                      fontSize: 11, color: color, letterSpacing: 0.5)),
            ],
          ),
          if (body.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(body,
                  style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF8790A4),
                      fontFamily: 'monospace')),
            ),
        ],
      ),
    );
  }

  static String _pretty(dynamic v) {
    if (v is String) return v;
    return const JsonEncoder.withIndent('  ').convert(v);
  }
}

class MessageBubble extends StatefulWidget {
  final String role;
  final List<Part> parts;
  final bool running;
  final Widget Function(BuildContext context, Attachment attachment)?
      attachmentBuilder;
  const MessageBubble({
    super.key,
    required this.role,
    required this.parts,
    this.running = false,
    this.attachmentBuilder,
  });

  @override
  State<MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<MessageBubble> {
  bool _expanded = false;
  late final VoidCallback _collapseFn;

  @override
  void initState() {
    super.initState();
    _collapseFn = () {
      if (mounted) setState(() => _expanded = false);
    };
  }

  @override
  void dispose() {
    BubbleExpansion.unregister(_collapseFn);
    super.dispose();
  }

  void _toggle() {
    // 只有用户主动把"已折叠"的回答展开时才注册悬浮收起按钮；
    // 运行中自动展开、或点击收起都不触发注册，避免按钮莫名常驻
    final wasExpanded = widget.running || _expanded;
    setState(() => _expanded = !_expanded);
    final nowExpanded = widget.running || _expanded;
    if (nowExpanded && !wasExpanded) {
      BubbleExpansion.register(_collapseFn);
    } else if (!nowExpanded) {
      BubbleExpansion.unregister(_collapseFn);
    }
  }

  String get _bodyText => widget.parts
      .where((p) => p.type == 'text' && (p.text ?? '').isNotEmpty)
      .map((p) => p.text!)
      .join('\n');

  void _copy() {
    final text = _bodyText;
    if (text.isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已复制'), duration: Duration(seconds: 1)));
  }

  @override
  Widget build(BuildContext context) {
    final isUser = widget.role == 'user';
    // 思考/工具已由回合级胶囊行折叠展示（turn_summary.dart），气泡只显示正文；
    // 时间统一显示在回合摘要行最右侧
    final textParts = widget.parts
        .where((p) => p.type == 'text' && (p.text ?? '').isNotEmpty)
        .toList();
    final attachments = widget.parts
        .where((p) => p.isAttachment && p.attachment != null)
        .map((p) => p.attachment!)
        .toList();
    final showExpanded = widget.running || _expanded;
    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      tween: Tween(begin: 0, end: 1),
      builder: (_, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(
          offset: Offset(0, (1 - v) * 8),
          child: child,
        ),
      ),
      child: Align(
        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: GestureDetector(
          onLongPress: _copy,
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 6),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            constraints: BoxConstraints(
                maxWidth: MediaQuery.of(context).size.width * 0.88),
            decoration: BoxDecoration(
              gradient: isUser ? LqColors.brandGradient : null,
              color: isUser ? null : const Color(0xFF15171E),
              border:
                  isUser ? null : Border.all(color: const Color(0xFF242835)),
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(16),
                topRight: const Radius.circular(16),
                bottomLeft: Radius.circular(isUser ? 16 : 4),
                bottomRight: Radius.circular(isUser ? 4 : 16),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (textParts.isNotEmpty)
                  isUser
                      ? Text(
                          _bodyText,
                          style: const TextStyle(
                              fontSize: 15, height: 1.5, color: Colors.white),
                        )
                      : _CollapsibleAnswer(
                          text: _bodyText,
                          expanded: showExpanded,
                          streaming: widget.running,
                          onToggle: _toggle,
                        ),
                if (attachments.isNotEmpty) ...[
                  if (textParts.isNotEmpty) const SizedBox(height: 8),
                  for (var i = 0; i < attachments.length; i++) ...[
                    if (i > 0) const SizedBox(height: 6),
                    if (widget.attachmentBuilder != null)
                      widget.attachmentBuilder!(context, attachments[i])
                    else
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: const Color(0xFF111319),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFF242835)),
                        ),
                        child: Text(attachments[i].name,
                            style: const TextStyle(
                                fontSize: 12, color: Color(0xFFE9ECF3))),
                      ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 助手正文：默认折叠成一行（保留第一行），点击展开/收起
class _CollapsibleAnswer extends StatelessWidget {
  final String text;
  final bool expanded;
  final bool streaming;
  final VoidCallback onToggle;
  const _CollapsibleAnswer({
    required this.text,
    required this.expanded,
    required this.streaming,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    if (expanded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MarkdownBody(
            data: normalizeMarkdownMath(text),
            inlineSyntaxes: lingqueMarkdownInlineSyntaxes(),
            builders: lingqueMarkdownBuilders(streaming: streaming),
            styleSheet: lingqueMarkdownStyleSheet(fontSize: 15),
            onTapLink: (_, href, __) => openLink(href),
          ),
          GestureDetector(
            onTap: onToggle,
            child: const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('▾ 收起',
                  style: TextStyle(fontSize: 12, color: Color(0xFF6B7385))),
            ),
          ),
        ],
      );
    }
    final firstLine = collapsedPreviewText(text);
    // 单行内容无需展开
    final hasMore = text.trim() != firstLine || text.trim().contains('\n');
    if (!hasMore) {
      return LinkifiedText(
        text: firstLine,
        style: const TextStyle(
            fontSize: 15, height: 1.5, color: Color(0xFFE9ECF3)),
      );
    }
    return GestureDetector(
      onTap: onToggle,
      child: Stack(
        children: [
          LinkifiedText(
            text: firstLine,
            maxLines: 1,
            style: const TextStyle(
                fontSize: 15, height: 1.5, color: Color(0xFFE9ECF3)),
          ),
          Positioned(
            right: 0,
            bottom: -2,
            child: Container(
              padding: const EdgeInsets.only(left: 4, top: 6),
              color: const Color(0xFF15171E),
              child: const Text('▾ 展开',
                  style: TextStyle(fontSize: 12, color: Color(0xFF6B7385))),
            ),
          ),
        ],
      ),
    );
  }
}

/// 工具执行摘要：回合级折叠条，默认只显示统计，展开看细节
class ToolSummaryStrip extends StatefulWidget {
  final List<Part> tools;
  const ToolSummaryStrip({super.key, required this.tools});

  @override
  State<ToolSummaryStrip> createState() => _ToolSummaryStripState();
}

class _ToolSummaryStripState extends State<ToolSummaryStrip> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final tools = widget.tools;
    if (tools.isEmpty) return const SizedBox.shrink();
    final counts = <String, int>{};
    var running = false;
    for (final t in tools) {
      final name = t.tool ?? 'tool';
      counts[name] = (counts[name] ?? 0) + 1;
      if (t.toolStatus == 'running' || t.toolStatus == 'pending') {
        running = true;
      }
    }
    final summary =
        counts.entries.map((e) => '${e.key}×${e.value}').join(' · ');
    final label = _expanded
        ? '收起工具详情'
        : running
            ? '🔧 执行中：$summary（点击查看）'
            : '🛠 已执行工具：$summary（点击查看）';
    return GestureDetector(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Container(
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0xFF241C0E),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFF453518)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text('🛠', style: TextStyle(fontSize: 12)),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    label,
                    style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFD99A2B)),
                  ),
                ),
              ],
            ),
            if (_expanded)
              for (final t in tools) ToolCard(part: t),
          ],
        ),
      ),
    );
  }
}

/// 思考内容：折叠为单行横向滚动条，点击展开/收起
class ReasoningStrip extends StatefulWidget {
  final String text;
  final bool thinking;
  const ReasoningStrip({super.key, required this.text, this.thinking = false});

  @override
  State<ReasoningStrip> createState() => _ReasoningStripState();
}

class _ReasoningStripState extends State<ReasoningStrip> {
  bool _expanded = false;
  final _scrollCtrl = ScrollController();

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    final label = _expanded
        ? '收起思考'
        : widget.thinking
            ? '🤔 思考中…'
            : '💭 已思考 · 点击展开';
    return GestureDetector(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Container(
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0xFF16213D),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFF2A3B66)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text('💭', style: TextStyle(fontSize: 12)),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(label,
                      style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF4F7CFF))),
                ),
              ],
            ),
            if (text.isNotEmpty)
              _expanded
                  ? Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(text,
                          style: const TextStyle(
                              fontSize: 13,
                              height: 1.5,
                              color: Color(0xFF8790A4))),
                    )
                  : SingleChildScrollView(
                      controller: _scrollCtrl,
                      scrollDirection: Axis.horizontal,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(text,
                            maxLines: 1,
                            style: const TextStyle(
                                fontSize: 12, color: Color(0xFF8790A4))),
                      ),
                    ),
          ],
        ),
      ),
    );
  }
}
