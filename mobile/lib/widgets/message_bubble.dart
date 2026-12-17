import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../api/protocol.dart';
import '../theme/lingque_theme.dart';

const _linkColor = Color(0xFF4F7CFF);

/// 末尾标点（ASCII + 中文全角），用于从 URL 尾巴上剥掉，避免链接被污染
final _trailingPunct = RegExp(r'''[?!.,;:*_~…"'）)]+$''');

/// URL 可用的字符集：排除空白、引号、括号、以及中日韩文字/全角符号，
/// 避免 URL 后面紧跟中文时被整段吞进链接
const _urlCharClass =
    r'''[^\s<>"'`（）()\[\]\u4e00-\u9fff\u3400-\u4dbf\u3000-\u303f\uff00-\uffef\u3040-\u30ff\uac00-\ud7af]''';

/// 常见网站顶级域名白名单：裸域名（如 zhileai.net）只在这些后缀下才当链接，
/// 避免把 file.md、config.json、v1.2.3 等误判成链接
const _webTlds =
    r'''com|net|org|io|ai|co|me|tv|info|biz|app|dev|tech|online|site|store|shop|top|xyz|live|blog|pro|vip|name|cc|cloud|space|digital|design|media|news|video|game|one|mobi|asia|club|fun|cool|world|life|today|work|run|us|uk|de|fr|jp|kr|ru|au|ca|br|mx|nl|se|ch|it|es|pl|no|fi|dk|at|be|pt|gr|ie|tr|sg|hk|tw|my|th|vn|id|ph|nz|za|il|ae|in|cn''';

// ignore: prefer_interpolation_to_compose_strings
const _bareHost = r'''(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+(?:''' +
    _webTlds +
    r''')|(?:\d{1,3}\.){3}\d{1,3}|localhost''';

// ignore: prefer_interpolation_to_compose_strings
const _urlPattern = r'''(?:https?://''' +
    _urlCharClass +
    r'''+|www\.''' +
    _urlCharClass +
    r'''*|''' +
    _bareHost +
    r''')''' +
    r'''(?::\d{1,5})?''' +
    _urlCharClass +
    r'''*''';

// ignore: prefer_interpolation_to_compose_strings
const _backtickUrlPattern = r'''`(''' + _urlPattern + r''')`''';

/// 纯文本里的 URL（含反引号包裹的），让折叠预览也能识别
final _urlRegex = RegExp(_urlPattern, caseSensitive: false);

/// 没有协议时补上 http://（裸域名 / IP / localhost）
String _normalizeHref(String url) {
  final lower = url.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    return url;
  }
  return 'http://$url';
}

/// 把 raw 里的 URL 清理成可用的链接地址与显示文本
String _cleanUrl(String raw) {
  var s = raw.trim();
  while (s.startsWith('`')) {
    s = s.substring(1);
  }
  while (s.endsWith('`')) {
    s = s.substring(0, s.length - 1);
  }
  s = s.replaceFirst(_trailingPunct, '');
  return s;
}

Future<void> openLink(String? href) async {
  if (href == null || href.isEmpty) return;
  final uri = Uri.tryParse(href);
  if (uri == null || !uri.hasScheme) return;
  try {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {}
}

/// 自定义 markdown 内联语法：裸 URL（含 www.）自动转成链接，并剥掉全角标点。
/// flutter_markdown 的 inlineSyntaxes 会最先执行，优先级高于默认 autolink。
class _UrlInlineSyntax extends md.InlineSyntax {
  _UrlInlineSyntax() : super(_urlPattern, caseSensitive: false);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final raw = match[0]!;
    final clean = raw.replaceFirst(_trailingPunct, '');
    if (clean.length < 5) return false;
    final href = _normalizeHref(clean);
    final anchor = md.Element.text('a', clean)
      ..attributes['href'] = Uri.encodeFull(href);
    parser
      ..writeText()
      ..addNode(anchor);
    return true;
  }
}

/// 自定义 markdown 内联语法：反引号包起来的整段 URL（`` `http://x` ``）也能点。
class _BacktickUrlSyntax extends md.InlineSyntax {
  _BacktickUrlSyntax()
      : super(_backtickUrlPattern, startCharacter: 0x60, caseSensitive: false);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final raw = match[1]!;
    final clean = raw.replaceFirst(_trailingPunct, '');
    if (clean.length < 5) return false;
    final href = _normalizeHref(clean);
    final anchor = md.Element.text('a', clean)
      ..attributes['href'] = Uri.encodeFull(href);
    parser
      ..writeText()
      ..addNode(anchor);
    return true;
  }
}

/// 自定义代码块 builder：把代码块里的 URL 也变成可点击链接
class _CodeBlockLinkBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(BuildContext context, md.Element element,
      TextStyle? preferredStyle, TextStyle? parentStyle) {
    final text = element.textContent;
    if (text.isEmpty) return null;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1117),
        borderRadius: BorderRadius.circular(8),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: _LinkifiedText(
          text: text,
          style: const TextStyle(
              fontSize: 13,
              fontFamily: 'monospace',
              height: 1.4,
              color: Color(0xFFE6EDF3)),
        ),
      ),
    );
  }
}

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
  final VoidCallback onToggle;
  const _CollapsibleAnswer({
    required this.text,
    required this.expanded,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    if (expanded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MarkdownBody(
            data: text,
            inlineSyntaxes: [_UrlInlineSyntax(), _BacktickUrlSyntax()],
            builders: {'pre': _CodeBlockLinkBuilder()},
            styleSheet: MarkdownStyleSheet(
              p: const TextStyle(
                  fontSize: 15, height: 1.5, color: Color(0xFFE9ECF3)),
              strong: const TextStyle(
                  fontWeight: FontWeight.w700, color: Color(0xFFE9ECF3)),
              a: const TextStyle(
                  color: _linkColor, decoration: TextDecoration.underline),
              code: const TextStyle(
                  fontSize: 13,
                  fontFamily: 'monospace',
                  color: Color(0xFFE9ECF3),
                  backgroundColor: Color(0xFF1D2130)),
              codeblockDecoration: BoxDecoration(
                color: const Color(0xFF0D1117),
                borderRadius: BorderRadius.circular(8),
              ),
              codeblockPadding: const EdgeInsets.all(10),
              blockquoteDecoration: BoxDecoration(
                color: const Color(0xFF1D2130),
                borderRadius: BorderRadius.circular(6),
              ),
              blockquote: const TextStyle(color: Color(0xFF8790A4)),
              horizontalRuleDecoration: const BoxDecoration(
                border: Border(top: BorderSide(color: Color(0xFF242835))),
              ),
            ),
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
    final firstLine = text
        .trim()
        .split('\n')
        .firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
    // 单行内容无需展开
    final hasMore = text.trim() != firstLine;
    if (!hasMore) {
      return _LinkifiedText(
        text: firstLine,
        style: const TextStyle(
            fontSize: 15, height: 1.5, color: Color(0xFFE9ECF3)),
      );
    }
    return GestureDetector(
      onTap: onToggle,
      child: Stack(
        children: [
          _LinkifiedText(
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

/// 把纯文本里的 URL 自动识别为可点击链接
class _LinkifiedText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final int? maxLines;
  const _LinkifiedText({
    required this.text,
    required this.style,
    this.maxLines,
  });

  @override
  State<_LinkifiedText> createState() => _LinkifiedTextState();
}

class _LinkifiedTextState extends State<_LinkifiedText> {
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  List<TextSpan> _buildSpans() {
    final spans = <TextSpan>[];
    var last = 0;
    for (final m in _urlRegex.allMatches(widget.text)) {
      if (m.start > last) {
        spans.add(TextSpan(text: widget.text.substring(last, m.start)));
      }
      final raw = m[0]!;
      final clean = _cleanUrl(raw);
      final href = _normalizeHref(clean);
      final r = TapGestureRecognizer()..onTap = () => openLink(href);
      _recognizers.add(r);
      spans.add(TextSpan(
        text: clean,
        style: const TextStyle(
            color: _linkColor, decoration: TextDecoration.underline),
        recognizer: r,
      ));
      last = m.end;
    }
    if (last < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(last)));
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(style: widget.style, children: _buildSpans()),
      maxLines: widget.maxLines,
      overflow: widget.maxLines == null ? null : TextOverflow.ellipsis,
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
