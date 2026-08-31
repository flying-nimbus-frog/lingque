import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../api/protocol.dart';
import '../api/relay.dart';
import '../config.dart';
import '../push/apns.dart';
import '../store/session_store.dart';
import '../widgets/ai_consent.dart';
import '../main.dart';
import 'login_screen.dart';

/// 「我」Tab：账号、设备（并入）、套餐、推送、退出登录、删除账号
class MeScreen extends StatefulWidget {
  final RelayApp app;
  const MeScreen({super.key, required this.app});

  @override
  State<MeScreen> createState() => _MeScreenState();
}

class _MeScreenState extends State<MeScreen> {
  String _pushState = '';
  String _consentState = '';
  String? _msg;
  StreamSubscription<dynamic>? _sub;

  @override
  void initState() {
    super.initState();
    widget.app.fetchPlan();
    _initPush();
    _refreshConsent();
    _sub = widget.app.events.listen((ev) {
      if (ev['type'] == 'device.online' || ev['type'] == 'device.list') {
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

  Future<void> _refreshDevices() async {
    await widget.app.fetchDevices();
    if (mounted) setState(() {});
  }

  /// 手机端确认配对：输入电脑端显示的 6 位配对码
  Future<void> _enterPairCode(Device d) async {
    final controller = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('配对', textAlign: TextAlign.center),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('设备「${d.name}」等待配对。\n请输入电脑端显示的 6 位配对码：',
                style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 28, letterSpacing: 8, fontWeight: FontWeight.w700),
              decoration: const InputDecoration(
                hintText: '000000',
                counterText: '',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) =>
                  Navigator.pop(dialogContext, controller.text.trim()),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('确认配对'),
          ),
        ],
      ),
    );
    if (code == null || code.isEmpty) return;
    try {
      await widget.app.confirmPairDevice(d.id, code);
      if (!mounted) return;
      setState(() => _msg = null);
      await _refreshDevices();
    } catch (e) {
      if (mounted) setState(() => _msg = '配对失败: $e');
    }
  }

  Future<void> _unbind(Device d) async {
    try {
      final httpBase = widget.app.relayUrl;
      final res = await http
          .delete(Uri.parse('$httpBase/api/devices/${d.id}'),
              headers: {'Authorization': 'Bearer ${widget.app.token}'})
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200 && res.statusCode != 404) {
        throw ApiError('解绑失败 HTTP ${res.statusCode}');
      }
      await _refreshDevices();
    } catch (e) {
      if (mounted) setState(() => _msg = '解绑失败: $e');
    }
  }

  Widget _buildDevices() {
    final devices = widget.app.devices;
    final active = devices.where((d) => !d.isPending).toList();
    final pending = devices.where((d) => d.isPending).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text('我的设备',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            const Spacer(),
            Text(
              widget.app.plan == 'pro'
                  ? 'Pro · 设备不限'
                  : '免费版 · ${widget.app.activeDevices}/${widget.app.deviceLimit}',
              style: const TextStyle(fontSize: 12, color: Color(0xFF57606A)),
            ),
            IconButton(
              tooltip: '刷新',
              icon: const Icon(Icons.refresh, size: 18),
              onPressed: _refreshDevices,
            ),
          ],
        ),
        if (devices.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('暂无设备，请先在电脑端打开应用并注册本机为设备',
                style: TextStyle(color: Colors.grey, fontSize: 13)),
          ),
        for (final d in pending)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.link, color: Colors.orange, size: 20),
            title: Text(d.name, style: const TextStyle(fontSize: 14)),
            subtitle: const Text('待配对（输入电脑端显示的配对码）',
                style: TextStyle(fontSize: 11)),
            trailing: TextButton(
              onPressed: () => _enterPairCode(d),
              child: const Text('配对',
                  style: TextStyle(fontSize: 13, color: Color(0xFF1F6FEB))),
            ),
          ),
        for (final d in active)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: Icon(
              d.online ? Icons.desktop_mac : Icons.desktop_mac_outlined,
              color: d.online ? Colors.green : Colors.grey,
              size: 20,
            ),
            title: Text(d.name, style: const TextStyle(fontSize: 14)),
            subtitle: Text(d.online ? '在线' : '离线',
                style: const TextStyle(fontSize: 11)),
            trailing: !d.online
                ? TextButton(
                    onPressed: () => _unbind(d),
                    child: const Text('解绑',
                        style:
                            TextStyle(fontSize: 13, color: Colors.red)),
                  )
                : null,
          ),
      ],
    );
  }

  Future<void> _initPush() async {
    try {
      final granted = await Apns.requestPermission();
      if (!granted) {
        if (mounted) setState(() => _pushState = '推送未授权');
        return;
      }
      setState(() => _pushState = '推送注册中…');
      Apns.onToken((token) async {
        await widget.app.registerPushToken(token);
        if (mounted) setState(() => _pushState = '推送已注册');
      });
      final token = await Apns.getToken();
      if (token != null && token.isNotEmpty) {
        await widget.app.registerPushToken(token);
        if (mounted) setState(() => _pushState = '推送已注册');
      }
    } catch (_) {}
  }

  Future<void> _logout() async {
    try {
      final t = await Apns.getToken();
      if (t != null && t.isNotEmpty) {
        await widget.app.unregisterPushToken(t);
      }
    } catch (_) {}
    await widget.app.close();
    await SessionStore.clear();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => LoginScreen(
          savedUrl: widget.app.relayUrl,
          onLoggedIn: afterLoginAndEnterHome,
        ),
      ),
      (_) => false,
    );
  }

  Future<void> _deleteAccount() async {
    final passwordController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除账号'),
        content: StatefulBuilder(
          builder: (dialogContext, setDialogState) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '删除后账号、设备绑定和推送设置将被永久清除，且无法恢复。此操作不可撤销。',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: passwordController,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: '输入密码确认',
                  border: OutlineInputBorder(),
                ),
                autofocus: true,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('永久删除'),
          ),
        ],
      ),
    );
    final password = passwordController.text;
    if (confirmed != true || password.isEmpty) return;

    try {
      await widget.app.deleteAccount(password);
      await widget.app.close();
      await SessionStore.clear();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(
            builder: (_) => const LoginScreen(
                savedUrl: null, onLoggedIn: afterLoginAndEnterHome)),
        (_) => false,
      );
    } catch (e) {
      if (mounted) setState(() => _msg = '删除失败: $e');
    }
  }

  Future<void> _refreshConsent() async {
    final ok = await aiDataConsentGranted();
    if (mounted) setState(() => _consentState = ok ? '已同意' : '未设置');
  }

  Future<void> _openPrivacy() async {
    final granted = await aiDataConsentGranted();
    if (!mounted) return;
    final status = granted ? '已同意' : '未同意';
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('数据与隐私'),
        content: SingleChildScrollView(
          child: Text(
            '$kAiDataConsentExplain\n\n当前状态：$status',
            style: const TextStyle(fontSize: 14, height: 1.5),
          ),
        ),
        actions: [
          if (granted)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'revoke'),
              child: const Text('撤回同意'),
            )
          else
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'consent'),
              child: const Text('同意并使用'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'close'),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
    if (r == 'consent') {
      await setAiDataConsent(true);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已同意，可以放心使用 AI 了')));
        setState(() => _consentState = '已同意');
      }
    } else if (r == 'revoke') {
      await setAiDataConsent(false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已撤回同意，发送前会再次询问')));
        setState(() => _consentState = '未设置');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('我'),
        actions: [
          IconButton(
            tooltip: '关闭',
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.pop(context),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: CircleAvatar(
              backgroundColor: const Color(0xFF1F6FEB),
              child: Text(
                widget.app.email.isEmpty
                    ? '?'
                    : widget.app.email[0].toUpperCase(),
                style: const TextStyle(color: Colors.white),
              ),
            ),
            title: Text(widget.app.email,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: Text(
              widget.app.plan == 'pro'
                  ? 'Pro 版'
                  : '免费版 · 设备 ${widget.app.activeDevices}/${widget.app.deviceLimit}',
              style: const TextStyle(fontSize: 12, color: Color(0xFF57606A)),
            ),
          ),
          const SizedBox(height: 8),
          Container(
            margin: const EdgeInsets.only(top: 12),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFF6F8FA),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFE1E4E8)),
            ),
            child: _buildDevices(),
          ),
          const SizedBox(height: 12),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.notifications_outlined, size: 20),
            title: const Text('推送通知', style: TextStyle(fontSize: 14)),
            subtitle: Text(_pushState,
                style: const TextStyle(fontSize: 12, color: Color(0xFF57606A))),
            onTap: _initPush,
          ),
          if (_msg != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_msg!,
                  style: const TextStyle(color: Colors.red, fontSize: 12)),
            ),
          const SizedBox(height: 8),
          const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.privacy_tip_outlined, size: 20),
            title: const Text('数据与隐私', style: TextStyle(fontSize: 14)),
            subtitle: Text(_consentState,
                style: const TextStyle(fontSize: 12, color: Color(0xFF57606A))),
            onTap: _openPrivacy,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.logout, size: 20),
            title: const Text('退出登录', style: TextStyle(fontSize: 14)),
            onTap: _logout,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.delete_outline, size: 20, color: Colors.red),
            title: const Text('删除账号',
                style: TextStyle(fontSize: 14, color: Colors.red)),
            onTap: _deleteAccount,
          ),
          const SizedBox(height: 24),
          const Center(
            child: Text('灵雀 Lingque v$appVersion',
                style: TextStyle(fontSize: 12, color: Color(0xFF8C959F))),
          ),
        ],
      ),
    );
  }
}