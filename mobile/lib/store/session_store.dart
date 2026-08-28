import 'package:shared_preferences/shared_preferences.dart';

class SessionStore {
  static const _kUrl = 'relay_url';
  static const _kToken = 'token';
  static const _kEmail = 'email';
  static const _kPassword = 'password';

  static Future<Map<String, String>?> load() async {
    final sp = await SharedPreferences.getInstance();
    final url = sp.getString(_kUrl);
    final token = sp.getString(_kToken);
    final email = sp.getString(_kEmail);
    if (url == null || token == null || email == null) return null;
    return {_kUrl: url, _kToken: token, _kEmail: email};
  }

  static Future<void> save(String url, String token, String email) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_kUrl, url);
    await sp.setString(_kToken, token);
    await sp.setString(_kEmail, email);
  }

  static Future<void> clear() async {
    final sp = await SharedPreferences.getInstance();
    await sp.remove(_kUrl);
    await sp.remove(_kToken);
  }

  /// 记住的登录凭据（邮箱 + 密码），未记住时密码为空串
  static Future<({String email, String password})> loadCredentials() async {
    final sp = await SharedPreferences.getInstance();
    return (
      email: sp.getString(_kEmail) ?? '',
      password: sp.getString(_kPassword) ?? '',
    );
  }

  static Future<void> saveCredentials(String email, String password) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_kEmail, email);
    await sp.setString(_kPassword, password);
  }

  static Future<void> clearPassword() async {
    final sp = await SharedPreferences.getInstance();
    await sp.remove(_kPassword);
  }
}
