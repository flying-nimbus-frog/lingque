import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 语音输入交互方式：
/// - [hold] 长按录音，松开发送（上滑取消）
/// - [tap] 点一下开始录音，再点一下结束录音，转写后由用户手动发送
enum VoiceInputMode { hold, tap }

class VoiceInputPrefs {
  static const _key = 'voice_input_mode';
  static final ValueNotifier<VoiceInputMode> mode =
      ValueNotifier<VoiceInputMode>(VoiceInputMode.tap);
  static bool _loaded = false;

  static Future<void> ensureLoaded() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == 'hold') mode.value = VoiceInputMode.hold;
      if (raw == 'tap') mode.value = VoiceInputMode.tap;
    } catch (_) {}
    _loaded = true;
  }

  static Future<void> setMode(VoiceInputMode value) async {
    mode.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, value.name);
    } catch (_) {}
  }
}
