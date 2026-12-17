import 'package:flutter/material.dart';

import '../api/relay.dart';
import '../config.dart';
import '../store/session_store.dart';
import '../widgets/app_states.dart';
import 'forgot_password_screen.dart';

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
    debugPrint(
        '[login] submit: url=${_url.text.trim()} email=${_email.text.trim()}');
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
        await SessionStore.saveCredentials(_email.text.trim(), _password.text);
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF10152A), Color(0xFF08090C)],
            stops: [0, 0.55],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(26),
                          border: Border.all(color: const Color(0xFF242835)),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x334F7CFF),
                              blurRadius: 40,
                              spreadRadius: 2,
                            ),
                          ],
                        ),
                        child: Image.asset('assets/icon/icon-1024-opaque.png',
                            width: 80, height: 80),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text('灵雀 Lingque',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 24, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 4),
                    Text(_registerMode ? '注册账号，绑定你的电脑' : '登录后连接你的电脑',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Color(0xFF8790A4))),
                    const SizedBox(height: 28),
                    TextFormField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      style: const TextStyle(color: Color(0xFFE9ECF3)),
                      decoration: InputDecoration(
                        labelText: '邮箱',
                        prefixIcon: const Icon(Icons.alternate_email,
                            size: 18, color: Color(0xFF6B7385)),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      validator: (v) =>
                          (v == null || !v.contains('@')) ? '请输入邮箱' : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _password,
                      obscureText: true,
                      style: const TextStyle(color: Color(0xFFE9ECF3)),
                      decoration: InputDecoration(
                        labelText: '密码',
                        prefixIcon: const Icon(Icons.lock_outline,
                            size: 18, color: Color(0xFF6B7385)),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      validator: (v) =>
                          (v == null || v.length < 6) ? '至少 6 位' : null,
                    ),
                    Row(
                      children: [
                        SizedBox(
                          width: 36,
                          height: 36,
                          child: Checkbox(
                            value: _remember,
                            activeColor: const Color(0xFF4F7CFF),
                            side: const BorderSide(color: Color(0xFF3A4054)),
                            onChanged: (v) =>
                                setState(() => _remember = v ?? true),
                          ),
                        ),
                        const Text('记住账号密码，下次免输入',
                            style: TextStyle(
                                fontSize: 13, color: Color(0xFF8790A4))),
                      ],
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 9),
                        decoration: BoxDecoration(
                          color: const Color(0xFF2A1715),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFF4A2724)),
                        ),
                        child: Text(_error!,
                            style: const TextStyle(
                                color: Color(0xFFE5544B), fontSize: 12)),
                      ),
                    ],
                    const SizedBox(height: 18),
                    BrandButton(
                      label: _registerMode ? '注册并登录' : '登录',
                      busy: _busy,
                      onPressed: _busy ? null : _submit,
                    ),
                    const SizedBox(height: 6),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () =>
                              setState(() => _registerMode = !_registerMode),
                      child: Text(_registerMode ? '已有账号？去登录' : '没有账号？去注册'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const ForgotPasswordScreen()),
                      ),
                      child: const Text('忘记密码？',
                          style: TextStyle(
                              fontSize: 13, color: Color(0xFF8790A4))),
                    ),
                    const SizedBox(height: 8),
                    const Divider(height: 1),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
