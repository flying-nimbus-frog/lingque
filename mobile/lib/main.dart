import 'package:flutter/material.dart';

import 'api/relay.dart';
import 'screens/workbench_screen.dart';
import 'screens/login_screen.dart';
import 'store/session_store.dart';
import 'store/voice_input_prefs.dart';
import 'theme/lingque_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _installErrorHandlers();
  final saved = await SessionStore.load();
  await VoiceInputPrefs.ensureLoaded();
  runApp(OpenCodeRemoteApp(saved: saved));
}

/// 全局异常兜底：
/// - build 抛异常时 ErrorWidget 默认是灰色块（release 下无任何提示，用户直接看到"灰屏"），
///   换成红色错误面板 + 原因，可见、可反馈；
/// - FlutterError.onError 保持默认输出到控制台/系统日志，便于真机排查（flutter run、syslog）。
void _installErrorHandlers() {
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
  };
  ErrorWidget.builder = (details) => AppErrorView(details: details);
}

/// 展示异常详情与提示的错误面板（替代默认灰色 ErrorWidget）
class AppErrorView extends StatelessWidget {
  final FlutterErrorDetails details;
  const AppErrorView({super.key, required this.details});

  @override
  Widget build(BuildContext context) {
    final err = details.exception;
    final brief =
        err is Error ? err.toString().split('\n').first : err.toString();
    return Container(
      width: double.infinity,
      height: double.infinity,
      color: const Color(0xFF15171E),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 32, color: Color(0xFFE5544B)),
          const SizedBox(height: 8),
          const Text('界面出错，请反馈此信息',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFFE5544B))),
          const SizedBox(height: 8),
          Text(
            brief,
            maxLines: 8,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                fontSize: 12, height: 1.5, color: Color(0xFF8790A4)),
          ),
          const SizedBox(height: 6),
          if (details.stack != null)
            Text(
              details.stack!.toString(),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 10, height: 1.4, color: Color(0xFF6B7385)),
            ),
          const SizedBox(height: 10),
          const Text('点击右上角刷新或退出重试；若反复出现请截图反馈',
              style: TextStyle(fontSize: 11, color: Color(0xFF6B7385))),
        ],
      ),
    );
  }
}

final navigatorKey = GlobalKey<NavigatorState>();

/// 登录成功后的统一处理：保存会话 → 拉取设备 → 连接 WS → 进入主页。
/// 所有入口（主登录页、退出登录后、删除账号后）共用，避免漏跳转。
Future<void> afterLoginAndEnterHome(RelayApp app) async {
  debugPrint('[afterLogin] start');
  try {
    await SessionStore.save(app.relayUrl, app.token, app.email);
    debugPrint('[afterLogin] session saved');
  } catch (e) {
    debugPrint('[afterLogin] 保存会话失败: $e');
  }
  // 登录成功即进入主页；设备列表/WS 由页面内状态与重连机制处理
  try {
    await app.fetchDevices();
    debugPrint('[afterLogin] fetchDevices OK n=${app.devices.length}');
  } catch (e) {
    debugPrint('[afterLogin] login fetchDevices 失败: $e');
  }
  try {
    await app.connect();
    debugPrint('[afterLogin] connect OK');
  } catch (e) {
    debugPrint('[afterLogin] login connect 失败: $e');
  }
  debugPrint(
      '[afterLogin] navigator state null? ${navigatorKey.currentState == null}');
  await navigatorKey.currentState!.pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => WorkbenchScreen(app: app)),
    (_) => false,
  );
  debugPrint('[afterLogin] pushed Workbench');
}

class OpenCodeRemoteApp extends StatelessWidget {
  final Map<String, String>? saved;
  const OpenCodeRemoteApp({super.key, this.saved});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '灵雀 Lingque',
      debugShowCheckedModeBanner: false,
      navigatorKey: navigatorKey,
      theme: buildLingqueTheme(),
      darkTheme: buildLingqueTheme(),
      themeMode: ThemeMode.dark,
      home: saved == null
          ? const LoginScreen(
              savedUrl: null, onLoggedIn: afterLoginAndEnterHome)
          : FutureBuilder(
              future: _restore(saved!),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return LoginScreen(
                      savedUrl: saved!['relay_url'],
                      onLoggedIn: afterLoginAndEnterHome);
                }
                if (!snapshot.hasData) {
                  return const Scaffold(
                      body: Center(child: CircularProgressIndicator()));
                }
                return WorkbenchScreen(app: snapshot.data as RelayApp);
              },
            ),
    );
  }

  Future<RelayApp> _restore(Map<String, String> saved) async {
    final app = RelayApp(
      relayUrl: saved['relay_url']!,
      token: saved['token']!,
      email: saved['email']!,
    );
    // 设备/WS 失败不阻断进入：页面内状态条会显示离线/重连中
    try {
      await app.fetchDevices();
    } catch (e) {
      debugPrint('[main] restore fetchDevices 失败: $e');
    }
    try {
      await app.connect();
    } catch (e) {
      debugPrint('[main] restore connect 失败: $e');
    }
    return app;
  }
}
