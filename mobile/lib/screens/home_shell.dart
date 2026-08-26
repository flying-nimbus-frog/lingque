import 'package:flutter/material.dart';

import '../api/relay.dart';
import 'run_screen.dart';

/// 首页外壳：单页（运行工作台），「我」已收进右上角设置
class HomeShell extends StatefulWidget {
  final RelayApp app;
  const HomeShell({super.key, required this.app});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  @override
  Widget build(BuildContext context) {
    return RunScreen(app: widget.app);
  }
}
