import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:highlight/highlight.dart' show Node, highlight;

import 'linkified_text.dart';

/// 与 Lingque 深色消息气泡统一配色的代码高亮主题（基于 Atom One Dark，去掉自带背景色）
final Map<String, TextStyle> _codeTheme = {
  ...atomOneDarkTheme,
  'root': const TextStyle(color: Color(0xFFE6EDF3)),
};

const _codeBaseStyle = TextStyle(
  fontSize: 13,
  height: 1.45,
  fontFamily: 'monospace',
  color: Color(0xFFE6EDF3),
);

const _codeLinkStyle = TextStyle(
  color: linkColor,
  decoration: TextDecoration.underline,
);

const _languageAliases = <String, String>{
  'py': 'python',
  'js': 'javascript',
  'jsx': 'javascript',
  'ts': 'typescript',
  'tsx': 'typescript',
  'sh': 'bash',
  'zsh': 'bash',
  'shell': 'bash',
  'yml': 'yaml',
  'md': 'markdown',
  'plain': 'plaintext',
  'text': 'plaintext',
  'txt': 'plaintext',
};

String normalizeCodeLanguage(String language) {
  final l = language.trim().toLowerCase();
  if (l.isEmpty) return 'plaintext';
  return _languageAliases[l] ?? l;
}

/// 原生代码块：语言标签 + 语法高亮 + 一键复制 + 长代码折叠
class CodeBlockView extends StatefulWidget {
  final String code;
  final String language;
  final String? errorText;
  final String? headerLabel;
  final int collapseLines;
  final bool ansi;
  final VoidCallback? onPreview;
  final String previewTooltip;

  const CodeBlockView({
    super.key,
    required this.code,
    this.language = '',
    this.errorText,
    this.headerLabel,
    this.collapseLines = 18,
    this.ansi = false,
    this.onPreview,
    this.previewTooltip = '预览',
  });

  @override
  State<CodeBlockView> createState() => _CodeBlockViewState();
}

class _CodeBlockViewState extends State<CodeBlockView> {
  final List<TapGestureRecognizer> _recognizers = [];
  late List<InlineSpan> _spans;
  late bool _collapsed;

  int get _totalLines => widget.code.split('\n').length;

  @override
  void initState() {
    super.initState();
    _collapsed = _totalLines > widget.collapseLines;
    _rebuildSpans();
  }

  @override
  void didUpdateWidget(covariant CodeBlockView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code ||
        oldWidget.language != widget.language ||
        oldWidget.ansi != widget.ansi) {
      _collapsed = _totalLines > widget.collapseLines;
      _rebuildSpans();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  void _rebuildSpans() {
    _disposeRecognizers();
    final source = _displaySource();
    if (widget.ansi) {
      _spans = _buildAnsiSpans(source);
      return;
    }
    List<Node> nodes;
    try {
      nodes = highlight
              .parse(
                source.replaceAll('\t', '    '),
                language: normalizeCodeLanguage(widget.language),
              )
              .nodes ??
          const [];
    } catch (_) {
      nodes = const [];
    }
    _spans = _convertNodes(nodes);
  }

  String _displaySource() {
    if (!_collapsed) return widget.code;
    final lines = widget.code.split('\n');
    if (lines.length <= widget.collapseLines) return widget.code;
    return '${lines.take(widget.collapseLines).join('\n')}\n…';
  }

  List<InlineSpan> _convertNodes(List<Node> nodes) {
    List<InlineSpan> convertNode(Node node) {
      if (node.value != null) {
        final style =
            node.className == null ? null : _codeTheme[node.className];
        final children = linkifyText(
          node.value!,
          linkStyle: _codeLinkStyle,
          recognizers: _recognizers,
        );
        if (style == null) return children;
        return [TextSpan(style: style, children: children)];
      }
      if (node.children != null) {
        final children = <InlineSpan>[];
        for (final child in node.children!) {
          children.addAll(convertNode(child));
        }
        final style =
            node.className == null ? null : _codeTheme[node.className];
        if (style == null) return children;
        return [TextSpan(style: style, children: children)];
      }
      return const [];
    }

    return [
      for (final node in nodes) ...convertNode(node),
    ];
  }

  List<InlineSpan> _buildAnsiSpans(String text) {
    const base = _codeBaseStyle;
    final cleaned = text
        .replaceAll(
          RegExp(r'\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)'),
          '',
        )
        .replaceAll('\r\n', '\n');
    final spans = <InlineSpan>[];
    Color? fg;
    Color? bg;
    var bold = false;
    var dim = false;
    var italic = false;
    var underline = false;

    void addText(String chunk) {
      if (chunk.isEmpty) return;
      final color = fg == null
          ? (dim ? const Color(0xFF8790A4) : null)
          : (dim ? fg!.withAlpha(170) : fg);
      spans.add(TextSpan(
        text: chunk,
        style: TextStyle(
          color: color,
          backgroundColor: bg,
          fontWeight: bold ? FontWeight.w700 : null,
          fontStyle: italic ? FontStyle.italic : null,
          decoration: underline ? TextDecoration.underline : null,
        ),
      ));
    }

    void applyCodes(List<int> codes) {
      if (codes.isEmpty) codes = [0];
      for (var i = 0; i < codes.length; i++) {
        final code = codes[i];
        if (code == 0) {
          fg = null;
          bg = null;
          bold = false;
          dim = false;
          italic = false;
          underline = false;
        } else if (code == 1) {
          bold = true;
        } else if (code == 2) {
          dim = true;
        } else if (code == 3) {
          italic = true;
        } else if (code == 4) {
          underline = true;
        } else if (code == 22) {
          bold = false;
          dim = false;
        } else if (code == 23) {
          italic = false;
        } else if (code == 24) {
          underline = false;
        } else if (code == 39) {
          fg = null;
        } else if (code == 49) {
          bg = null;
        } else if (code >= 30 && code <= 37) {
          fg = _ansiColors[code];
        } else if (code >= 90 && code <= 97) {
          fg = _ansiColors[code];
        } else if (code >= 40 && code <= 47) {
          bg = _ansiColors[code - 10]?.withAlpha(70);
        } else if (code >= 100 && code <= 107) {
          bg = _ansiColors[code - 10]?.withAlpha(70);
        } else if (code == 38 || code == 48) {
          if (i + 1 < codes.length && codes[i + 1] == 5) {
            if (i + 2 < codes.length) {
              final c = _ansi256(codes[i + 2]);
              if (code == 38) {
                fg = c;
              } else {
                bg = c.withAlpha(70);
              }
              i += 2;
            }
          } else if (i + 1 < codes.length && codes[i + 1] == 2) {
            if (i + 4 < codes.length) {
              final c =
                  Color.fromARGB(255, codes[i + 2], codes[i + 3], codes[i + 4]);
              if (code == 38) {
                fg = c;
              } else {
                bg = c.withAlpha(70);
              }
              i += 4;
            }
          }
        }
      }
    }

    final pattern = RegExp(r'\x1B\[([0-9;]*)([A-Za-z])');
    var last = 0;
    for (final m in pattern.allMatches(cleaned)) {
      addText(cleaned.substring(last, m.start));
      if (m.group(2) == 'm') {
        final raw = m.group(1) ?? '';
        final codes = raw.isEmpty
            ? <int>[0]
            : raw
                .split(';')
                .where((x) => x.isNotEmpty)
                .map((x) => int.tryParse(x) ?? 0)
                .toList();
        applyCodes(codes);
      }
      last = m.end;
    }
    if (last < cleaned.length) addText(cleaned.substring(last));
    if (spans.isEmpty) {
      return [const TextSpan(text: '')];
    }
    return spans.map((s) {
      final t = s as TextSpan;
      return TextSpan(
        text: t.text,
        style: base.merge(t.style),
      );
    }).toList();
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.code));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制代码'), duration: Duration(seconds: 1)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final language = widget.language.trim();
    final normalized = normalizeCodeLanguage(language);
    final label = widget.headerLabel ??
        (language.isEmpty
            ? (widget.ansi ? 'ANSI' : 'CODE')
            : normalized == 'plaintext'
                ? 'TEXT'
                : language.toUpperCase());
    final canCollapse = _totalLines > widget.collapseLines;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1117),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF242835)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.errorText != null && widget.errorText!.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              color: const Color(0xFF241C0E),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.warning_amber_rounded,
                      size: 14, color: Color(0xFFD99A2B)),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      widget.errorText!,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFFD99A2B),
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Container(
            padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
            color: const Color(0xFF15171E),
            child: Row(
              children: [
                const Icon(Icons.code_rounded,
                    size: 14, color: Color(0xFF6B7385)),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF8790A4),
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                if (widget.onPreview != null)
                  _HeaderIconButton(
                    icon: Icons.visibility_outlined,
                    tooltip: widget.previewTooltip,
                    onTap: widget.onPreview!,
                  ),
                _HeaderIconButton(
                  icon: Icons.copy_rounded,
                  tooltip: '复制代码',
                  onTap: _copy,
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Color(0xFF242835)),
          Padding(
            padding: const EdgeInsets.all(10),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SelectableText.rich(
                TextSpan(style: _codeBaseStyle, children: _spans),
              ),
            ),
          ),
          if (canCollapse) ...[
            const Divider(height: 1, color: Color(0xFF242835)),
            InkWell(
              onTap: () {
                setState(() {
                  _collapsed = !_collapsed;
                  _rebuildSpans();
                });
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Text(
                  _collapsed ? '▾ 展开全部（共 $_totalLines 行）' : '▴ 收起代码',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF6B7385),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

const _ansiColors = <int, Color>{
  30: Color(0xFF6B7385),
  31: Color(0xFFE06C75),
  32: Color(0xFF98C379),
  33: Color(0xFFD19A66),
  34: Color(0xFF61AFEF),
  35: Color(0xFFC678DD),
  36: Color(0xFF56B6C2),
  37: Color(0xFFE9ECF3),
  90: Color(0xFF6B7385),
  91: Color(0xFFE06C75),
  92: Color(0xFF98C379),
  93: Color(0xFFD19A66),
  94: Color(0xFF61AFEF),
  95: Color(0xFFC678DD),
  96: Color(0xFF56B6C2),
  97: Color(0xFFE9ECF3),
};

Color _ansi256(int n) {
  if (n >= 0 && n <= 15) {
    return _ansiColors[n < 8 ? 30 + n : 90 + (n - 8)] ??
        const Color(0xFFE9ECF3);
  }
  if (n >= 16 && n <= 231) {
    final v = n - 16;
    final r = v ~/ 36;
    final g = (v ~/ 6) % 6;
    final b = v % 6;
    int c(int x) => x == 0 ? 0 : 55 + x * 40;
    return Color.fromARGB(255, c(r), c(g), c(b));
  }
  final gray = 8 + (n - 232) * 10;
  return Color.fromARGB(255, gray, gray, gray);
}

class _HeaderIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  const _HeaderIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onTap,
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      padding: const EdgeInsets.all(5),
      splashRadius: 15,
      icon: Icon(icon, size: 15, color: const Color(0xFF8790A4)),
    );
  }
}
