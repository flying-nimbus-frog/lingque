import 'package:flutter/material.dart';

import '../api/relay.dart';
import '../widgets/app_states.dart';

class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  final _email = TextEditingController();
  bool _busy = false;
  bool _sent = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final email = _email.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _error = '请输入邮箱');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await RelayApp.forgotPassword(email);
      setState(() => _sent = true);
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('忘记密码')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_sent)
              const Column(
                children: [
                  Text('📧',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 44)),
                  SizedBox(height: 12),
                  Text('重置链接已发送',
                      textAlign: TextAlign.center,
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  SizedBox(height: 8),
                  Text('请查收邮件，点击链接设置新密码（1 小时内有效）',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF8790A4))),
                ],
              )
            else ...[
              const Text('输入注册邮箱，我们会发送密码重置链接',
                  style: TextStyle(color: Color(0xFF8790A4))),
              const SizedBox(height: 16),
              TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  labelText: '邮箱',
                  border: OutlineInputBorder(),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!,
                    style: const TextStyle(
                        color: Color(0xFFE5544B), fontSize: 13)),
              ],
              const SizedBox(height: 20),
              BrandButton(
                label: '发送重置链接',
                busy: _busy,
                onPressed: _busy ? null : _submit,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
