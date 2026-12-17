import 'dart:convert';

import 'package:flutter/material.dart';

import '../api/protocol.dart';
import '../theme/lingque_theme.dart';
import 'prompt_result.dart';

/// 权限确认（嵌入底部抽屉）：总是允许 / 允许一次 / 拒绝 / 稍后。
/// 表单类问题由 QuestionCard 处理，不再混用本组件。
class PermissionCard extends StatefulWidget {
  final PermissionAsk permission;
  final String? progressLabel;
  final Future<PromptResult> Function(String response) onRespond;
  final VoidCallback onLater;

  const PermissionCard({
    super.key,
    required this.permission,
    this.progressLabel,
    required this.onRespond,
    required this.onLater,
  });

  @override
  State<PermissionCard> createState() => _PermissionCardState();
}

class _PermissionCardState extends State<PermissionCard> {
  bool _busy = false;
  String? _error;

  String get _inputText {
    final input = widget.permission.input;
    if (input == null) return '';
    if (input is String) return input;
    return const JsonEncoder.withIndent('  ').convert(input);
  }

  Future<void> _respond(String response) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final res = await widget.onRespond(response);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = res.close ? null : res.error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final permission = widget.permission;
    final isQuestionGate = permission.tool == 'question';
    final input = _inputText;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 14, 4),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: isQuestionGate ? LqColors.infoBg : LqColors.warningBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isQuestionGate
                        ? const Color(0xFF2A3B66)
                        : const Color(0xFF453518),
                  ),
                ),
                child: Icon(
                  isQuestionGate
                      ? Icons.help_outline_rounded
                      : Icons.shield_outlined,
                  size: 18,
                  color: isQuestionGate ? LqColors.accent : LqColors.warning,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isQuestionGate ? '允许 OpenCode 向你提问？' : '需要你的授权',
                  style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: LqColors.fg),
                ),
              ),
              if (widget.progressLabel != null)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: LqColors.warningBg,
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(color: const Color(0xFF453518)),
                  ),
                  child: Text(widget.progressLabel!,
                      style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: LqColors.warning)),
                ),
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (permission.userText?.isNotEmpty ?? false)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(permission.userText!,
                        style: const TextStyle(
                            fontSize: 14, height: 1.5, color: LqColors.fg)),
                  ),
                if (isQuestionGate)
                  const Text(
                    '这是提问前的权限确认。允许后会弹出具体的问题卡片（选项 / 填写框）。',
                    style: TextStyle(
                        fontSize: 13, height: 1.6, color: LqColors.dim),
                  )
                else ...[
                  Text(permission.tool,
                      style:
                          const TextStyle(fontSize: 13, color: LqColors.dim)),
                  if (input.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(top: 8),
                      padding: const EdgeInsets.all(10),
                      constraints: const BoxConstraints(maxHeight: 180),
                      decoration: BoxDecoration(
                        color: LqColors.surfaceAlt,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: LqColors.line),
                      ),
                      child: SingleChildScrollView(
                        child: Text(input,
                            style: const TextStyle(
                                fontSize: 12,
                                fontFamily: 'monospace',
                                color: LqColors.fg)),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        if (_error != null)
          Container(
            margin: const EdgeInsets.fromLTRB(18, 4, 18, 0),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: LqColors.dangerBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF4A2724)),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline,
                    size: 16, color: LqColors.danger),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(_error!,
                      style: const TextStyle(
                          fontSize: 12, color: LqColors.danger)),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
          child: Column(
            children: [
              Row(
                children: [
                  _ActionButton(
                      label: '稍后', onTap: _busy ? null : widget.onLater),
                  const SizedBox(width: 6),
                  _ActionButton(
                    label: '拒绝',
                    color: LqColors.danger,
                    onTap: _busy ? null : () => _respond('reject'),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _PrimaryButton(
                      label: isQuestionGate ? '允许并继续' : '允许一次',
                      busy: _busy,
                      onTap: () => _respond('once'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 40,
                child: TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: LqColors.success,
                    side: const BorderSide(color: LqColors.line),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: _busy ? null : () => _respond('always'),
                  child: const Text('总是允许',
                      style:
                          TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ActionButton extends StatelessWidget {
  final String label;
  final Color? color;
  final VoidCallback? onTap;
  const _ActionButton({required this.label, this.color, this.onTap});

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        foregroundColor: color ?? LqColors.dim,
        side: const BorderSide(color: LqColors.line),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        minimumSize: const Size(0, 44),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      onPressed: onTap,
      child: Text(label, style: const TextStyle(fontSize: 13)),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  final String label;
  final bool busy;
  final VoidCallback? onTap;
  const _PrimaryButton({
    required this.label,
    required this.busy,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: busy ? null : onTap,
      child: Container(
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: busy ? null : LqColors.brandGradient,
          color: busy ? const Color(0xFF3A4054) : null,
          borderRadius: BorderRadius.circular(12),
        ),
        child: busy
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white),
              )
            : Text(
                label,
                style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Colors.white),
              ),
      ),
    );
  }
}
