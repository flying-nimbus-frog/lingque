import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;

import '../theme/lingque_theme.dart';
import 'code_block_view.dart';
import 'html_preview_page.dart';
import 'linkified_text.dart';
import 'math_view.dart';
import 'mermaid_view.dart';
import 'rich_data_views.dart';
import 'svg_block.dart';

/// 自定义 markdown 内联语法：裸 URL（含 www.）自动转成链接，并剥掉全角标点。
class UrlInlineSyntax extends md.InlineSyntax {
  UrlInlineSyntax() : super(urlPattern, caseSensitive: false);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final raw = match[0]!;
    final clean = raw.replaceFirst(trailingPunct, '');
    if (clean.length < 5) return false;
    final href = normalizeHref(clean);
    final anchor = md.Element.text('a', clean)
      ..attributes['href'] = Uri.encodeFull(href);
    parser
      ..writeText()
      ..addNode(anchor);
    return true;
  }
}

/// 自定义 markdown 内联语法：反引号包起来的整段 URL（`` `http://x` ``）也能点。
class BacktickUrlSyntax extends md.InlineSyntax {
  BacktickUrlSyntax()
      : super(backtickUrlPattern, startCharacter: 0x60, caseSensitive: false);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final raw = match[1]!;
    final clean = raw.replaceFirst(trailingPunct, '');
    if (clean.length < 5) return false;
    final href = normalizeHref(clean);
    final anchor = md.Element.text('a', clean)
      ..attributes['href'] = Uri.encodeFull(href);
    parser
      ..writeText()
      ..addNode(anchor);
    return true;
  }
}

List<md.InlineSyntax> lingqueMarkdownInlineSyntaxes() => [
      UrlInlineSyntax(),
      BacktickUrlSyntax(),
      InlineMathSyntax(),
      BackslashInlineMathSyntax(),
    ];

Map<String, MarkdownElementBuilder> lingqueMarkdownBuilders({
  bool streaming = false,
}) =>
    {
      'pre': RichMarkdownBlockBuilder(streaming: streaming),
      'inline_math': InlineMathBuilder(),
    };

/// 从 markdown 的 pre 元素中解析代码语言和内容
({String language, String code})? parseCodeBlockElement(md.Element element) {
  if (element.tag != 'pre') return null;
  md.Element? codeElement;
  void visit(md.Node node) {
    if (node is md.Element && node.tag == 'code') {
      codeElement ??= node;
      return;
    }
    if (node is md.Element) {
      for (final child in node.children ?? const <md.Node>[]) {
        visit(child);
      }
    }
  }

  visit(element);
  final codeClass = codeElement?.attributes['class'] ?? '';
  final match = RegExp(r'(?:^|\s)language-([^\s]+)').firstMatch(codeClass);
  final language = (match?.group(1) ?? '').trim().toLowerCase();
  var code = codeElement?.textContent ?? element.textContent;
  code = _decodeHtmlEntities(code);
  if (code.endsWith('\n')) code = code.substring(0, code.length - 1);
  return (language: language, code: code);
}

/// 富文本代码块分发器：mermaid 走图表渲染，其余走原生代码高亮
class RichMarkdownBlockBuilder extends MarkdownElementBuilder {
  final bool streaming;

  RichMarkdownBlockBuilder({this.streaming = false});

  @override
  bool isBlockElement() => true;

  /// flutter_markdown 会把 pre 内部的代码文本交给 builder；
  /// 返回占位 widget 以保持其 inline 栈平衡，真实内容由下面的自定义块渲染。
  @override
  Widget? visitText(md.Text text, TextStyle? preferredStyle) =>
      const SizedBox.shrink();

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    if (element.tag != 'pre') return null;
    final parsed = parseCodeBlockElement(element);
    if (parsed == null) return null;
    final language = parsed.language;
    final code = parsed.code;
    if (language == 'mermaid' || language == 'mmd') {
      return MermaidBlock(code: code, streaming: streaming);
    }
    switch (language) {
      case 'diff':
      case 'patch':
        return DiffBlockView(code: code);
      case 'json':
        return JsonTreeBlock(code: code);
      case 'yaml':
      case 'yml':
        return YamlTreeBlock(code: code);
      case 'csv':
        return CsvTableBlock(code: code, delimiter: ',', label: 'CSV');
      case 'tsv':
        return CsvTableBlock(code: code, delimiter: '\t', label: 'TSV');
      case 'svg':
        return SvgBlockView(code: code);
      case 'math':
      case 'latex':
      case 'tex':
        return MathBlockView(
          tex: code,
          label: language == 'math' ? 'MATH' : 'LATEX',
        );
      case 'html':
      case 'htm':
        return CodeBlockView(
          language: language,
          code: code,
          onPreview: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => HtmlPreviewPage(code: code),
            ),
          ),
          previewTooltip: '预览 HTML',
        );
    }
    final looksAnsi =
        const ['ansi', 'terminal', 'console', 'log'].contains(language) ||
            RegExp(r'\x1B\[[0-9;]*m').hasMatch(code);
    if (looksAnsi) {
      return CodeBlockView(language: language, code: code, ansi: true);
    }
    return CodeBlockView(language: language, code: code);
  }
}

/// 折叠态仅显示第一行；以代码块 / Mermaid 开头时显示更友好的占位提示
String collapsedPreviewText(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return '';
  final first = trimmed
      .split('\n')
      .map((l) => l.trim())
      .firstWhere((l) => l.isNotEmpty, orElse: () => '');
  final fence = RegExp(r'^```\s*([A-Za-z0-9_+-]+)?\s*$').firstMatch(first);
  if (fence != null) {
    final lang = (fence.group(1) ?? '').toLowerCase();
    if (lang == 'mermaid' || lang == 'mmd') {
      return '📊 Mermaid 图表 · 点击展开';
    }
    if (lang.isEmpty) return '🧩 代码块 · 点击展开';
    return '🧩 ${lang.toUpperCase()} 代码 · 点击展开';
  }
  return first;
}

String _decodeHtmlEntities(String text) {
  return text
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&');
}

/// 灵雀消息 / 文件预览共用的深色 Markdown 样式
MarkdownStyleSheet lingqueMarkdownStyleSheet({double fontSize = 15}) {
  return MarkdownStyleSheet(
    p: TextStyle(fontSize: fontSize, height: 1.5, color: LqColors.fg),
    pPadding: EdgeInsets.zero,
    a: const TextStyle(color: linkColor, decoration: TextDecoration.underline),
    em: const TextStyle(fontStyle: FontStyle.italic, color: LqColors.fg),
    strong: const TextStyle(fontWeight: FontWeight.w700, color: LqColors.fg),
    del: const TextStyle(
        decoration: TextDecoration.lineThrough, color: LqColors.dim),
    h1: TextStyle(
        fontSize: fontSize + 4,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: LqColors.fg),
    h2: TextStyle(
        fontSize: fontSize + 2,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: LqColors.fg),
    h3: TextStyle(
        fontSize: fontSize + 1,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: LqColors.fg),
    h4: TextStyle(
        fontSize: fontSize,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: LqColors.fg),
    h5: TextStyle(
        fontSize: fontSize,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: LqColors.fg),
    h6: TextStyle(
        fontSize: fontSize,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: LqColors.dim),
    h1Padding: EdgeInsets.zero,
    h2Padding: EdgeInsets.zero,
    h3Padding: EdgeInsets.zero,
    h4Padding: EdgeInsets.zero,
    h5Padding: EdgeInsets.zero,
    h6Padding: EdgeInsets.zero,
    code: TextStyle(
        fontSize: fontSize - 2,
        fontFamily: 'monospace',
        color: LqColors.fg,
        backgroundColor: LqColors.surfaceHigh),
    codeblockDecoration: const BoxDecoration(color: Colors.transparent),
    codeblockPadding: EdgeInsets.zero,
    blockquoteDecoration: BoxDecoration(
      color: LqColors.surfaceHigh,
      borderRadius: BorderRadius.circular(6),
    ),
    blockquotePadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    blockquote: const TextStyle(color: LqColors.dim),
    horizontalRuleDecoration: const BoxDecoration(
      border: Border(top: BorderSide(color: LqColors.line)),
    ),
    blockSpacing: 8,
    listIndent: 22,
    listBullet: TextStyle(fontSize: fontSize, color: LqColors.dim),
    listBulletPadding: const EdgeInsets.only(right: 4),
    checkbox: TextStyle(color: LqColors.accent, fontSize: fontSize),
    img: TextStyle(fontSize: fontSize, color: LqColors.dim),
    tableHead: TextStyle(
      fontSize: fontSize - 2,
      fontWeight: FontWeight.w700,
      color: LqColors.fg,
    ),
    tableBody: TextStyle(
      fontSize: fontSize - 2,
      height: 1.4,
      color: LqColors.fg,
    ),
    tableHeadAlign: TextAlign.left,
    tableBorder: TableBorder.all(color: LqColors.line, width: 1),
    tableColumnWidth: const IntrinsicColumnWidth(),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
    tableCellsDecoration: const BoxDecoration(color: LqColors.surface),
    tablePadding: const EdgeInsets.symmetric(vertical: 6),
    tableScrollbarThumbVisibility: false,
    tableVerticalAlignment: TableCellVerticalAlignment.middle,
  );
}

/// 把独立的 `$$...$$`、`\\[...\\]` 块级公式转成 ```math 代码块，
/// 不修改真实代码围栏内部内容。
String normalizeMarkdownMath(String text) {
  if (!text.contains(r'$') && !text.contains(r'\[')) return text;
  final lines = text.split('\n');
  final out = <String>[];
  var inFence = false;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trim();
    if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
      inFence = !inFence;
      out.add(line);
      continue;
    }
    if (inFence) {
      out.add(line);
      continue;
    }
    final sameLine = RegExp(r'^\s*\$\$(.+?)\$\$\s*$').firstMatch(line);
    if (sameLine != null && sameLine.group(1)!.trim().isNotEmpty) {
      out.add('```math');
      out.add(sameLine.group(1)!.trim());
      out.add('```');
      continue;
    }
    if (trimmed == r'$$') {
      final body = <String>[];
      var j = i + 1;
      while (j < lines.length && lines[j].trim() != r'$$') {
        body.add(lines[j]);
        j++;
      }
      if (j < lines.length) {
        out.add('```math');
        out.addAll(body);
        out.add('```');
        i = j;
        continue;
      }
    }
    if (trimmed == r'\[') {
      final body = <String>[];
      var j = i + 1;
      while (j < lines.length && lines[j].trim() != r'\]') {
        body.add(lines[j]);
        j++;
      }
      if (j < lines.length) {
        out.add('```math');
        out.addAll(body);
        out.add('```');
        i = j;
        continue;
      }
    }
    final sameBracket = RegExp(r'^\s*\\\[(.+?)\\\]\s*$').firstMatch(line);
    if (sameBracket != null && sameBracket.group(1)!.trim().isNotEmpty) {
      out.add('```math');
      out.add(sameBracket.group(1)!.trim());
      out.add('```');
      continue;
    }
    out.add(line);
  }
  return out.join('\n');
}
