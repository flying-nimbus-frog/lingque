import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../api/protocol.dart';
import '../api/relay.dart';
import '../config.dart';
import '../push/apns.dart';
import '../store/session_store.dart';
import '../store/voice_input_prefs.dart';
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

  String get _pushLabel {
    switch (_pushState) {
      case '推送已注册':
        return '已开启';
      case '推送未授权':
        return '未授权';
      case '推送注册中…':
        return '开启中…';
      default:
        return '已关闭';
    }
  }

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
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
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
      final res = await http.delete(Uri.parse('$httpBase/api/devices/${d.id}'),
          headers: {
            'Authorization': 'Bearer ${widget.app.token}'
          }).timeout(const Duration(seconds: 15));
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
              style: const TextStyle(fontSize: 12, color: Color(0xFF8790A4)),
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
                style: TextStyle(color: Color(0xFF6B7385), fontSize: 13)),
          ),
        for (final d in pending)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.link, color: Color(0xFFD99A2B), size: 20),
            title: Text(d.name, style: const TextStyle(fontSize: 14)),
            subtitle:
                const Text('待配对（输入电脑端显示的配对码）', style: TextStyle(fontSize: 11)),
            trailing: TextButton(
              onPressed: () => _enterPairCode(d),
              child: const Text('配对',
                  style: TextStyle(fontSize: 13, color: Color(0xFF4F7CFF))),
            ),
          ),
        for (final d in active)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: Icon(
              d.online ? Icons.desktop_mac : Icons.desktop_mac_outlined,
              color:
                  d.online ? const Color(0xFF35C07A) : const Color(0xFF6B7385),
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
                            TextStyle(fontSize: 13, color: Color(0xFFE5544B))),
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
            style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFE5544B)),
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
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已撤回同意，发送前会再次询问')));
        setState(() => _consentState = '未设置');
      }
    }
  }

  Widget _group({required List<Widget> children}) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF15171E),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF242835)),
      ),
      child: Column(children: children),
    );
  }

  Future<void> _pickVoiceInputMode() async {
    final picked = await showModalBottomSheet<VoiceInputMode>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ValueListenableBuilder<VoiceInputMode>(
        valueListenable: VoiceInputPrefs.mode,
        builder: (_, current, __) => SafeArea(
          top: false,
          child: Container(
            decoration: const BoxDecoration(
              color: Color(0xFF15171E),
              borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
              border: Border(
                top: BorderSide(color: Color(0xFF242835)),
                left: BorderSide(color: Color(0xFF242835)),
                right: BorderSide(color: Color(0xFF242835)),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text('语音输入方式',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w700)),
                  ),
                ),
                _voiceModeTile(
                  ctx,
                  mode: VoiceInputMode.hold,
                  title: '长按说话，松开发送',
                  subtitle: '按住麦克风录音，松手自动转写并发送；上滑取消',
                  selected: current == VoiceInputMode.hold,
                ),
                _voiceModeTile(
                  ctx,
                  mode: VoiceInputMode.tap,
                  title: '点一下开始，再点一下结束',
                  subtitle: '适合慢慢说：结束录音后文字进入输入框，由你手动发送',
                  selected: current == VoiceInputMode.tap,
                ),
                const SizedBox(height: 10),
              ],
            ),
          ),
        ),
      ),
    );
    if (picked != null) {
      await VoiceInputPrefs.setMode(picked);
    }
  }

  Widget _voiceModeTile(
    BuildContext ctx, {
    required VoiceInputMode mode,
    required String title,
    required String subtitle,
    required bool selected,
  }) {
    return ListTile(
      dense: true,
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_off,
        size: 20,
        color: selected ? const Color(0xFF4F7CFF) : const Color(0xFF6B7385),
      ),
      title: Text(title, style: const TextStyle(fontSize: 13.5)),
      subtitle: Text(subtitle,
          style: const TextStyle(fontSize: 11, color: Color(0xFF8790A4))),
      onTap: () => Navigator.pop(ctx, mode),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pro = widget.app.plan == 'pro';
    final used = widget.app.activeDevices;
    final limit = widget.app.deviceLimit <= 0 ? 1 : widget.app.deviceLimit;
    final ratio = pro ? 1.0 : (used / limit).clamp(0.0, 1.0);
    final initial =
        widget.app.email.isEmpty ? '?' : widget.app.email[0].toUpperCase();
    return Scaffold(
      appBar: AppBar(title: const Text('我的')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          // 头像 + 账号
          Row(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: 54,
                    height: 54,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF4F7CFF), Color(0xFF7C5CFF)],
                      ),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(
                      initial,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Positioned(
                    right: -2,
                    bottom: -2,
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: const Color(0xFF35C07A),
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: const Color(0xFF08090C), width: 2),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.app.email,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      pro ? 'Pro 版' : '免费版',
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF8790A4)),
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color:
                      pro ? const Color(0xFF16213D) : const Color(0xFF111319),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: const Color(0xFF242835)),
                ),
                child: Text(
                  pro ? 'PRO' : 'FREE',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color:
                        pro ? const Color(0xFF4F7CFF) : const Color(0xFF8790A4),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // 套餐额度卡
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF15171E), Color(0xFF12172A)],
              ),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFF242835)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text('设备额度',
                        style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600)),
                    const Spacer(),
                    Text(
                      pro ? '设备不限' : '$used / $limit',
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF8790A4)),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: ratio.toDouble(),
                    minHeight: 6,
                    backgroundColor: const Color(0xFF242835),
                    valueColor: const AlwaysStoppedAnimation(Color(0xFF4F7CFF)),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        pro ? 'Pro 版支持绑定更多电脑' : '升级 Pro 可绑定更多电脑',
                        style: const TextStyle(
                            fontSize: 12, color: Color(0xFF8790A4)),
                      ),
                    ),
                    if (!pro)
                      GestureDetector(
                        onTap: () => ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Pro 升级暂未开放，敬请期待')),
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [Color(0xFF4F7CFF), Color(0xFF7C5CFF)],
                            ),
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: const Text('升级 Pro',
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white)),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          // 我的设备
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF15171E),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFF242835)),
            ),
            child: _buildDevices(),
          ),
          const SizedBox(height: 12),
          _group(children: [
            ListTile(
              leading: const Icon(Icons.notifications_outlined, size: 20),
              title: const Text('推送通知', style: TextStyle(fontSize: 14)),
              subtitle: Text(_pushLabel,
                  style:
                      const TextStyle(fontSize: 12, color: Color(0xFF8790A4))),
              trailing: Switch(
                value: _pushState == '推送已注册',
                onChanged: (_) => _initPush(),
              ),
              onTap: _initPush,
            ),
            const Divider(height: 1, indent: 56),
            ValueListenableBuilder<VoiceInputMode>(
              valueListenable: VoiceInputPrefs.mode,
              builder: (_, mode, __) => ListTile(
                leading: const Icon(Icons.mic_none_outlined, size: 20),
                title: const Text('语音输入方式', style: TextStyle(fontSize: 14)),
                subtitle: Text(
                  mode == VoiceInputMode.hold
                      ? '长按录音，松开发送'
                      : '点一下开始录音，再点一下结束录音',
                  style:
                      const TextStyle(fontSize: 12, color: Color(0xFF8790A4)),
                ),
                trailing: const Icon(Icons.chevron_right,
                    size: 18, color: Color(0xFF6B7385)),
                onTap: _pickVoiceInputMode,
              ),
            ),
            const Divider(height: 1, indent: 56),
            ListTile(
              leading: const Icon(Icons.privacy_tip_outlined, size: 20),
              title: const Text('数据与隐私', style: TextStyle(fontSize: 14)),
              subtitle: Text(_consentState,
                  style:
                      const TextStyle(fontSize: 12, color: Color(0xFF8790A4))),
              trailing: const Icon(Icons.chevron_right,
                  size: 18, color: Color(0xFF6B7385)),
              onTap: _openPrivacy,
            ),
          ]),
          if (_msg != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_msg!,
                  style:
                      const TextStyle(color: Color(0xFFE5544B), fontSize: 12)),
            ),
          const SizedBox(height: 12),
          _group(children: [
            ListTile(
              leading: const Icon(Icons.logout, size: 20),
              title: const Text('退出登录', style: TextStyle(fontSize: 14)),
              onTap: _logout,
            ),
            const Divider(height: 1, indent: 56),
            ListTile(
              leading: const Icon(Icons.delete_outline,
                  size: 20, color: Color(0xFFE5544B)),
              title: const Text('删除账号',
                  style: TextStyle(fontSize: 14, color: Color(0xFFE5544B))),
              onTap: _deleteAccount,
            ),
          ]),
          const SizedBox(height: 24),
          const Center(
            child: Text('灵雀 Lingque v$appVersion',
                style: TextStyle(fontSize: 12, color: Color(0xFF6B7385))),
          ),
        ],
      ),
    );
  }
}
