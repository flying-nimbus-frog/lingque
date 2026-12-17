import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../api/protocol.dart';
import '../api/relay.dart';
import '../widgets/app_states.dart';

/// 设备 Tab：配对 / 在线状态 / 解绑（微信式底部导航第二页）
class DevicesScreen extends StatefulWidget {
  final RelayApp app;
  const DevicesScreen({super.key, required this.app});

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  String? _msg;
  StreamSubscription<dynamic>? _sub;

  @override
  void initState() {
    super.initState();
    // 设备上下线推送到达时刷新界面
    _sub = widget.app.events.listen((ev) {
      if (ev['type'] == 'device.online') {
        if (mounted) setState(() {});
      }
    });
    widget.app.fetchDevices().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    await widget.app.fetchDevices();
    if (mounted) setState(() {});
  }

  /// 手机端确认配对：输入电脑端显示的 6 位配对码
  Future<void> _unbind(Device d) async {
    try {
      final httpBase = widget.app.relayUrl;
      final res = await http.delete(Uri.parse('$httpBase/api/devices/${d.id}'),
          headers: {
            'Authorization': 'Bearer ${widget.app.token}'
          }).timeout(const Duration(seconds: 15));
      if (res.statusCode != 200 && res.statusCode != 404) {
        throw ApiError('解绑失败 HTTP ${res.statusCode}');
      }
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => _msg = '解绑失败: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final devices = widget.app.devices;
    final active = devices.where((d) => !d.isPending).toList();
    final pending = devices.where((d) => d.isPending).toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('设备'),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: const Color(0xFF15171E),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFF242835)),
              ),
              child: Row(children: [
                const Icon(Icons.cloud_queue,
                    size: 18, color: Color(0xFF4F7CFF)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.app.plan == 'pro'
                            ? 'Pro 版 · 设备额度无限'
                            : '免费版 · 已用 ${widget.app.activeDevices}/${widget.app.deviceLimit} 台',
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '在线 ${active.where((d) => d.online).length} 台'
                        '${pending.isNotEmpty ? ' · 待配对 ${pending.length} 台' : ''}',
                        style: const TextStyle(
                            fontSize: 11, color: Color(0xFF8790A4)),
                      ),
                    ],
                  ),
                ),
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: active.any((d) => d.online)
                        ? const Color(0xFF35C07A)
                        : const Color(0xFF6B7385),
                    shape: BoxShape.circle,
                  ),
                ),
              ]),
            ),
          ),
          if (_msg != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(_msg!,
                  style:
                      const TextStyle(color: Color(0xFFE5544B), fontSize: 12)),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                children: [
                  for (final d in pending)
                    _PendingPairCard(
                      d: d,
                      onConfirm: (dd, code) async {
                        await widget.app.confirmPairDevice(dd.id, code);
                        if (!mounted) return;
                        setState(() => _msg = null);
                        await _refresh();
                      },
                    ),
                  for (final d in active)
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF15171E),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFF242835)),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: const Color(0xFF111319),
                              borderRadius: BorderRadius.circular(12),
                              border:
                                  Border.all(color: const Color(0xFF242835)),
                            ),
                            child: Icon(
                              d.online
                                  ? Icons.desktop_mac
                                  : Icons.desktop_mac_outlined,
                              size: 20,
                              color: d.online
                                  ? const Color(0xFF4F7CFF)
                                  : const Color(0xFF6B7385),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(d.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600)),
                                const SizedBox(height: 4),
                                Row(
                                  children: [
                                    Container(
                                      width: 6,
                                      height: 6,
                                      decoration: BoxDecoration(
                                        color: d.online
                                            ? const Color(0xFF35C07A)
                                            : const Color(0xFF6B7385),
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      d.online
                                          ? (d.version != null &&
                                                  d.version!.isNotEmpty
                                              ? '在线 · v${d.version}'
                                              : '在线')
                                          : '离线',
                                      style: const TextStyle(
                                          fontSize: 11,
                                          color: Color(0xFF8790A4)),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          if (!d.online)
                            TextButton(
                              onPressed: () => _unbind(d),
                              child: const Text('解绑',
                                  style: TextStyle(
                                      fontSize: 13, color: Color(0xFFE5544B))),
                            ),
                        ],
                      ),
                    ),
                  if (devices.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 70),
                      child: AppEmptyState(
                        icon: Icons.devices_outlined,
                        title: '还没有绑定电脑',
                        subtitle: '请先在电脑端打开灵雀，点「出配对码」后回到这里输入 6 位配对码',
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 待配对设备卡片：内嵌 6 位配对码输入 + 确认按钮，空间充足、信息完整。
class _PendingPairCard extends StatefulWidget {
  final Device d;
  final Future<void> Function(Device d, String code) onConfirm;
  const _PendingPairCard({required this.d, required this.onConfirm});

  @override
  State<_PendingPairCard> createState() => _PendingPairCardState();
}

class _PendingPairCardState extends State<_PendingPairCard> {
  final _controller = TextEditingController();
  bool _busy = false;
  String? _err;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final code = _controller.text.trim();
    if (code.isEmpty) return;
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await widget.onConfirm(widget.d, code);
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.link, color: Color(0xFFD99A2B), size: 18),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(widget.d.name,
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
                const Text('待配对',
                    style: TextStyle(fontSize: 11, color: Color(0xFFD99A2B))),
              ],
            ),
            const SizedBox(height: 8),
            const Text('电脑端点「出配对码」，在下方输入 6 位配对码完成绑定。',
                style: TextStyle(fontSize: 12, color: Color(0xFF8790A4))),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              keyboardType: TextInputType.number,
              maxLength: 6,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 26, letterSpacing: 8, fontWeight: FontWeight.w700),
              decoration: const InputDecoration(
                hintText: '000000',
                counterText: '',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_err != null) ...[
              const SizedBox(height: 6),
              Text(_err!,
                  style:
                      const TextStyle(color: Color(0xFFE5544B), fontSize: 12)),
            ],
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Text('确认配对'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
