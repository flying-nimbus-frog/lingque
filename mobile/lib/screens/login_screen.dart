import 'package:flutter/material.dart';

import '../api/demo_relay.dart';
import '../api/relay.dart';
import '../config.dart';
import '../store/session_store.dart';
import 'forgot_password_screen.dart';
import 'home_shell.dart';

class LoginScreen extends StatefulWidget {
  final String? savedUrl;
  final Future<void> Function(RelayApp app) onLoggedIn;
  const LoginScreen({super.key, this.savedUrl, required this.onLoggedIn});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _url =
      TextEditingController(text: widget.savedUrl ?? defaultRelayUrl);
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _remember = true;
  bool _registerMode = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadSaved();
  }

  /// 读取记住的账号密码，自动填入，省去每次输入
  Future<void> _loadSaved() async {
    final creds = await SessionStore.loadCredentials();
    if (!mounted) return;
    setState(() {
      _email.text = creds.email;
      _password.text = creds.password;
    });
  }

  @override
  void dispose() {
    _url.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    debugPrint('[login] submit: url=${_url.text.trim()} email=${_email.text.trim()}');
    if (!_formKey.currentState!.validate()) {
      debugPrint('[login] validate failed');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final url = _url.text.trim();
      debugPrint('[login] calling RelayApp.login ...');
      final app = _registerMode
          ? await RelayApp.register(url, _email.text.trim(), _password.text)
          : await RelayApp.login(url, _email.text.trim(), _password.text);
      debugPrint('[login] login OK token=${app.token.substring(0, 10)}');
      // 记住账号密码：下次进入自动填入，免手动输入
      if (_remember) {
        await SessionStore.saveCredentials(
            _email.text.trim(), _password.text);
      } else {
        await SessionStore.clearPassword();
      }
      if (!mounted) {
        debugPrint('[login] !mounted, skip onLoggedIn');
        return;
      }
      await widget.onLoggedIn(app);
      debugPrint('[login] onLoggedIn done');
    } catch (e) {
      debugPrint('[login] ERROR: $e');
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 进入演示模式：无需账号/电脑，用内置模拟数据体验全流程
  Future<void> _enterDemo() async {
    final app = DemoRelayApp();
    await app.fetchDevices();
    await app.connect();
    if (!mounted) return;
    await Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => HomeShell(app: app)),
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Image.asset('assets/icon/icon-1024-opaque.png',
                      width: 88, height: 88),
                  const SizedBox(height: 12),
                  const Text('灵雀 Lingque',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  Text(_registerMode ? '注册账号，绑定你的电脑' : '登录后连接你的电脑',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Color(0xFF57606A))),
                  const SizedBox(height: 28),
                  TextFormField(
                    controller: _email,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: '邮箱',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) =>
                        (v == null || !v.contains('@')) ? '请输入邮箱' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _password,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: '密码',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) => (v == null || v.length < 6) ? '至少 6 位' : null,
                  ),
                  Row(
                    children: [
                      Checkbox(
                        value: _remember,
                        onChanged: (v) => setState(() => _remember = v ?? true),
                      ),
                      const Text('记住账号密码，下次免输入'),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 13)),
                  ],
                  const SizedBox(height: 20),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1F6FEB),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : Text(_registerMode ? '注册并登录' : '登录',
                            style: const TextStyle(fontWeight: FontWeight.w700)),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() => _registerMode = !_registerMode),
                    child: Text(_registerMode ? '已有账号？去登录' : '没有账号？去注册'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const ForgotPasswordScreen()),
                    ),
                    child: const Text('忘记密码？',
                        style: TextStyle(fontSize: 13, color: Color(0xFF57606A))),
                  ),
                  const SizedBox(height: 8),
                  const Divider(height: 1),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _enterDemo,
                    icon: const Icon(Icons.smartphone, size: 18),
                    label: const Text('体验演示（无需电脑）'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF1F6FEB),
                      side: const BorderSide(color: Color(0xFF1F6FEB)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
