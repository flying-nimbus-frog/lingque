import 'dart:async';

import 'package:flutter/material.dart';

import '../api/protocol.dart';
import '../api/relay.dart';
import '../theme/lingque_theme.dart';
import '../widgets/app_states.dart';
import '../widgets/message_bubble.dart' show ToolCard;
import '../widgets/turn_summary.dart';

/// 任务详情（只读）：概览 / 过程 / 变更。
/// 对话统一在首页对话框查看与输入；这里可「打开对话」切回首页。
class TaskDetailScreen extends StatefulWidget {
  final RelayApp app;
  final Device device;
  final Session session;
  final String title;
  const TaskDetailScreen({
    super.key,
    required this.app,
    required this.device,
    required this.session,
    required this.title,
  });

  @override
  State<TaskDetailScreen> createState() => _TaskDetailScreenState();
}

class _TaskDetailScreenState extends State<TaskDetailScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  List<Message> _messages = [];
  bool _loading = true;
  String _status = '空闲';
  String? _error;
  DateTime _lastEvent = DateTime.now();
  Timer? _watchdog;
  StreamSubscription<dynamic>? _sub;
  StreamSubscription<dynamic>? _recSub;

  String get _sid => widget.session.id;
  String get _did => widget.device.id;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _load();
    _sub = widget.app.events.listen(_onEvent);
    _recSub = widget.app.reconnected.stream.listen((_) => _load());
    _watchdog = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_status == '运行中' &&
          DateTime.now().difference(_lastEvent).inSeconds > 90) {
        if (mounted) setState(() => _status = '空闲');
        _load();
      }
    });
  }

  @override
  void dispose() {
    _watchdog?.cancel();
    _sub?.cancel();
    _recSub?.cancel();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r =
          await widget.app.cmd(_did, 'GET', '/session/$_sid/message?limit=200');
      if (!r.ok) throw ApiError(r.error ?? '加载失败');
      final msgs = (r.data as List?)
              ?.map((e) => Message.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [];
      if (!mounted) return;
      setState(() {
        _error = null;
        _messages = msgs;
        if (_status != '运行中') {
          final busy = msgs.any((m) => m.parts.any((p) =>
              p.type == 'tool' &&
              p.state is Map &&
              ((p.state as Map)['status'] == 'running' ||
                  (p.state as Map)['status'] == 'pending')));
          if (busy) _status = '运行中';
        }
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$e';
        });
      }
    }
  }

  void _onEvent(Map<String, dynamic> ev) {
    final props = (ev['properties'] as Map?)?.cast<String, dynamic>() ?? {};
    if (props['sessionID'] != _sid) return;
    _lastEvent = DateTime.now();
    switch (ev['type']) {
      case 'message.created':
      case 'message.updated':
        _onMessageMeta(props);
        break;
      case 'message.part.updated':
        final part = props['part'];
        if (part is Map) {
          final p = Part.fromJson(part.cast<String, dynamic>());
          setState(() {
            _status = '运行中';
            _applyPart(p);
          });
        }
        break;
      case 'message.part.delta':
        final pid = props['partID'];
        final mid = props['messageID'];
        final delta = props['delta'];
        if (pid is String &&
            mid is String &&
            delta is String &&
            delta.isNotEmpty) {
          setState(() {
            _status = '运行中';
            _applyDelta(mid, pid, delta);
          });
        }
        break;
      case 'session.status':
        final st = props['status'];
        final t = st is Map ? st['type'] : null;
        if (t == 'busy') {
          setState(() => _status = '运行中');
        } else if (t == 'idle') {
          setState(() => _status = '空闲');
        }
        break;
      case 'session.idle':
        setState(() {
          _status = '空闲';
          _error = null;
        });
        break;
      case 'session.error':
        setState(() => _status = '出错');
        break;
      default:
        break;
    }
  }

  void _applyPart(Part part) {
    final mid = (part.messageID?.isNotEmpty ?? false) ? part.messageID : null;
    final i = _messages.indexWhere((m) => m.id == mid);
    if (i < 0) {
      _messages = [
        ..._messages,
        Message(id: mid ?? '', role: _lastRole(), parts: [part]),
      ];
      return;
    }
    final parts = List<Part>.from(_messages[i].parts);
    final idx = parts.indexWhere((p) => p.id == part.id);
    if (idx >= 0) {
      parts[idx] = part;
    } else {
      parts.add(part);
    }
    _messages[i] = Message(
        id: _messages[i].id,
        role: _messages[i].role,
        parts: parts,
        time: _messages[i].time);
  }

  void _applyDelta(String mid, String pid, String delta) {
    final i = _messages.indexWhere((m) => m.id == mid);
    if (i < 0) {
      _messages = [
        ..._messages,
        Message(
            id: mid,
            role: _lastRole(),
            parts: [Part(id: pid, type: 'text', text: delta)]),
      ];
      return;
    }
    final parts = List<Part>.from(_messages[i].parts);
    final pi = parts.indexWhere((p) => p.id == pid);
    if (pi >= 0) {
      final p = parts[pi];
      parts[pi] = Part(
        id: p.id,
        type: p.type,
        text: (p.text ?? '') + delta,
        tool: p.tool,
        messageID: p.messageID,
        state: p.state,
        input: p.input,
      );
    } else {
      parts.add(Part(id: pid, type: 'text', text: delta));
    }
    _messages[i] = Message(
        id: _messages[i].id,
        role: _messages[i].role,
        parts: parts,
        time: _messages[i].time);
  }

  void _onMessageMeta(Map<String, dynamic> props) {
    final info = props['info'];
    if (info is Map && info['id'] is String) {
      final id = info['id'] as String;
      final role = info['role'] as String? ?? 'assistant';
      final i = _messages.indexWhere((m) => m.id == id);
      if (i >= 0) {
        final m = _messages[i];
        _messages[i] =
            Message(id: id, role: role, parts: m.parts, time: m.time);
      } else {
        _messages = [
          ..._messages,
          Message(id: id, role: role, parts: const [])
        ];
      }
    }
  }

  String _lastRole() {
    if (_messages.isEmpty) return 'assistant';
    return _messages.last.role == 'user' ? 'assistant' : 'user';
  }

  // ---------- 派生数据 ----------

  String get _goalText {
    for (var i = _messages.length - 1; i >= 0; i--) {
      final m = _messages[i];
      if (m.role != 'user') continue;
      final t = m.parts
          .where((p) => p.type == 'text' && (p.text ?? '').trim().isNotEmpty)
          .map((p) => p.text!.trim())
          .join('\n');
      if (t.isNotEmpty) return t;
    }
    return widget.title.isEmpty ? '未命名任务' : widget.title;
  }

  String get _resultText {
    for (var i = _messages.length - 1; i >= 0; i--) {
      final m = _messages[i];
      if (m.role != 'assistant') continue;
      final t = m.parts
          .where((p) => p.type == 'text' && (p.text ?? '').trim().isNotEmpty)
          .map((p) => p.text!.trim())
          .join('\n');
      if (t.isNotEmpty) return t;
    }
    return '';
  }

  List<_ChangedFile> get _changedFiles {
    final map = <String, Set<String>>{};
    for (final m in _messages) {
      for (final p in m.parts) {
        if (p.type != 'tool') continue;
        final input = p.input;
        if (input is! Map) continue;
        for (final k in const ['path', 'filePath', 'file_path', 'file']) {
          final v = input[k];
          if (v is String && v.trim().isNotEmpty) {
            map.putIfAbsent(v.trim(), () => {}).add(p.tool ?? 'tool');
          }
        }
      }
    }
    return map.entries
        .map((e) => _ChangedFile(path: e.key, tools: e.value.toList()))
        .toList();
  }

  int get _toolCount =>
      _messages.expand((m) => m.parts).where((p) => p.type == 'tool').length;

  // ---------- 渲染 ----------

  @override
  Widget build(BuildContext context) {
    final statusColor = _status == '运行中'
        ? LqColors.warning
        : _status == '出错'
            ? LqColors.danger
            : LqColors.success;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title.isEmpty ? '任务详情' : widget.title,
            maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: LqColors.accent),
            onPressed: () => Navigator.pop(context, widget.session),
            icon: const Icon(Icons.chat_bubble_outline, size: 15),
            label: const Text('打开对话', style: TextStyle(fontSize: 12.5)),
          ),
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: _load,
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(42),
          child: Container(
            decoration: const BoxDecoration(
              color: LqColors.surface,
              border: Border(bottom: BorderSide(color: LqColors.line)),
            ),
            child: TabBar(
              controller: _tabs,
              indicatorColor: LqColors.accent,
              labelColor: LqColors.fg,
              unselectedLabelColor: LqColors.dim2,
              labelStyle:
                  const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              unselectedLabelStyle: const TextStyle(fontSize: 13),
              tabs: const [
                Tab(text: '概览'),
                Tab(text: '过程'),
                Tab(text: '变更'),
              ],
            ),
          ),
        ),
      ),
      body: _loading
          ? const AppLoadingState(label: '正在加载任务…')
          : _error != null && _messages.isEmpty
              ? AppErrorState(message: _error!, onRetry: _load)
              : TabBarView(
                  controller: _tabs,
                  children: [
                    _buildOverview(statusColor),
                    _buildProcess(),
                    _buildChanges(),
                  ],
                ),
    );
  }

  Widget _buildOverview(Color statusColor) {
    final result = _resultText;
    final files = _changedFiles.length;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: LqColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: LqColors.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                        color: statusColor, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 6),
                  Text(_status,
                      style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: LqColors.dim)),
                  const Spacer(),
                  Text(
                    widget.session.updated > 0
                        ? fmtTime(widget.session.updated)
                        : '',
                    style: const TextStyle(fontSize: 11, color: LqColors.dim2),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(_goalText,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700, height: 1.45)),
              if (result.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: LqColors.surfaceAlt,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: LqColors.line),
                  ),
                  child: Text(result,
                      maxLines: 8,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 13, height: 1.6, color: LqColors.dim)),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _StatCard(
                  icon: Icons.build_outlined,
                  label: '工具调用',
                  value: '$_toolCount'),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _StatCard(
                  icon: Icons.description_outlined,
                  label: '涉及文件',
                  value: '$files'),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _StatCard(
                  icon: Icons.chat_bubble_outline,
                  label: '消息',
                  value: '${_messages.length}'),
            ),
          ],
        ),
        if (widget.session.directory.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: LqColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: LqColors.line),
            ),
            child: Row(
              children: [
                const Icon(Icons.folder_outlined,
                    size: 16, color: LqColors.dim2),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.session.directory,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: LqColors.dim),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildProcess() {
    final entries = <Widget>[];
    for (final m in _messages) {
      if (m.role == 'user') continue;
      final reasoning = m.parts
          .where((p) => p.type == 'reasoning' && (p.text ?? '').isNotEmpty)
          .map((p) => p.text!)
          .join('\n')
          .trim();
      final tools = m.parts.where((p) => p.type == 'tool').toList();
      if (reasoning.isEmpty && tools.isEmpty) continue;
      entries.add(Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: LqColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: LqColors.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (m.time > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(fmtTime(m.time),
                    style: const TextStyle(fontSize: 10, color: LqColors.dim2)),
              ),
            if (reasoning.isNotEmpty) ...[
              const Text('💭 思考过程',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: LqColors.warning)),
              const SizedBox(height: 6),
              SelectableText(reasoning,
                  style: const TextStyle(
                      fontSize: 13, height: 1.6, color: LqColors.dim)),
            ],
            if (tools.isNotEmpty) ...[
              if (reasoning.isNotEmpty) const SizedBox(height: 12),
              const Text('🛠 工具执行',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: LqColors.accent)),
              const SizedBox(height: 6),
              for (final t in tools) ToolCard(part: t),
            ],
          ],
        ),
      ));
    }
    if (entries.isEmpty) {
      return const AppEmptyState(
        icon: Icons.build_outlined,
        title: '暂无过程记录',
        subtitle: '思考和工具调用过程会汇总在这里',
      );
    }
    return ListView(padding: const EdgeInsets.all(14), children: entries);
  }

  Widget _buildChanges() {
    final files = _changedFiles;
    if (files.isEmpty) {
      return const AppEmptyState(
        icon: Icons.description_outlined,
        title: '暂无变更记录',
        subtitle: '本次任务涉及的 file 路径会显示在这里',
      );
    }
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        const Padding(
          padding: EdgeInsets.only(bottom: 10, left: 4),
          child: Text('涉及文件（来自工具调用记录）',
              style: TextStyle(fontSize: 12, color: LqColors.dim2)),
        ),
        for (final f in files)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: LqColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: LqColors.line),
            ),
            child: Row(
              children: [
                const Icon(Icons.insert_drive_file_outlined,
                    size: 17, color: LqColors.dim2),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(f.path,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(fontSize: 12.5, color: LqColors.fg)),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: LqColors.surfaceAlt,
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(color: LqColors.line),
                  ),
                  child: Text(f.tools.join(' / '),
                      style:
                          const TextStyle(fontSize: 10, color: LqColors.dim)),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _ChangedFile {
  final String path;
  final List<String> tools;
  const _ChangedFile({required this.path, required this.tools});
}

class _StatCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  const _StatCard(
      {required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
      decoration: BoxDecoration(
        color: LqColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: LqColors.line),
      ),
      child: Column(
        children: [
          Icon(icon, size: 17, color: LqColors.dim2),
          const SizedBox(height: 6),
          Text(value,
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(label,
              style: const TextStyle(fontSize: 10.5, color: LqColors.dim2)),
        ],
      ),
    );
  }
}
