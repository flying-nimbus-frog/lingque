import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../theme/lingque_theme.dart';
import 'code_block_view.dart';

/// 校验 SVG 基本安全性，返回 null 表示通过
String? validateSvg(String code) {
  final lower = code.toLowerCase();
  if (code.length > 300 * 1024) return 'SVG 过大（超过 300KB）';
  if (!lower.contains('<svg')) return '未找到 <svg> 标签';
  const dangerous = [
    '<script',
    '<foreignobject',
    '<iframe',
    '<embed',
    '<object',
    '<!entity',
    'javascript:',
    'onload=',
    'onerror=',
    'onclick=',
    'onmouseover=',
  ];
  for (final word in dangerous) {
    if (lower.contains(word)) return '包含不允许的标签或事件';
  }
  final externalRef =
      RegExp(r'''(?:href|xlink:href)\s*=\s*["']\s*(?:https?:|//|file:)''');
  if (externalRef.hasMatch(lower)) return '包含外部资源引用';
  final externalCss = RegExp(r'''url\(\s*["']?\s*(?:https?:|//)''');
  if (externalCss.hasMatch(lower)) return '包含外部样式资源';
  return null;
}

/// Markdown 里的 SVG 代码块：默认预览，可切换源码；点击全屏缩放
class SvgBlockView extends StatefulWidget {
  final String code;

  const SvgBlockView({super.key, required this.code});

  @override
  State<SvgBlockView> createState() => _SvgBlockViewState();
}

class _SvgBlockViewState extends State<SvgBlockView> {
  bool _showSource = false;

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.code));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制 SVG'), duration: Duration(seconds: 1)),
    );
  }

  void _openFullscreen() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SvgFullscreenPage(code: widget.code),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final error = validateSvg(widget.code);
    if (error != null) {
      return CodeBlockView(
        language: 'svg',
        code: widget.code,
        errorText: 'SVG 未通过安全校验或无法预览，已显示源码：$error',
      );
    }
    if (_showSource) {
      return CodeBlockView(
        language: 'svg',
        code: widget.code,
        headerLabel: 'SVG 源码',
        onPreview: () => setState(() => _showSource = false),
        previewTooltip: '预览 SVG',
      );
    }
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1117),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: LqColors.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
            color: LqColors.surface,
            child: Row(
              children: [
                const Icon(Icons.image_outlined,
                    size: 14, color: LqColors.accent),
                const SizedBox(width: 5),
                const Expanded(
                  child: Text(
                    'SVG',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF8790A4),
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => setState(() => _showSource = true),
                  tooltip: '查看源码',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints(minWidth: 30, minHeight: 30),
                  padding: const EdgeInsets.all(5),
                  splashRadius: 15,
                  icon: const Icon(Icons.code_rounded,
                      size: 16, color: Color(0xFF8790A4)),
                ),
                IconButton(
                  onPressed: _openFullscreen,
                  tooltip: '全屏查看',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints(minWidth: 30, minHeight: 30),
                  padding: const EdgeInsets.all(5),
                  splashRadius: 15,
                  icon: const Icon(Icons.fullscreen_rounded,
                      size: 17, color: Color(0xFF8790A4)),
                ),
                IconButton(
                  onPressed: _copy,
                  tooltip: '复制 SVG',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints(minWidth: 30, minHeight: 30),
                  padding: const EdgeInsets.all(5),
                  splashRadius: 15,
                  icon: const Icon(Icons.copy_rounded,
                      size: 15, color: Color(0xFF8790A4)),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: LqColors.line),
          GestureDetector(
            onTap: _openFullscreen,
            child: Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 360, minHeight: 80),
              padding: const EdgeInsets.all(12),
              color: LqColors.surfaceAlt,
              child: SvgPicture.string(
                widget.code,
                fit: BoxFit.contain,
                placeholderBuilder: (_) => const Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation(LqColors.accent),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class SvgFullscreenPage extends StatelessWidget {
  final String code;

  const SvgFullscreenPage({super.key, required this.code});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0D1117),
      appBar: AppBar(
        backgroundColor: const Color(0xFF15171E),
        foregroundColor: LqColors.fg,
        title: const Text('SVG 预览', style: TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            tooltip: '复制 SVG',
            icon: const Icon(Icons.copy_rounded, size: 19),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: code));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                    content: Text('已复制 SVG'), duration: Duration(seconds: 1)),
              );
            },
          ),
        ],
      ),
      body: SafeArea(
        child: InteractiveViewer(
          minScale: 0.8,
          maxScale: 5,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SvgPicture.string(code, fit: BoxFit.contain),
            ),
          ),
        ),
      ),
    );
  }
}
