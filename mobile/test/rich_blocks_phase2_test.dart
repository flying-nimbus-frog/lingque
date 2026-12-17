import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart' show Math;
import 'package:flutter_test/flutter_test.dart';

import 'package:lingque/api/protocol.dart';
import 'package:lingque/widgets/code_block_view.dart';
import 'package:lingque/widgets/html_preview_page.dart';
import 'package:lingque/widgets/math_view.dart';
import 'package:lingque/widgets/message_bubble.dart';
import 'package:lingque/widgets/rich_blocks.dart';
import 'package:lingque/widgets/rich_data_views.dart';
import 'package:lingque/widgets/svg_block.dart';

Future<void> pumpMarkdown(WidgetTester tester, String text) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: MessageBubble(
          role: 'assistant',
          running: true,
          parts: [
            Part.fromJson({'id': 'p1', 'type': 'text', 'text': text}),
          ],
        ),
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  test('块级数学公式预处理', () {
    expect(
      normalizeMarkdownMath('前\n\$\$\na^2+b^2=c^2\n\$\$\n后'),
      contains('```math\na^2+b^2=c^2\n```'),
    );
    expect(normalizeMarkdownMath(r'$$x=1$$'), contains('```math\nx=1\n```'));
    expect(normalizeMarkdownMath(r'\[x^2\]'), contains('```math\nx^2\n```'));
    const fenced = '```tex\n\$\$\nraw\n\$\$\n```';
    expect(normalizeMarkdownMath(fenced), fenced);
  });

  test('CSV/TSV 解析支持引号和分隔符', () {
    final rows =
        parseDelimited('name,note\n"Alice, A.","line ""1"""\nBob,ok', ',');
    expect(rows.length, 3);
    expect(rows[1], ['Alice, A.', 'line "1"']);
    expect(parseDelimited('a\tb\n1\t2', '\t'), [
      ['a', 'b'],
      ['1', '2']
    ]);
  });

  test('SVG 安全校验', () {
    expect(validateSvg('<svg><rect width="1" height="1"/></svg>'), isNull);
    expect(validateSvg('<svg><script>alert(1)</script></svg>'), isNotNull);
    expect(
      validateSvg('<svg><image href="https://evil.example/x.png"/></svg>'),
      isNotNull,
    );
    expect(validateSvg('<div>not svg</div>'), isNotNull);
  });

  test('HTML 预览文档注入 CSP', () {
    final wrapped = buildHtmlPreviewDocument('<p>hello</p>');
    expect(wrapped, contains('Content-Security-Policy'));
    expect(wrapped, contains("default-src 'none'"));
    expect(wrapped, contains('<p>hello</p>'));
    final full = buildHtmlPreviewDocument(
        '<html><head><title>x</title></head><body>ok</body></html>');
    expect(full, contains('Content-Security-Policy'));
    expect(full, contains('<title>x</title>'));
  });

  testWidgets('行内数学公式渲染', (WidgetTester tester) async {
    await pumpMarkdown(tester, r'质能方程 $E = mc^2$ 结论');
    expect(find.byType(Math), findsOneWidget);
    expect(find.textContaining('质能方程'), findsOneWidget);
  });

  testWidgets('块级 Math 渲染', (WidgetTester tester) async {
    await pumpMarkdown(tester, '```math\n\\frac{a}{b} = c\n```');
    expect(find.byType(MathBlockView), findsOneWidget);
    expect(find.byType(Math), findsOneWidget);
  });

  testWidgets('Diff / JSON / YAML / CSV 块渲染', (WidgetTester tester) async {
    await pumpMarkdown(tester, '```diff\n@@ -1 +1 @@\n-old\n+new\n```');
    expect(find.byType(DiffBlockView), findsOneWidget);

    await pumpMarkdown(
        tester, '```json\n{"name":"灵雀","count":2,"ok":true}\n```');
    expect(find.byType(DataTreeBlock), findsOneWidget);

    await pumpMarkdown(tester, '```yaml\nserver:\n  port: 8080\n```');
    expect(find.byType(DataTreeBlock), findsOneWidget);

    await pumpMarkdown(tester, '```csv\nname,age\nAlice,30\nBob,25\n```');
    expect(find.byType(CsvTableBlock), findsOneWidget);
    expect(find.text('Alice'), findsOneWidget);
  });

  testWidgets('JSON 解析失败回退源码', (WidgetTester tester) async {
    await pumpMarkdown(tester, '```json\n{not valid json}\n```');
    expect(find.byType(JsonTreeBlock), findsOneWidget);
    final code = tester.widget<CodeBlockView>(find.byType(CodeBlockView));
    expect(code.errorText, contains('JSON 解析失败'));
  });

  testWidgets('ANSI 终端输出去控制码并着色', (WidgetTester tester) async {
    await pumpMarkdown(tester, '```ansi\n\x1b[31mred\x1b[0m normal\n```');
    final block = tester.widget<CodeBlockView>(find.byType(CodeBlockView));
    expect(block.ansi, isTrue);
    final selectable =
        tester.widget<SelectableText>(find.byType(SelectableText));
    final span = selectable.textSpan!;
    expect(span.toPlainText(), 'red normal');
    final first = span.children!.first as TextSpan;
    expect(first.text, 'red');
    expect(first.style?.color, const Color(0xFFE06C75));
  });

  testWidgets('SVG 预览和源码切换', (WidgetTester tester) async {
    const svg =
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="red"/></svg>';
    await tester.pumpWidget(const MaterialApp(
      home:
          Scaffold(body: SingleChildScrollView(child: SvgBlockView(code: svg))),
    ));
    await tester.pump();
    expect(find.byTooltip('查看源码'), findsOneWidget);
    await tester.tap(find.byTooltip('查看源码'));
    await tester.pump();
    expect(find.byTooltip('预览 SVG'), findsOneWidget);
  });

  testWidgets('HTML 块默认显示源码并提供预览按钮', (WidgetTester tester) async {
    await pumpMarkdown(tester, '```html\n<h1>Hello</h1>\n```');
    expect(find.byTooltip('预览 HTML'), findsOneWidget);
    expect(find.byType(CodeBlockView), findsOneWidget);
  });
}
