import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// AI 数据使用同意（Guideline 5.1.1(i) / 5.1.2(i)）：
/// 首次发送数据前在 App 内征询，明确"发送什么、发给谁"，并持久记录。
const _kConsent = 'ai_data_consent';

Future<bool> aiDataConsentGranted() async {
  final p = await SharedPreferences.getInstance();
  return p.getBool(_kConsent) ?? false;
}

Future<void> setAiDataConsent(bool yes) async {
  final p = await SharedPreferences.getInstance();
  await p.setBool(_kConsent, yes);
}

const String kAiDataConsentExplain =
    '为让 AI 帮你完成任务，当你发送消息或执行任务时，以下内容会发送到你配置的第三方 AI 服务'
    '（如 DeepSeek、OpenAI、Anthropic、OpenRouter 等）用于生成回复：\n'
    '• 你的提问与指令\n'
    '• 任务执行所需的文件内容、目录与代码片段（在你授权的工作目录内）\n\n'
    '数据仅用于完成你的请求，不会用于其它用途。你可以随时在「我 → 数据与隐私」查看或撤回同意。';

/// 若已同意返回 true；未同意则弹出同意对话框，由用户决定。
Future<bool> ensureAiDataConsent(BuildContext context) async {
  if (await aiDataConsentGranted()) return true;
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: const Text('使用 AI 前的数据说明'),
      content: const SingleChildScrollView(
        child: Text(kAiDataConsentExplain,
            style: TextStyle(fontSize: 14, height: 1.5)),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('不同意'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('同意并使用'),
        ),
      ],
    ),
  );
  if (ok == true) {
    await setAiDataConsent(true);
    return true;
  }
  return false;
}
