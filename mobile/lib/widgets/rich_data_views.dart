import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:yaml/yaml.dart';

import '../theme/lingque_theme.dart';
import 'code_block_view.dart';

const _monoBase = TextStyle(
  fontSize: 12.5,
  height: 1.45,
  fontFamily: 'monospace',
  color: LqColors.fg,
);

const _headerLabelStyle = TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.w600,
  color: Color(0xFF8790A4),
  letterSpacing: 0.4,
);

class _RichBlockShell extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String copyText;
  final String copyTip;
  final Widget child;

  const _RichBlockShell({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.copyText,
    required this.copyTip,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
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
                Icon(icon, size: 14, color: iconColor),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _headerLabelStyle,
                  ),
                ),
                IconButton(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: copyText));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                          content: Text(copyTip),
                          duration: const Duration(seconds: 1)),
                    );
                  },
                  tooltip: '复制',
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
          child,
        ],
      ),
    );
  }
}

/// Diff 代码块：+ 行绿色、- 行红色、@@ 行蓝色
class DiffBlockView extends StatefulWidget {
  final String code;
  final int collapseLines;

  const DiffBlockView({
    super.key,
    required this.code,
    this.collapseLines = 80,
  });

  @override
  State<DiffBlockView> createState() => _DiffBlockViewState();
}

class _DiffBlockViewState extends State<DiffBlockView> {
  late bool _collapsed;

  int get _totalLines => widget.code.split('\n').length;

  @override
  void initState() {
    super.initState();
    _collapsed = _totalLines > widget.collapseLines;
  }

  @override
  void didUpdateWidget(covariant DiffBlockView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code) {
      _collapsed = _totalLines > widget.collapseLines;
    }
  }

  List<InlineSpan> _buildSpans() {
    final lines = widget.code.split('\n');
    final shown =
        _collapsed ? lines.take(widget.collapseLines).toList() : lines;
    final spans = <InlineSpan>[];
    for (var i = 0; i < shown.length; i++) {
      final line = shown[i];
      Color? bg;
      Color color = LqColors.fg;
      if (line.startsWith('+++') || line.startsWith('---')) {
        color = LqColors.dim;
      } else if (line.startsWith('+')) {
        bg = const Color(0x2635C07A);
        color = const Color(0xFF8FE0B5);
      } else if (line.startsWith('-')) {
        bg = const Color(0x26E5544B);
        color = const Color(0xFFFFA39C);
      } else if (line.startsWith('@@')) {
        bg = const Color(0x224F7CFF);
        color = const Color(0xFF9DB7FF);
      } else if (line.startsWith('diff ') || line.startsWith('index ')) {
        color = LqColors.dim;
      }
      spans.add(TextSpan(
        text: i == shown.length - 1 ? line : '$line\n',
        style: TextStyle(color: color, backgroundColor: bg),
      ));
    }
    if (_collapsed && _totalLines > widget.collapseLines) {
      spans.add(
          const TextSpan(text: '\n…', style: TextStyle(color: LqColors.dim)));
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final canCollapse = _totalLines > widget.collapseLines;
    return _RichBlockShell(
      icon: Icons.difference_rounded,
      iconColor: LqColors.success,
      label: 'DIFF',
      copyText: widget.code,
      copyTip: '已复制 Diff',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(10),
            child: SelectableText.rich(
              TextSpan(style: _monoBase, children: _buildSpans()),
            ),
          ),
          if (canCollapse) ...[
            const Divider(height: 1, color: LqColors.line),
            InkWell(
              onTap: () => setState(() => _collapsed = !_collapsed),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Text(
                  _collapsed ? '▾ 展开全部（共 $_totalLines 行）' : '▴ 收起 Diff',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, color: LqColors.dim2),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// JSON 代码块：解析成功后显示可折叠树，失败时回退高亮源码
class JsonTreeBlock extends StatelessWidget {
  final String code;

  const JsonTreeBlock({super.key, required this.code});

  @override
  Widget build(BuildContext context) {
    try {
      final data = jsonDecode(code);
      return DataTreeBlock(
        label: 'JSON',
        icon: Icons.data_object_rounded,
        source: code,
        data: data,
      );
    } catch (_) {
      return CodeBlockView(
        language: 'json',
        code: code,
        errorText: 'JSON 解析失败，已显示源码',
      );
    }
  }
}

/// YAML 代码块：解析成功后显示可折叠树，失败时回退高亮源码
class YamlTreeBlock extends StatelessWidget {
  final String code;

  const YamlTreeBlock({super.key, required this.code});

  @override
  Widget build(BuildContext context) {
    try {
      final data = _plainYaml(loadYaml(code));
      return DataTreeBlock(
        label: 'YAML',
        icon: Icons.account_tree_outlined,
        source: code,
        data: data,
      );
    } catch (_) {
      return CodeBlockView(
        language: 'yaml',
        code: code,
        errorText: 'YAML 解析失败，已显示源码',
      );
    }
  }
}

Object? _plainYaml(Object? value) {
  if (value is YamlMap) {
    return {
      for (final e in value.entries) e.key.toString(): _plainYaml(e.value),
    };
  }
  if (value is YamlList) {
    return value.map(_plainYaml).toList();
  }
  return value;
}

class DataTreeBlock extends StatelessWidget {
  final String label;
  final IconData icon;
  final String source;
  final Object? data;

  const DataTreeBlock({
    super.key,
    required this.label,
    required this.icon,
    required this.source,
    required this.data,
  });

  @override
  Widget build(BuildContext context) {
    return _RichBlockShell(
      icon: icon,
      iconColor: LqColors.accent,
      label: '$label · 点击箭头折叠/展开',
      copyText: source,
      copyTip: '已复制 $label',
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.all(10),
        child: _DataNode(value: data, depth: 0),
      ),
    );
  }
}

class _DataNode extends StatefulWidget {
  final String? keyName;
  final Object? value;
  final int depth;

  const _DataNode({
    this.keyName,
    required this.value,
    required this.depth,
    super.key,
  });

  @override
  State<_DataNode> createState() => _DataNodeState();
}

class _DataNodeState extends State<_DataNode> {
  late bool _expanded;

  bool get _isContainer => widget.value is Map || widget.value is List;

  @override
  void initState() {
    super.initState();
    _expanded = widget.depth < 2;
  }

  @override
  void didUpdateWidget(covariant _DataNode oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value || oldWidget.depth != widget.depth) {
      _expanded = widget.depth < 2;
    }
  }

  TextStyle? get _keyStyle =>
      const TextStyle(color: LqColors.accent, fontWeight: FontWeight.w600);

  InlineSpan _keySpan() {
    if (widget.keyName == null) return const TextSpan();
    return TextSpan(text: '${widget.keyName}: ', style: _keyStyle);
  }

  InlineSpan _primitiveSpan(Object? value) {
    if (value is String) {
      return TextSpan(
        text: jsonEncode(value),
        style: const TextStyle(color: Color(0xFF98C379)),
      );
    }
    if (value is num) {
      return TextSpan(
        text: value.toString(),
        style: const TextStyle(color: Color(0xFFD19A66)),
      );
    }
    if (value is bool) {
      return TextSpan(
        text: value.toString(),
        style: const TextStyle(color: Color(0xFFC678DD)),
      );
    }
    return const TextSpan(
      text: 'null',
      style: TextStyle(color: LqColors.dim2, fontStyle: FontStyle.italic),
    );
  }

  Widget _containerSummary(Object value) {
    final isMap = value is Map;
    final count = value is Map ? value.length : (value as List).length;
    final open = isMap ? '{' : '[';
    final close = isMap ? '}' : ']';
    return Text.rich(
      TextSpan(
        style: _monoBase,
        children: [
          _keySpan(),
          TextSpan(
            text: '$open…$close ',
            style: const TextStyle(color: LqColors.dim),
          ),
          TextSpan(
            text: '$count 项',
            style: const TextStyle(color: LqColors.dim2, fontSize: 11.5),
          ),
        ],
      ),
    );
  }

  Widget _expandedChildren() {
    final value = widget.value;
    final children = <Widget>[];
    if (value is Map) {
      for (final entry in value.entries) {
        children.add(_DataNode(
          key: ValueKey('${widget.depth}:${entry.key}'),
          keyName: entry.key.toString(),
          value: entry.value,
          depth: widget.depth + 1,
        ));
      }
    } else if (value is List) {
      for (var i = 0; i < value.length; i++) {
        children.add(_DataNode(
          key: ValueKey('${widget.depth}:$i'),
          keyName: '[$i]',
          value: value[i],
          depth: widget.depth + 1,
        ));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  @override
  Widget build(BuildContext context) {
    final indent = widget.depth == 0 ? 0.0 : 14.0;
    if (!_isContainer) {
      return Padding(
        padding: EdgeInsets.only(left: indent, top: 1, bottom: 1),
        child: SelectableText.rich(
          TextSpan(
            style: _monoBase,
            children: [_keySpan(), _primitiveSpan(widget.value)],
          ),
        ),
      );
    }
    final empty = widget.value is Map
        ? (widget.value as Map).isEmpty
        : (widget.value as List).isEmpty;
    return Padding(
      padding: EdgeInsets.only(left: indent, top: 1, bottom: 1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: empty ? null : () => setState(() => _expanded = !_expanded),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 16,
                  child: empty
                      ? const SizedBox.shrink()
                      : Icon(
                          _expanded
                              ? Icons.expand_more_rounded
                              : Icons.chevron_right_rounded,
                          size: 15,
                          color: LqColors.dim,
                        ),
                ),
                _containerSummary(widget.value!),
              ],
            ),
          ),
          if (_expanded && !empty) _expandedChildren(),
        ],
      ),
    );
  }
}

/// CSV / TSV 代码块：解析成可横向滚动表格，长表默认折叠
class CsvTableBlock extends StatefulWidget {
  final String code;
  final String delimiter;
  final String label;
  final int collapseRows;

  const CsvTableBlock({
    super.key,
    required this.code,
    required this.delimiter,
    required this.label,
    this.collapseRows = 60,
  });

  @override
  State<CsvTableBlock> createState() => _CsvTableBlockState();
}

class _CsvTableBlockState extends State<CsvTableBlock> {
  late bool _collapsed;

  List<List<String>> get _rows => parseDelimited(widget.code, widget.delimiter);

  int get _totalRows => _rows.length;

  @override
  void initState() {
    super.initState();
    _collapsed = _totalRows > widget.collapseRows;
  }

  @override
  void didUpdateWidget(covariant CsvTableBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code) {
      _collapsed = _totalRows > widget.collapseRows;
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    if (rows.isEmpty) {
      return CodeBlockView(
        language: widget.label.toLowerCase(),
        code: widget.code,
        errorText: '未解析到表格数据，已显示源码',
      );
    }
    final cols = rows.fold<int>(0, (m, r) => r.length > m ? r.length : m);
    final shown = _collapsed ? rows.take(widget.collapseRows).toList() : rows;
    final canCollapse = rows.length > widget.collapseRows;

    return _RichBlockShell(
      icon: Icons.table_chart_outlined,
      iconColor: LqColors.accent,
      label: '${widget.label} · ${rows.length} 行 × $cols 列',
      copyText: widget.code,
      copyTip: '已复制 ${widget.label}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Table(
              defaultColumnWidth: const IntrinsicColumnWidth(),
              border: TableBorder.all(color: LqColors.line, width: 0.7),
              children: [
                for (var r = 0; r < shown.length; r++)
                  TableRow(
                    decoration: r == 0
                        ? const BoxDecoration(color: LqColors.surface)
                        : r.isOdd
                            ? const BoxDecoration(color: LqColors.surfaceAlt)
                            : null,
                    children: [
                      for (var c = 0; c < cols; c++)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 6),
                          child: Text(
                            c < shown[r].length ? shown[r][c] : '',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: LqColors.fg,
                              fontWeight:
                                  r == 0 ? FontWeight.w700 : FontWeight.w400,
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
          if (canCollapse) ...[
            const Divider(height: 1, color: LqColors.line),
            InkWell(
              onTap: () => setState(() => _collapsed = !_collapsed),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Text(
                  _collapsed ? '▾ 展开全部（共 $_totalRows 行）' : '▴ 收起表格',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, color: LqColors.dim2),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 解析 CSV/TSV（支持双引号包裹、转义引号、CRLF）
List<List<String>> parseDelimited(String input, String delimiter) {
  final rows = <List<String>>[];
  var row = <String>[];
  var field = StringBuffer();
  var inQuotes = false;
  final chars = input.replaceAll('\r\n', '\n').split('');
  final delim = delimiter.isEmpty ? ',' : delimiter[0];

  void endField() {
    row.add(field.toString());
    field = StringBuffer();
  }

  void endRow() {
    endField();
    if (!(row.length == 1 && row.first.isEmpty)) {
      rows.add(row);
    }
    row = <String>[];
  }

  for (var i = 0; i < chars.length; i++) {
    final ch = chars[i];
    if (inQuotes) {
      if (ch == '"') {
        if (i + 1 < chars.length && chars[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        field.write(ch);
      }
      continue;
    }
    if (ch == '"' && field.isEmpty) {
      inQuotes = true;
    } else if (ch == delim) {
      endField();
    } else if (ch == '\n') {
      endRow();
    } else if (ch != '\r') {
      field.write(ch);
    }
  }
  if (field.isNotEmpty || row.isNotEmpty) {
    endRow();
  }
  return rows;
}
