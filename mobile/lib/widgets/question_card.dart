import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/protocol.dart';
import '../theme/lingque_theme.dart';
import 'prompt_result.dart';

/// 结构化问题表单（嵌入底部抽屉）：按字段类型渲染，必填校验通过后调用 onSubmit；
/// 失败由回调返回 PromptResult.stay(error) 留在卡片内重试，稍后/取消由外部关闭抽屉。
class QuestionCard extends StatefulWidget {
  final QuestionAsk question;
  final String? progressLabel;
  final Future<PromptResult> Function(Map<String, dynamic> answers) onSubmit;
  final Future<PromptResult> Function() onCancel;
  final VoidCallback onLater;

  const QuestionCard({
    super.key,
    required this.question,
    this.progressLabel,
    required this.onSubmit,
    required this.onCancel,
    required this.onLater,
  });

  @override
  State<QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<QuestionCard> {
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, String> _selected = {}; // string 选项值
  final Map<String, Set<String>> _multi = {}; // multiselect 选项值
  final Map<String, bool?> _bools = {};
  String? _validationError;
  String? _submitError;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    for (final f in widget.question.fields) {
      if (f.type == 'boolean') {
        _bools[f.key] = f.defaultValue is bool ? f.defaultValue as bool : null;
      } else if (f.type == 'multiselect') {
        final def = f.defaultValue;
        _multi[f.key] =
            def is List ? def.map((e) => e.toString()).toSet() : <String>{};
      } else if (f.type == 'string' && f.options.isNotEmpty) {
        final def = f.defaultValue;
        if (def is String && f.options.any((o) => o.value == def)) {
          _selected[f.key] = def;
        }
      } else {
        final def = f.defaultValue;
        _controllers[f.key] = TextEditingController(
          text: def == null ? '' : def.toString(),
        );
      }
    }
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, dynamic> _currentAnswers() {
    final out = <String, dynamic>{};
    for (final f in widget.question.fields) {
      if (!f.isVisible(out)) continue;
      switch (f.type) {
        case 'boolean':
          if (_bools[f.key] != null) out[f.key] = _bools[f.key];
          break;
        case 'multiselect':
          final vals = <String>[...?_multi[f.key]];
          final extra = _controllers[f.key]?.text.trim() ?? '';
          if (extra.isNotEmpty) vals.add(extra);
          if (vals.isNotEmpty) out[f.key] = vals;
          break;
        case 'string':
          if (f.options.isNotEmpty) {
            final custom = _controllers[f.key]?.text.trim() ?? '';
            final v = custom.isNotEmpty ? custom : (_selected[f.key] ?? '');
            if (v.isNotEmpty) out[f.key] = v;
          } else {
            final v = _controllers[f.key]?.text.trim() ?? '';
            if (v.isNotEmpty) out[f.key] = v;
          }
          break;
        case 'number':
          final s = _controllers[f.key]?.text.trim() ?? '';
          if (s.isNotEmpty) {
            final n = num.tryParse(s);
            if (n != null) out[f.key] = n;
          }
          break;
        case 'integer':
          final s = _controllers[f.key]?.text.trim() ?? '';
          if (s.isNotEmpty) {
            final n = int.tryParse(s);
            if (n != null) out[f.key] = n;
          }
          break;
        default:
          final s = _controllers[f.key]?.text.trim() ?? '';
          if (s.isNotEmpty) out[f.key] = s;
      }
    }
    return out;
  }

  String? _validate() {
    final answers = _currentAnswers();
    for (final f in widget.question.fields) {
      if (!f.isVisible(answers)) continue;
      final label = f.title.isEmpty ? f.key : f.title;
      if (f.type == 'number') {
        final s = _controllers[f.key]?.text.trim() ?? '';
        if (s.isNotEmpty && num.tryParse(s) == null) return '「$label」请输入数字';
      }
      if (f.type == 'integer') {
        final s = _controllers[f.key]?.text.trim() ?? '';
        if (s.isNotEmpty && int.tryParse(s) == null) return '「$label」请输入整数';
      }
      if (f.required && !answers.containsKey(f.key)) {
        return '请填写「$label」';
      }
      if (f.required && f.type == 'multiselect') {
        final v = answers[f.key];
        if (v is! List || v.isEmpty) return '请选择「$label」';
      }
    }
    return null;
  }

  Future<void> _submit() async {
    if (_busy) return;
    final err = _validate();
    if (err != null) {
      setState(() => _validationError = err);
      return;
    }
    setState(() {
      _validationError = null;
      _submitError = null;
      _busy = true;
    });
    final res = await widget.onSubmit(_currentAnswers());
    if (!mounted) return;
    setState(() {
      _busy = false;
      _submitError = res.close ? null : res.error;
    });
  }

  Future<void> _cancel() async {
    if (_busy) return;
    setState(() {
      _validationError = null;
      _submitError = null;
      _busy = true;
    });
    final res = await widget.onCancel();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _submitError = res.close ? null : res.error;
    });
  }

  Future<void> _openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final shownError = _validationError ?? _submitError;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 14, 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: LqColors.infoBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF2A3B66)),
                ),
                child: const Icon(Icons.help_outline_rounded,
                    size: 18, color: LqColors.accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    widget.question.title,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      height: 1.4,
                      color: LqColors.fg,
                    ),
                  ),
                ),
              ),
              if (widget.progressLabel != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6, left: 8),
                  child: Container(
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
                for (final f in widget.question.fields)
                  if (f.isVisible(_currentAnswers())) _buildField(f),
                if (widget.question.fields.isEmpty)
                  const Text('该问题没有可填写的字段',
                      style: TextStyle(fontSize: 13, color: LqColors.dim2)),
              ],
            ),
          ),
        ),
        if (shownError != null)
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
                  child: Text(shownError,
                      style: const TextStyle(
                          fontSize: 12, color: LqColors.danger)),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
          child: Row(
            children: [
              _SheetActionButton(
                label: '稍后',
                onTap: _busy ? null : widget.onLater,
              ),
              const SizedBox(width: 6),
              _SheetActionButton(
                label: '取消',
                color: LqColors.danger,
                onTap: _busy ? null : _cancel,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: GestureDetector(
                  onTap: _busy ? null : _submit,
                  child: Container(
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      gradient: _busy ? null : LqColors.brandGradient,
                      color: _busy ? const Color(0xFF3A4054) : null,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Text(
                            '提交回答',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildField(QuestionField f) {
    final label = f.title.isEmpty ? f.key : f.title;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  label,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: LqColors.fg),
                ),
              ),
              if (f.required)
                const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: Text('*',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: LqColors.danger)),
                ),
            ],
          ),
          if (f.description != null && f.description!.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                f.description!,
                style: const TextStyle(
                    fontSize: 12, height: 1.5, color: LqColors.dim2),
              ),
            ),
          const SizedBox(height: 8),
          ..._buildFieldInput(f),
        ],
      ),
    );
  }

  List<Widget> _buildFieldInput(QuestionField f) {
    switch (f.type) {
      case 'boolean':
        return [_buildBool(f)];
      case 'multiselect':
        return [_buildMulti(f)];
      case 'number':
      case 'integer':
        return [_buildNumberInput(f)];
      case 'external':
        return [_buildExternal(f)];
      case 'string':
        if (f.options.isNotEmpty) return _buildSingleChoice(f);
        return [_buildTextInput(f, hint: f.placeholder ?? '请输入…')];
      default:
        return [_buildTextInput(f, hint: f.placeholder ?? '请输入…')];
    }
  }

  Widget _buildTextInput(QuestionField f,
      {required String hint, TextInputType? keyboardType}) {
    final ctrl = _controllers.putIfAbsent(f.key, () => TextEditingController());
    return TextField(
      controller: ctrl,
      enabled: !_busy,
      style: const TextStyle(fontSize: 14, color: LqColors.fg),
      keyboardType: keyboardType,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        hintText: hint,
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  Widget _buildNumberInput(QuestionField f) {
    final ctrl = _controllers.putIfAbsent(f.key, () => TextEditingController());
    return TextField(
      controller: ctrl,
      enabled: !_busy,
      style: const TextStyle(fontSize: 14, color: LqColors.fg),
      keyboardType: TextInputType.numberWithOptions(
          decimal: f.type == 'number', signed: true),
      inputFormatters: f.type == 'integer'
          ? [FilteringTextInputFormatter.allow(RegExp(r'^-?\d*'))]
          : null,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        hintText: f.placeholder ?? (f.type == 'integer' ? '请输入整数' : '请输入数字'),
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  Widget _buildBool(QuestionField f) {
    final val = _bools[f.key];
    return Row(
      children: [
        Expanded(
          child: _choiceTile(
            label: '是',
            selected: val == true,
            onTap: _busy ? null : () => setState(() => _bools[f.key] = true),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _choiceTile(
            label: '否',
            selected: val == false,
            onTap: _busy ? null : () => setState(() => _bools[f.key] = false),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildSingleChoice(QuestionField f) {
    final selected = _selected[f.key];
    final widgets = <Widget>[
      for (final o in f.options)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _optionTile(
            label: o.label,
            description: o.description,
            selected: selected == o.value,
            onTap: _busy
                ? null
                : () => setState(() {
                      _selected[f.key] = o.value;
                      _controllers[f.key]?.clear();
                    }),
          ),
        ),
    ];
    if (f.custom) {
      final ctrl =
          _controllers.putIfAbsent(f.key, () => TextEditingController());
      widgets.add(Padding(
        padding: const EdgeInsets.only(top: 2),
        child: TextField(
          controller: ctrl,
          enabled: !_busy,
          style: const TextStyle(fontSize: 14, color: LqColors.fg),
          onChanged: (v) => setState(() {
            if (v.trim().isNotEmpty) _selected.remove(f.key);
          }),
          decoration: InputDecoration(
            hintText: f.placeholder ?? '其他（自行填写）',
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ));
    }
    return widgets;
  }

  Widget _buildMulti(QuestionField f) {
    final selected = _multi.putIfAbsent(f.key, () => <String>{});
    final widgets = <Widget>[
      for (final o in f.options)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _optionTile(
            label: o.label,
            description: o.description,
            selected: selected.contains(o.value),
            multi: true,
            onTap: _busy
                ? null
                : () => setState(() {
                      if (selected.contains(o.value)) {
                        selected.remove(o.value);
                      } else {
                        selected.add(o.value);
                      }
                    }),
          ),
        ),
    ];
    if (f.custom) {
      final ctrl =
          _controllers.putIfAbsent(f.key, () => TextEditingController());
      widgets.add(TextField(
        controller: ctrl,
        enabled: !_busy,
        style: const TextStyle(fontSize: 14, color: LqColors.fg),
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          hintText: f.placeholder ?? '其他（自行填写）',
          isDense: true,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ));
    }
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: widgets);
  }

  Widget _buildExternal(QuestionField f) {
    final url = f.url ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (url.isNotEmpty)
          GestureDetector(
            onTap: () => _openUrl(url),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: LqColors.infoBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF2A3B66)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.open_in_new,
                      size: 16, color: LqColors.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(fontSize: 12, color: LqColors.accent),
                    ),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 8),
        _buildTextInput(f, hint: f.placeholder ?? '请输入…'),
      ],
    );
  }

  Widget _optionTile({
    required String label,
    String? description,
    required bool selected,
    bool multi = false,
    VoidCallback? onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: selected ? LqColors.infoBg : LqColors.surfaceAlt,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? LqColors.accent : LqColors.line),
        ),
        child: Row(
          children: [
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(multi ? 4 : 9),
                border: Border.all(
                  color: selected ? LqColors.accent : LqColors.dim2,
                  width: 1.5,
                ),
                color: selected ? LqColors.accent : Colors.transparent,
              ),
              child: selected
                  ? const Icon(Icons.check, size: 13, color: Colors.white)
                  : null,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: LqColors.fg),
                  ),
                  if (description != null && description.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        description,
                        style: const TextStyle(
                            fontSize: 11.5, height: 1.45, color: LqColors.dim2),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _choiceTile({
    required String label,
    required bool selected,
    VoidCallback? onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: selected ? LqColors.infoBg : LqColors.surfaceAlt,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? LqColors.accent : LqColors.line),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: selected ? LqColors.accent : LqColors.dim,
          ),
        ),
      ),
    );
  }
}

class _SheetActionButton extends StatelessWidget {
  final String label;
  final Color? color;
  final VoidCallback? onTap;
  const _SheetActionButton({required this.label, this.color, this.onTap});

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
