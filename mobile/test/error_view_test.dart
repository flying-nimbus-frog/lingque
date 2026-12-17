import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lingque/main.dart';

/// 验证：运行时设置 ErrorWidget.builder 后，build 抛异常时渲染 AppErrorView
/// 而非默认灰色 ErrorWidget。
void main() {
  testWidgets('ErrorWidget.builder shows AppErrorView instead of grey',
      (tester) async {
    final original = ErrorWidget.builder;
    ErrorWidget.builder = (details) => AppErrorView(details: details);

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (_) => throw StateError('Bad state: No element'),
      ),
    ));
    // 消费掉 build 抛出的原始异常（框架已接入 ErrorWidget，不视为测试失败）
    final raw = tester.takeException();
    expect(raw, isA<StateError>());
    await tester.pump();

    expect(find.byType(AppErrorView), findsOneWidget);
    // 错误信息可见（对用户来说可反馈）
    expect(find.textContaining('Bad state: No element'), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    // 测试框架校验 ErrorWidget.builder 未被改动，body 内恢复原值
    ErrorWidget.builder = original;
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
