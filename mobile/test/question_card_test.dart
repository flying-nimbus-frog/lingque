import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lingque/api/protocol.dart';
import 'package:lingque/widgets/prompt_result.dart';
import 'package:lingque/widgets/question_card.dart';

QuestionAsk _sample() => QuestionAsk.fromProps({
      'id': 'frm_test',
      'sessionID': 'ses_test',
      'title': '请选择方案',
      'fields': [
        {
          'key': 'plan',
          'type': 'string',
          'title': '方案',
          'required': true,
          'options': [
            {'value': 'A', 'label': '方案A'},
            {'value': 'B', 'label': '方案B'},
          ],
          'custom': false,
        },
        {
          'key': 'confirm',
          'type': 'boolean',
          'title': '是否继续',
          'required': true,
        },
        {
          'key': 'count',
          'type': 'integer',
          'title': '次数',
        },
      ],
    });

Future<void> _pump(
  WidgetTester tester, {
  required Future<PromptResult> Function(Map<String, dynamic>) onSubmit,
}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: QuestionCard(
        question: _sample(),
        onSubmit: onSubmit,
        onCancel: () async => const PromptResult.close(),
        onLater: () {},
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  testWidgets('未填必填项时校验拦截，不提交', (tester) async {
    Map<String, dynamic>? submitted;
    await _pump(tester, onSubmit: (a) async {
      submitted = a;
      return const PromptResult.close();
    });

    expect(find.text('请选择方案'), findsOneWidget);
    expect(find.text('方案A'), findsOneWidget);

    await tester.tap(find.text('提交回答'));
    await tester.pump();

    expect(submitted, isNull);
    expect(find.textContaining('请填写「方案」'), findsOneWidget);
  });

  testWidgets('多字段填写完整后一次性提交 answers', (tester) async {
    Map<String, dynamic>? submitted;
    await _pump(tester, onSubmit: (a) async {
      submitted = a;
      return const PromptResult.close();
    });

    await tester.tap(find.text('方案A'));
    await tester.tap(find.text('是'));
    await tester.enterText(find.byType(TextField), '3');
    await tester.pump();
    await tester.tap(find.text('提交回答'));
    await tester.pump();

    expect(submitted, equals({'plan': 'A', 'confirm': true, 'count': 3}));
  });
}
