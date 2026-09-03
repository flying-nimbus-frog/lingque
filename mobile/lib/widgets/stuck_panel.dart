import 'package:flutter/material.dart';

import '../api/protocol.dart';
import '../api/relay.dart';

/// 卡在等待授权的任务处理面板：
/// 点开提示行后弹出，先查询桌面端缓存的待审批权限，
/// 能拿到则直接补授权（总是允许/允许一次/拒绝），拿不到则只能中止任务。
/// 返回 true 表示已发出授权响应。
Future<bool> showStuckPanel(
  BuildContext context,
  RelayApp app,
  Device device,
  String sessionId, {
  required Future<void> Function() onAbort,
}) async {
  Map<String, dynamic>? perm;
  try {
    final r = await app.cmd(device.id, 'GET', '/agent/permissions');
    if (r.ok && r.data is Map) {
      final list = (r.data as Map)['permissions'] as List? ?? const [];
      for (final e in list) {
        final props = (e as Map)['properties'] as Map? ?? const {};
        if (props['sessionID'] == sessionId) {
          perm = props.cast<String, dynamic>();
          break;
        }
      }
    }
  } catch (_) {}
  if (!context.mounted) return false;
  var responded = false;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _StuckPanelBody(
      permission: perm,
      onRespond: (resp) async {
        responded = true;
        Navigator.pop(ctx);
        final p = perm;
        if (p == null) return;
        final pid = p['id'] as String? ?? '';
        final sid = p['sessionID'] as String? ?? '';
        if (pid.isEmpty || sid.isEmpty) return;
        final r = await app
            .cmd(device.id, 'POST', '/session/$sid/permissions/$pid', {
          'response': resp
        });
        if (!r.ok && ctx.mounted) {
          final e = r.error ?? '';
          final alreadyHandled = e.contains('Permission request not found') ||
              (e.contains('404') && e.contains('/permissions/') && !e.contains('('));
          ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
              content: Text(
                  alreadyHandled ? '该授权已被处理，无需重复操作' : '授权失败: $e')));
        }
      },
      onAbort: () async {
        Navigator.pop(ctx);
        await onAbort();
      },
    ),
  );
  return responded;
}

class _StuckPanelBody extends StatelessWidget {
  final Map<String, dynamic>? permission;
  final void Function(String response) onRespond;
  final VoidCallback onAbort;
  const _StuckPanelBody({
    required this.permission,
    required this.onRespond,
    required this.onAbort,
  });

  String get _tool => permission?['permission'] as String? ?? '未知工具';

  String get _command {
    final metadata = permission?['metadata'];
    if (metadata is Map && metadata['command'] is String) {
      return metadata['command'] as String;
    }
    final patterns = permission?['patterns'];
    if (patterns is List) {
      return patterns.join('\n');
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final p = permission;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('⚠️ 任务在等待授权',
                style: TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w700, color: Color(0xFF1F2328))),
            const SizedBox(height: 6),
            Text(
              p == null
                  ? '授权请求已过期或无法获取，只能中止任务。'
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
                  onPressed: () => onRespond('always'),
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
                  onPressed: () => onRespond('once'),
                  child: const Text('允许一次',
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
                onPressed: onAbort,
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