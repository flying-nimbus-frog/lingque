import 'package:flutter/material.dart';

import 'api/relay.dart';
import 'screens/home_shell.dart';
import 'screens/login_screen.dart';
import 'store/session_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final saved = await SessionStore.load();
  runApp(OpenCodeRemoteApp(saved: saved));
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
  debugPrint('[afterLogin] navigator state null? ${navigatorKey.currentState == null}');
  await navigatorKey.currentState!.pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => HomeShell(app: app)),
    (_) => false,
  );
  debugPrint('[afterLogin] pushed HomeShell');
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
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1F6FEB)),
        useMaterial3: true,
      ),
      home: saved == null
          ? const LoginScreen(savedUrl: null, onLoggedIn: afterLoginAndEnterHome)
          : FutureBuilder(
              future: _restore(saved!),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return LoginScreen(
                      savedUrl: saved!['relay_url'],
                      onLoggedIn: afterLoginAndEnterHome);
                }
                if (!snapshot.hasData) {
                  return const Scaffold(body: Center(child: CircularProgressIndicator()));
                }
                return HomeShell(app: snapshot.data as RelayApp);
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
