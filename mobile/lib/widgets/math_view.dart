import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;

import '../theme/lingque_theme.dart';

const _mathInlineStyle = TextStyle(
  fontSize: 15,
  color: LqColors.fg,
);

/// 行内 `$...$` 数学公式语法
class InlineMathSyntax extends md.InlineSyntax {
  InlineMathSyntax()
      : super(r'\$(?!\$)((?:\\.|[^$\n])+?)\$', startCharacter: 0x24);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final content = match[1] ?? '';
    if (!isLikelyInlineMath(content)) return false;
    final node = md.Element.text('inline_math', content);
    parser
      ..writeText()
      ..addNode(node);
    return true;
  }
}

/// 行内 `\(...\)` 数学公式语法
class BackslashInlineMathSyntax extends md.InlineSyntax {
  BackslashInlineMathSyntax() : super(r'\\\((.+?)\\\)', startCharacter: 0x5c);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final content = match[1] ?? '';
    if (content.trim().isEmpty) return false;
    final node = md.Element.text('inline_math', content);
    parser
      ..writeText()
      ..addNode(node);
    return true;
  }
}

/// 避免把 `$5 and $10` 这类价格文本误判成公式
bool isLikelyInlineMath(String content) {
  if (content.isEmpty || content.length > 2000) return false;
  if (content.trim().isEmpty) return false;
  if (content.startsWith(' ') || content.endsWith(' ')) return false;
  if (content.contains('\n')) return false;
  return true;
}

/// 把 inline_math 节点渲染成内联 WidgetSpan
class InlineMathBuilder extends MarkdownElementBuilder {
  InlineMathBuilder();

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final tex = element.textContent.trim();
    if (tex.isEmpty) return null;
    return Text.rich(
      TextSpan(
        children: [
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Math.tex(
              tex,
              mathStyle: MathStyle.text,
              textStyle: _mathInlineStyle,
              onErrorFallback: (err) => Text(
                r'$' + tex + r'$',
                style: _mathInlineStyle.copyWith(color: LqColors.warning),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 块级公式卡片（```math / ```latex / ```tex，或独立的 $$...$$）
class MathBlockView extends StatelessWidget {
  final String tex;
  final String label;

  const MathBlockView({
    super.key,
    required this.tex,
    this.label = 'LATEX',
  });

  @override
  Widget build(BuildContext context) {
    final source = tex.trim();
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1117),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: LqColors.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
            color: LqColors.surface,
            child: Row(
              children: [
                const Icon(Icons.functions_rounded,
                    size: 14, color: LqColors.accent),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    label,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: LqColors.dim,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: source));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                          content: Text('已复制公式'),
                          duration: Duration(seconds: 1)),
                    );
                  },
                  tooltip: '复制 LaTeX',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints(minWidth: 30, minHeight: 30),
                  padding: const EdgeInsets.all(5),
                  splashRadius: 15,
                  icon: const Icon(Icons.copy_rounded,
                      size: 15, color: LqColors.dim),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: LqColors.line),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
            child: Math.tex(
              source,
              mathStyle: MathStyle.display,
              textStyle: const TextStyle(fontSize: 16, color: LqColors.fg),
              onErrorFallback: (err) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '公式解析失败：${err.messageWithType}',
                    style:
                        const TextStyle(fontSize: 12, color: LqColors.warning),
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    source,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontFamily: 'monospace',
                      color: LqColors.dim,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
