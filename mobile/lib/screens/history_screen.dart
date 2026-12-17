import 'package:flutter/material.dart';

import '../api/protocol.dart';
import '../api/relay.dart';
import '../api/session_preview.dart';
import '../theme/lingque_theme.dart';
import '../widgets/app_states.dart';
import '../widgets/turn_summary.dart' show fmtTime;
import 'task_detail_screen.dart';

/// 历史回执页：已完成任务列表（按天分组），与首页焦点状态分离。
class HistoryScreen extends StatefulWidget {
  final RelayApp app;
  final Device device;
  const HistoryScreen({super.key, required this.app, required this.device});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  List<Session> _sessions = [];
  Map<String, SessionPreview> _previews = {};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rl = await widget.app.cmd(widget.device.id, 'GET', '/session');
      if (!rl.ok || rl.data is! List) {
        throw ApiError(rl.error ?? '加载历史失败');
      }
      final rstat =
          await widget.app.cmd(widget.device.id, 'GET', '/session/status');
      final busy = <String>{};
      if (rstat.ok && rstat.data is Map) {
        (rstat.data as Map).forEach((k, v) {
          if ((v is Map && v['type'] == 'busy') || v == 'busy') {
            busy.add(k.toString());
          }
        });
      }
      final sessions = (rl.data as List)
          .map((e) => Session.fromJson(e as Map<String, dynamic>))
          .where((s) => !busy.contains(s.id))
          .toList()
        ..sort((a, b) => b.updated.compareTo(a.updated));
      final previews = await loadSessionPreviews(
        widget.app,
        widget.device.id,
        sessions,
        limit: 20,
      );
      if (!mounted) return;
      setState(() {
        _sessions = sessions;
        _previews = previews;
        _loading = false;
        _error = null;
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

  String _dayLabel(int ms) {
    if (ms <= 0) return '更早';
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(t.year, t.month, t.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return '今天';
    if (diff == 1) return '昨天';
    return '${t.month}月${t.day}日';
  }

  Map<String, List<Session>> get _grouped {
    final out = <String, List<Session>>{};
    for (final s in _sessions) {
      out.putIfAbsent(_dayLabel(s.updated), () => []).add(s);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('历史回执'),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: _load,
          ),
        ],
      ),
      body: _loading
          ? const AppLoadingState(label: '正在加载历史…')
          : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : _sessions.isEmpty
                  ? const AppEmptyState(
                      icon: Icons.history_rounded,
                      title: '还没有已完成的任务',
                      subtitle: '任务完成后，回执会按日期归档在这里',
                    )
                  : RefreshIndicator(
                      color: LqColors.accent,
                      backgroundColor: LqColors.surface,
                      onRefresh: _load,
                      child: ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                        children: [
                          for (final entry in _grouped.entries) ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(2, 10, 2, 8),
                              child: Text(entry.key,
                                  style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: LqColors.dim2)),
                            ),
                            for (final s in entry.value)
                              _HistoryCard(
                                session: s,
                                preview: _previews[s.id],
                                onTap: () async {
                                  final nav = Navigator.of(context);
                                  final picked =
                                      await nav.push<Session>(MaterialPageRoute(
                                    builder: (_) => TaskDetailScreen(
                                      app: widget.app,
                                      device: widget.device,
                                      session: s,
                                      title: sessionDisplayTitle(
                                          s, _previews[s.id]),
                                    ),
                                  ));
                                  if (!mounted) return;
                                  if (picked != null) {
                                    nav.pop(picked);
                                  } else {
                                    _load();
                                  }
                                },
                              ),
                          ],
                        ],
                      ),
                    ),
    );
  }
}

class _HistoryCard extends StatelessWidget {
  final Session session;
  final SessionPreview? preview;
  final VoidCallback onTap;
  const _HistoryCard({
    required this.session,
    required this.preview,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: LqColors.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: LqColors.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        sessionDisplayTitle(session, preview),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Icon(Icons.chevron_right,
                        size: 18, color: LqColors.dim2),
                  ],
                ),
                if ((preview?.result ?? '').isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    preview!.result,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12, height: 1.55, color: LqColors.dim),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                      session.updated > 0 ? fmtTime(session.updated) : '—',
                      style:
                          const TextStyle(fontSize: 11, color: LqColors.dim2),
                    ),
                    if ((preview?.files ?? 0) > 0) ...[
                      const SizedBox(width: 10),
                      Text(
                        '涉及 ${preview!.files} 个文件',
                        style:
                            const TextStyle(fontSize: 11, color: LqColors.dim2),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
