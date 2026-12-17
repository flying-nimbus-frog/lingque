import 'package:flutter/material.dart';

import '../api/protocol.dart';
import '../theme/lingque_theme.dart';
import 'permission_card.dart';
import 'prompt_result.dart';
import 'question_card.dart';

export 'prompt_result.dart';

/// 可关闭的底部抽屉承载问题表单：下滑/点空白关闭不提交任何内容。
Future<void> showQuestionPromptSheet(
  BuildContext context, {
  required QuestionAsk question,
  String? progressLabel,
  required Future<PromptResult> Function(Map<String, dynamic> answers) onSubmit,
  required Future<PromptResult> Function() onCancel,
  VoidCallback? onLater,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    isDismissible: true,
    enableDrag: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _PromptSheetFrame(
      child: QuestionCard(
        question: question,
        progressLabel: progressLabel,
        onSubmit: (answers) async {
          final res = await onSubmit(answers);
          if (res.close && ctx.mounted) Navigator.of(ctx).pop();
          return res;
        },
        onCancel: () async {
          if (!await confirmCancelQuestion(ctx)) {
            return const PromptResult.stay();
          }
          final res = await onCancel();
          if (res.close && ctx.mounted) Navigator.of(ctx).pop();
          return res;
        },
        onLater: () {
          onLater?.call();
          if (ctx.mounted) Navigator.of(ctx).pop();
        },
      ),
    ),
  );
}

/// 可关闭的底部抽屉承载权限确认。
Future<void> showPermissionPromptSheet(
  BuildContext context, {
  required PermissionAsk permission,
  String? progressLabel,
  required Future<PromptResult> Function(String response) onRespond,
  VoidCallback? onLater,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    isDismissible: true,
    enableDrag: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _PromptSheetFrame(
      child: PermissionCard(
        permission: permission,
        progressLabel: progressLabel,
        onRespond: (response) async {
          final res = await onRespond(response);
          if (res.close && ctx.mounted) Navigator.of(ctx).pop();
          return res;
        },
        onLater: () {
          onLater?.call();
          if (ctx.mounted) Navigator.of(ctx).pop();
        },
      ),
    ),
  );
}

/// 取消问题前的二次确认。
Future<bool> confirmCancelQuestion(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('取消回答？'),
      content: const Text('取消后该问题将被关闭，OpenCode 会按「未回答」继续或中止当前步骤。'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('继续回答')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: LqColors.danger),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('确认取消'),
        ),
      ],
    ),
  );
  return confirmed == true;
}

class _PromptSheetFrame extends StatelessWidget {
  final Widget child;
  const _PromptSheetFrame({required this.child});

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final maxH = MediaQuery.of(context).size.height * 0.78;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        constraints: BoxConstraints(maxHeight: maxH),
        decoration: const BoxDecoration(
          color: LqColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          border: Border(
            top: BorderSide(color: LqColors.line),
            left: BorderSide(color: LqColors.line),
            right: BorderSide(color: LqColors.line),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 9, bottom: 3),
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: LqColors.dim2,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Flexible(child: child),
          ],
        ),
      ),
    );
  }
}
