import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;

import 'package:lingque/api/protocol.dart';
import 'package:lingque/widgets/code_block_view.dart';
import 'package:lingque/widgets/message_bubble.dart';
import 'package:lingque/widgets/mermaid_view.dart';
import 'package:lingque/widgets/rich_blocks.dart';

void main() {
  test('解析 fenced code 的语言与内容', () {
    final nodes = md.Document(extensionSet: md.ExtensionSet.gitHubWeb)
        .parse('```mermaid\ngraph TD\n  A[开始] --> B[结束]\n```');
    final pre = nodes.whereType<md.Element>().firstWhere((e) => e.tag == 'pre');
    final parsed = parseCodeBlockElement(pre);
    expect(parsed, isNotNull);
    expect(parsed!.language, 'mermaid');
    expect(parsed.code, 'graph TD\n  A[开始] --> B[结束]');
  });

  test('代码语言别名归一化', () {
    expect(normalizeCodeLanguage('PY'), 'python');
    expect(normalizeCodeLanguage('ts'), 'typescript');
    expect(normalizeCodeLanguage('sh'), 'bash');
    expect(normalizeCodeLanguage(''), 'plaintext');
  });

  test('折叠预览识别代码块和 Mermaid', () {
    expect(collapsedPreviewText('```mermaid\ngraph TD\nA-->B\n```'),
        '📊 Mermaid 图表 · 点击展开');
    expect(collapsedPreviewText('```dart\nvoid main() {}\n```'),
        '🧩 DART 代码 · 点击展开');
    expect(collapsedPreviewText('普通文本\n第二行'), '普通文本');
  });

  testWidgets('长代码块默认折叠并可展开', (WidgetTester tester) async {
    final code = List.generate(25, (i) => 'line $i').join('\n');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: CodeBlockView(language: 'dart', code: code),
        ),
      ),
    ));
    expect(find.text('▾ 展开全部（共 25 行）'), findsOneWidget);
    expect(find.byTooltip('复制代码'), findsOneWidget);
    await tester.tap(find.text('▾ 展开全部（共 25 行）'));
    await tester.pump();
    expect(find.text('▴ 收起代码'), findsOneWidget);
  });

  testWidgets('Mermaid 消息折叠提示与流式占位', (WidgetTester tester) async {
    const text = '```mermaid\ngraph TD\n  A[开始] --> B[结束]\n```';
    Part part() => Part.fromJson({
          'id': 'p1',
          'type': 'text',
          'text': text,
        });

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MessageBubble(role: 'assistant', parts: [part()]),
        ),
      ),
    ));
    expect(find.text('📊 Mermaid 图表 · 点击展开'), findsOneWidget);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child:
              MessageBubble(role: 'assistant', running: true, parts: [part()]),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('Mermaid 图表生成中…'), findsOneWidget);
  });

  test('Mermaid HTML 模板安全转义脚本内容', () {
    final html = buildMermaidHtml(
      '/* mermaid js */',
      'graph TD\n  A["</script><script>alert(1)</script>"] --> B',
      interactive: false,
    );
    expect(html.contains('</script><script>alert(1)'), isFalse);
    expect(html.contains(r'\u003c/script'), isTrue);
    expect(html.contains('MermaidBridge'), isTrue);
    expect(html.contains("securityLevel: 'strict'"), isTrue);
    final full =
        buildMermaidHtml('/*js*/', 'graph TD\nA-->B', interactive: true);
    expect(full.contains('user-scalable=yes'), isTrue);
  });

  testWidgets('Markdown 表格、标题和列表可以正常渲染', (WidgetTester tester) async {
    const text =
        '# 标题\n\n- 第一条\n- 第二条\n\n| 名称 | 数值 |\n| --- | --- |\n| A | 1 |';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MessageBubble(
            role: 'assistant',
            running: true,
            parts: [
              Part.fromJson({
                'id': 'p1',
                'type': 'text',
                'text': text,
              }),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('标题'), findsOneWidget);
    expect(find.text('第一条'), findsOneWidget);
    expect(find.text('名称'), findsOneWidget);
    expect(find.text('A'), findsOneWidget);
  });

  testWidgets('正文与代码块混排正常', (WidgetTester tester) async {
    const text =
        "# 标题\n\n说明文字\n\n```dart\nvoid main() { print('hi'); }\n```\n\n结尾";
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MessageBubble(
            role: 'assistant',
            running: true,
            parts: [
              Part.fromJson({
                'id': 'p1',
                'type': 'text',
                'text': text,
              }),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('说明文字'), findsOneWidget);
    expect(find.text('结尾'), findsOneWidget);
    expect(find.byType(CodeBlockView), findsOneWidget);
    expect(find.text('DART'), findsOneWidget);
  });
}
