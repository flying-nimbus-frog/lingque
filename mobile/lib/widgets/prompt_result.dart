/// 处理结果：关闭抽屉，或留在抽屉内继续编辑并展示错误。
class PromptResult {
  final bool close;
  final String? error;
  const PromptResult.close()
      : close = true,
        error = null;
  const PromptResult.stay([this.error]) : close = false;
}
