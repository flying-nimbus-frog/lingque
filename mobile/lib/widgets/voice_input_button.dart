import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/voice_input_service.dart';
import '../store/voice_input_prefs.dart';
import '../theme/lingque_theme.dart';

/// 输入区语音按钮，支持两种交互方式：
/// - [VoiceInputMode.hold]：按住录音，松开发送（上滑取消）
/// - [VoiceInputMode.tap]：点一下开始录音，再点一下结束，转写后手动发送
class VoiceInputButton extends StatefulWidget {
  final String relayUrl;
  final String token;
  final TextEditingController controller;
  final bool enabled;
  final VoiceInputMode mode;
  final VoidCallback? onAutoSend;

  const VoiceInputButton({
    super.key,
    required this.relayUrl,
    required this.token,
    required this.controller,
    this.enabled = true,
    this.mode = VoiceInputMode.tap,
    this.onAutoSend,
  });

  @override
  State<VoiceInputButton> createState() => _VoiceInputButtonState();
}

class _VoiceInputButtonState extends State<VoiceInputButton> {
  VoicePhase _phase = VoicePhase.idle;
  VoiceInputService? _service;
  String _prefix = '';
  String _finalized = '';
  String _partial = '';
  bool _restoreOnClose = false;

  // 长按模式内部状态
  bool _autoSend = false;
  bool _releaseDuringConnecting = false;
  bool _holdPointerActive = false;
  bool _holdCancel = false;
  double _holdStartY = 0;

  @override
  void dispose() {
    _service?.cancel();
    _service = null;
    super.dispose();
  }

  void _applyText(String text) {
    widget.controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  Future<void> _start() async {
    if (_phase != VoicePhase.idle) return;
    final prefix = widget.controller.text;
    setState(() {
      _prefix = prefix;
      _finalized = '';
      _partial = '';
      _restoreOnClose = false;
      _autoSend = false;
      _phase = VoicePhase.connecting;
    });
    final svc = VoiceInputService(
      relayUrl: widget.relayUrl,
      token: widget.token,
      onPhase: _onPhase,
      onPartial: (text) {
        if (!mounted) return;
        _partial = text;
        _applyText(_prefix + _finalized + _partial);
      },
      onFinal: (text) {
        if (!mounted) return;
        _finalized += text;
        _partial = '';
        _applyText(_prefix + _finalized);
      },
      onError: (message) {
        if (!mounted) return;
        _partial = '';
        _autoSend = false;
        _releaseDuringConnecting = false;
        _holdCancel = false;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      },
    );
    _service = svc;
    await svc.start();
  }

  void _onPhase(VoicePhase phase) {
    if (!mounted) return;
    if (phase == VoicePhase.recording && _releaseDuringConnecting) {
      // 连接期间用户已松手：连上后立即结束并发送
      _releaseDuringConnecting = false;
      _autoSend = true;
      setState(() => _phase = phase);
      Future.microtask(() {
        if (mounted && _phase == VoicePhase.recording) _stop();
      });
      return;
    }
    if (phase == VoicePhase.idle) {
      final restore = _restoreOnClose;
      final shouldSend = _autoSend && !restore;
      final text = restore ? _prefix : _prefix + _finalized + _partial;
      _applyText(text);
      setState(() {
        _phase = VoicePhase.idle;
        _service = null;
        _restoreOnClose = false;
        _partial = '';
        _autoSend = false;
        _releaseDuringConnecting = false;
        _holdCancel = false;
        _holdPointerActive = false;
      });
      if (shouldSend && widget.controller.text.trim().isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onAutoSend?.call();
        });
      }
    } else {
      setState(() => _phase = phase);
    }
  }

  Future<void> _stop() async {
    await _service?.stop();
  }

  Future<void> _cancel() async {
    _autoSend = false;
    _releaseDuringConnecting = false;
    _restoreOnClose = true;
    await _service?.cancel();
  }

  // ---------- 长按模式指针事件 ----------

  void _onHoldDown(PointerDownEvent e) {
    if (!widget.enabled || _phase != VoicePhase.idle) return;
    _holdPointerActive = true;
    _holdCancel = false;
    _holdStartY = e.position.dy;
    unawaited(_start());
  }

  void _onHoldMove(PointerMoveEvent e) {
    if (!_holdPointerActive) return;
    final movedUp = _holdStartY - e.position.dy > 60;
    if (movedUp != _holdCancel) {
      setState(() => _holdCancel = movedUp);
    }
  }

  void _onHoldUp(PointerUpEvent e) {
    if (!_holdPointerActive) return;
    _holdPointerActive = false;
    if (_holdCancel) {
      _holdCancel = false;
      unawaited(_cancel());
      return;
    }
    if (_phase == VoicePhase.recording) {
      _autoSend = true;
      unawaited(_stop());
    } else if (_phase == VoicePhase.connecting) {
      _releaseDuringConnecting = true;
    }
  }

  void _onHoldCancel(PointerCancelEvent e) {
    if (!_holdPointerActive && _phase == VoicePhase.idle) return;
    _holdPointerActive = false;
    _releaseDuringConnecting = false;
    _autoSend = false;
    if (_phase != VoicePhase.idle) {
      unawaited(_cancel());
    }
  }

  @override
  Widget build(BuildContext context) {
    final visual = _buildVisual();
    if (widget.mode == VoiceInputMode.hold) {
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onHoldDown,
        onPointerMove: _onHoldMove,
        onPointerUp: _onHoldUp,
        onPointerCancel: _onHoldCancel,
        child: visual,
      );
    }
    return visual;
  }

  Widget _buildVisual() {
    if (_phase == VoicePhase.idle) {
      return IgnorePointer(
        ignoring: !widget.enabled,
        child: Opacity(
          opacity: widget.enabled ? 1 : 0.4,
          child: _mainButton(
            icon: Icons.mic_none_rounded,
            tooltip: widget.mode == VoiceInputMode.hold
                ? '按住说话，松开发送（上滑取消）'
                : '点一下开始录音',
            color: LqColors.accent,
            background: LqColors.surface,
            border: LqColors.line,
            onTap: widget.mode == VoiceInputMode.tap ? _start : null,
          ),
        ),
      );
    }
    if (_phase == VoicePhase.connecting || _phase == VoicePhase.finishing) {
      return Container(
        width: 42,
        height: 42,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: LqColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: LqColors.line),
        ),
        child: const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            valueColor: AlwaysStoppedAnimation(LqColors.accent),
          ),
        ),
      );
    }
    // recording
    if (widget.mode == VoiceInputMode.hold) {
      return Opacity(
        opacity: widget.enabled ? 1 : 0.4,
        child: Tooltip(
          message: _holdCancel ? '松开取消' : '松开发送，上滑取消',
          child: Container(
            height: 42,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              gradient: _holdCancel ? null : LqColors.brandGradient,
              color: _holdCancel ? LqColors.surface : null,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: _holdCancel ? LqColors.line : Colors.transparent,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: _holdCancel
                  ? const [
                      Icon(Icons.close_rounded, size: 17, color: LqColors.dim),
                      SizedBox(width: 4),
                      Text('松开取消',
                          style:
                              TextStyle(fontSize: 11.5, color: LqColors.dim)),
                    ]
                  : const [
                      _RecordingWave(),
                      SizedBox(width: 6),
                      Text('松开发送',
                          style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.white)),
                    ],
            ),
          ),
        ),
      );
    }
    // tap 模式录音中：取消 + 结束录音（结束转写后需手动点发送）
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _mainButton(
          icon: Icons.close_rounded,
          tooltip: '取消语音输入',
          color: LqColors.dim,
          background: LqColors.surface,
          border: LqColors.line,
          size: 34,
          iconSize: 17,
          onTap: _cancel,
        ),
        const SizedBox(width: 4),
        _mainButton(
          icon: Icons.stop_rounded,
          tooltip: '结束录音',
          color: Colors.white,
          background: LqColors.accent,
          border: LqColors.accent,
          onTap: _stop,
        ),
      ],
    );
  }

  Widget _mainButton({
    required IconData icon,
    required String tooltip,
    required Color color,
    required Color background,
    required Color border,
    required VoidCallback? onTap,
    double size = 42,
    double iconSize = 20,
  }) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: border),
          ),
          child: Icon(icon, size: iconSize, color: color),
        ),
      ),
    );
  }
}

/// 录音中的声浪动画（品牌蓝紫底上的白色小柱）
class _RecordingWave extends StatefulWidget {
  const _RecordingWave();

  @override
  State<_RecordingWave> createState() => _RecordingWaveState();
}

class _RecordingWaveState extends State<_RecordingWave>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 760),
    )..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, __) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var i = 0; i < 4; i++) ...[
              if (i > 0) const SizedBox(width: 2),
              Container(
                width: 3,
                height: 5 +
                    (math.sin((_ctrl.value * 2 * math.pi) + i * 0.9).abs()) *
                        11,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}
