import 'package:flutter/material.dart';

import '../api/protocol.dart';
import '../api/relay.dart';

/// 卡在等待授权的任务处理面板：
/// 点开提示行后弹出，查询桌面端缓存的待审批权限，
/// 能拿到则直接补授权（总是允许/允许一次/拒绝），拿不到可「重新检查」或中止任务。
/// 返回 true 表示已发出授权响应。
Future<bool> showStuckPanel(
  BuildContext context,
  RelayApp app,
  Device device,
  String sessionId, {
  required Future<void> Function() onAbort,
}) async {
  var responded = false;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _StuckPanelBody(
      app: app,
      device: device,
      sessionId: sessionId,
      onFlow: () => responded = true,
      onAbort: onAbort,
    ),
  );
  return responded;
}

class _StuckPanelBody extends StatefulWidget {
  final RelayApp app;
  final Device device;
  final String sessionId;
  final VoidCallback onFlow;
  final Future<void> Function() onAbort;
  const _StuckPanelBody({
    required this.app,
    required this.device,
    required this.sessionId,
    required this.onFlow,
    required this.onAbort,
  });

  @override
  State<_StuckPanelBody> createState() => _StuckPanelBodyState();
}

class _StuckPanelBodyState extends State<_StuckPanelBody> {
  Map<String, dynamic>? _perm;
  bool _loading = true;

  String get _tool => _perm?['permission'] as String? ?? '未知工具';

  String get _command {
    final metadata = _perm?['metadata'];
    if (metadata is Map && metadata['command'] is String) {
      return metadata['command'] as String;
    }
    final patterns = _perm?['patterns'];
    if (patterns is List) {
      return patterns.join('\n');
    }
    return '';
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 查询桌面端缓存的待审批权限
  Future<void> _load() async {
    setState(() => _loading = true);
    Map<String, dynamic>? found;
    try {
      final r = await widget.app
          .cmd(widget.device.id, 'GET', '/agent/permissions');
      if (r.ok && r.data is Map) {
        final list = (r.data as Map)['permissions'] as List? ?? const [];
        for (final e in list) {
          final props = (e as Map)['properties'] as Map? ?? const {};
          if (props['sessionID'] == widget.sessionId) {
            found = props.cast<String, dynamic>();
            break;
          }
        }
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _perm = found;
      _loading = false;
    });
  }

  Future<void> _submit(String response) async {
    final p = _perm;
    if (p == null) return;
    widget.onFlow();
    Navigator.pop(context);
    final pid = p['id'] as String? ?? '';
    if (pid.isEmpty) return;
    final r = await widget.app.cmd(
        widget.device.id, 'POST',
        '/session/${widget.sessionId}/permissions/$pid',
        {'response': response});
    if (!r.ok && mounted) {
      final e = r.error ?? '';
      // 该权限已被处理（比如其他端已答、或已随会话重启失效）：视同已答复，不再报错
      final alreadyHandled = e.contains('Permission request not found') ||
          (e.contains('404') && e.contains('/permissions/') && !e.contains('('));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              alreadyHandled ? '该授权已被处理，无需重复操作' : '授权失败: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _perm;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('⚠️ 任务在等待授权',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1F2328))),
            const SizedBox(height: 6),
            Text(
              _loading
                  ? '正在查询待审批权限…'
                  : p == null
                      ? '授权请求已过期或无法获取，可以重新检查；若仍不可用只能中止任务。'
                      : 'Agent 请求执行「$_tool」：',
              style: const TextStyle(fontSize: 13, color: Color(0xFF57606A)),
            ),
            if (_command.isNotEmpty)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFF6F8FA),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(_command,
                    style: const TextStyle(
                        fontSize: 12,
                        fontFamily: 'monospace',
                        color: Color(0xFF24292F))),
              ),
            const SizedBox(height: 14),
            if (p != null) ...[
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2DA44E),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                  onPressed: () => _submit('always'),
                  child: const Text('总是允许',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1F6FEB),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                  onPressed: () => _submit('once'),
                  child: const Text('允许一次',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(height: 8),
            ] else if (!_loading) ...[
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF1F6FEB),
                    side: const BorderSide(color: Color(0xFF1F6FEB)),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                  onPressed: _load,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('重新检查',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(height: 8),
            ],
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFCF222E),
                  side: const BorderSide(color: Color(0xFFCF222E)),
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
                onPressed: () async {
                  Navigator.pop(context);
                  await widget.onAbort();
                },
                child: const Text('中止任务',
                    style: TextStyle(fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
