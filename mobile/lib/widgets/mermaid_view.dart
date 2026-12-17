import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../theme/lingque_theme.dart';
import 'code_block_view.dart';

const _mermaidBackground = Color(0xFF111319);

class _MermaidAssets {
  static Future<String>? _cached;

  static Future<String> load() async {
    try {
      return await (_cached ??=
          rootBundle.loadString('assets/vendor/mermaid.min.js'));
    } catch (_) {
      _cached = null;
      rethrow;
    }
  }
}

String _encodeForInlineScript(String value) {
  return jsonEncode(value)
      .replaceAll('<', r'\u003c')
      .replaceAll('>', r'\u003e')
      .replaceAll('&', r'\u0026')
      .replaceAll('\u2028', r'\u2028')
      .replaceAll('\u2029', r'\u2029');
}

String buildMermaidHtml(String mermaidJs, String code,
    {required bool interactive}) {
  final encodedCode = _encodeForInlineScript(code);
  final viewport = interactive
      ? 'width=device-width, initial-scale=1.0, maximum-scale=4.0, user-scalable=yes'
      : 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no';
  final bodyOverflow = interactive ? 'auto' : 'hidden';
  return '''<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="$viewport">
<style>
  html, body {
    margin: 0;
    padding: 0;
    background: #111319;
    color: #E9ECF3;
    overflow-x: hidden;
    overflow-y: $bodyOverflow;
    -webkit-text-size-adjust: 100%;
  }
  body {
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", sans-serif;
  }
  #container {
    box-sizing: border-box;
    width: 100%;
    min-height: 40px;
    padding: 8px;
    display: flex;
    align-items: flex-start;
    justify-content: center;
    background: #111319;
  }
  #container svg {
    display: block;
    max-width: 100%;
    height: auto;
  }
</style>
</head>
<body>
<div id="container"></div>
<script>$mermaidJs</script>
<script>
(async function () {
  var container = document.getElementById('container');
  function post(obj) {
    try {
      if (window.MermaidBridge && window.MermaidBridge.postMessage) {
        window.MermaidBridge.postMessage(JSON.stringify(obj));
      }
    } catch (e) {}
  }
  function fail(err) {
    var message = '';
    try {
      message = String(err && err.message ? err.message : err);
    } catch (e) {
      message = 'unknown error';
    }
    if (message.length > 240) message = message.slice(0, 240) + '…';
    container.innerHTML = '';
    post({ type: 'error', message: message });
  }
  try {
    mermaid.initialize({
      startOnLoad: false,
      securityLevel: 'strict',
      suppressErrorRendering: true,
      theme: 'dark',
      fontFamily: '-apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", sans-serif',
      themeVariables: {
        background: '#111319',
        primaryColor: '#1D2130',
        primaryTextColor: '#E9ECF3',
        primaryBorderColor: '#4F7CFF',
        lineColor: '#8790A4',
        secondaryColor: '#16213D',
        tertiaryColor: '#15171E',
        mainBkg: '#1D2130',
        nodeBorder: '#4F7CFF',
        clusterBkg: '#15171E',
        clusterBorder: '#242835',
        titleColor: '#E9ECF3',
        edgeLabelBackground: '#15171E',
        textColor: '#E9ECF3',
        actorBkg: '#1D2130',
        actorBorder: '#4F7CFF',
        actorTextColor: '#E9ECF3',
        signalColor: '#8790A4',
        signalTextColor: '#E9ECF3',
        labelBoxBkgColor: '#1D2130',
        labelBoxBorderColor: '#4F7CFF',
        labelTextColor: '#E9ECF3',
        loopTextColor: '#E9ECF3',
        noteBkgColor: '#241C0E',
        noteBorderColor: '#D99A2B',
        noteTextColor: '#E9ECF3'
      },
      flowchart: { htmlLabels: false, useMaxWidth: true, curve: 'basis' },
      sequence: { useMaxWidth: true },
      gantt: { useMaxWidth: true },
      timeline: { useMaxWidth: true }
    });
    var code = $encodedCode;
    await mermaid.parse(code);
    var rendered = await mermaid.render('lq-mermaid-svg', code);
    container.innerHTML = rendered.svg;
    if (rendered.bindFunctions) {
      try { rendered.bindFunctions(container); } catch (e) {}
    }
    window.__mermaidSetZoom = function (scale) {
      var svg = container.querySelector('svg');
      if (!svg) return;
      if (!window.__mermaidBaseWidth) {
        window.__mermaidBaseWidth = svg.getBoundingClientRect().width;
      }
      var base = window.__mermaidBaseWidth || 300;
      svg.style.maxWidth = 'none';
      svg.style.width = Math.max(80, Math.round(base * scale)) + 'px';
      svg.style.height = 'auto';
    };
    if (document.fonts && document.fonts.ready) {
      try { await document.fonts.ready; } catch (e) {}
    }
    await new Promise(function (resolve) {
      requestAnimationFrame(function () { requestAnimationFrame(resolve); });
    });
    var rect = container.getBoundingClientRect();
    post({ type: 'ok', height: Math.max(40, Math.ceil(rect.height)) });
  } catch (err) {
    fail(err);
  }
})();
</script>
</body>
</html>''';
}

/// 在 Mermaid 代码块内渲染图表（离线、自适应高度、失败可回调降级）
class MermaidBlock extends StatefulWidget {
  final String code;
  final bool streaming;

  const MermaidBlock({
    super.key,
    required this.code,
    this.streaming = false,
  });

  @override
  State<MermaidBlock> createState() => _MermaidBlockState();
}

class _MermaidBlockState extends State<MermaidBlock> {
  static const double _maxInlineHeight = 440;

  double? _height;
  String? _error;

  @override
  void didUpdateWidget(covariant MermaidBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code) {
      _height = null;
      _error = null;
    }
  }

  void _onHeight(double height) {
    if (!mounted) return;
    final next = height.clamp(80.0, 3000.0);
    if (_height == null || (_height! - next).abs() > 1) {
      setState(() => _height = next);
    }
  }

  void _onError(String message) {
    if (!mounted || _error != null) return;
    setState(() => _error = message);
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.code));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text('已复制 Mermaid 代码'), duration: Duration(seconds: 1)),
    );
  }

  void _openFullscreen() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MermaidFullscreenPage(code: widget.code),
      ),
    );
  }

  String _shortError(String message) {
    final s = message.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (s.isEmpty) return '渲染失败';
    return s.length > 120 ? '${s.substring(0, 120)}…' : s;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.streaming) {
      return CodeBlockView(
        language: 'mermaid',
        code: widget.code,
        headerLabel: 'Mermaid 图表生成中…',
      );
    }
    if (_error != null) {
      return CodeBlockView(
        language: 'mermaid',
        code: widget.code,
        headerLabel: 'Mermaid 图表',
        errorText: '图表渲染失败，已显示源码：${_shortError(_error!)}',
      );
    }

    final rawHeight = _height;
    final clipped = rawHeight != null && rawHeight > _maxInlineHeight;
    final displayHeight =
        rawHeight == null ? 180.0 : rawHeight.clamp(80.0, _maxInlineHeight);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: _mermaidBackground,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: LqColors.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
            color: LqColors.surface,
            child: Row(
              children: [
                const Icon(Icons.account_tree_rounded,
                    size: 14, color: LqColors.accent),
                const SizedBox(width: 5),
                const Expanded(
                  child: Text(
                    'MERMAID 图表',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF8790A4),
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: _copy,
                  tooltip: '复制 Mermaid 代码',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints(minWidth: 30, minHeight: 30),
                  padding: const EdgeInsets.all(5),
                  splashRadius: 15,
                  icon: const Icon(Icons.copy_rounded,
                      size: 15, color: Color(0xFF8790A4)),
                ),
                IconButton(
                  onPressed: _openFullscreen,
                  tooltip: '全屏查看',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints(minWidth: 30, minHeight: 30),
                  padding: const EdgeInsets.all(5),
                  splashRadius: 15,
                  icon: const Icon(Icons.fullscreen_rounded,
                      size: 17, color: Color(0xFF8790A4)),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: LqColors.line),
          SizedBox(
            height: displayHeight,
            child: Stack(
              fit: StackFit.expand,
              children: [
                MermaidCanvas(
                  key: ValueKey(widget.code),
                  code: widget.code,
                  interactive: false,
                  onHeight: _onHeight,
                  onError: _onError,
                ),
                if (clipped)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(10, 18, 10, 8),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            _mermaidBackground.withAlpha(0),
                            _mermaidBackground.withAlpha(245),
                          ],
                        ),
                      ),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: GestureDetector(
                          onTap: _openFullscreen,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: LqColors.surfaceHigh,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: LqColors.line),
                            ),
                            child: const Text(
                              '全屏查看',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: LqColors.fg,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 全屏 Mermaid 页面：支持缩放按钮与 WebView 手势缩放
class MermaidFullscreenPage extends StatefulWidget {
  final String code;

  const MermaidFullscreenPage({super.key, required this.code});

  @override
  State<MermaidFullscreenPage> createState() => _MermaidFullscreenPageState();
}

class _MermaidFullscreenPageState extends State<MermaidFullscreenPage> {
  String? _error;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0D1117),
      appBar: AppBar(
        backgroundColor: const Color(0xFF15171E),
        foregroundColor: LqColors.fg,
        title: const Text('Mermaid 图表', style: TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            tooltip: '复制 Mermaid 代码',
            icon: const Icon(Icons.copy_rounded, size: 19),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: widget.code));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                    content: Text('已复制 Mermaid 代码'),
                    duration: Duration(seconds: 1)),
              );
            },
          ),
        ],
      ),
      body: SafeArea(
        child: _error != null
            ? SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: CodeBlockView(
                  language: 'mermaid',
                  code: widget.code,
                  headerLabel: 'Mermaid 图表',
                  errorText: '图表渲染失败，已显示源码：$_error',
                ),
              )
            : MermaidCanvas(
                key: ValueKey(widget.code),
                code: widget.code,
                interactive: true,
                onError: (message) {
                  if (mounted) {
                    setState(() => _error = message);
                  }
                },
              ),
      ),
    );
  }
}

/// 单个 WebView 画布：加载本地 mermaid.min.js 渲染，回传高度/错误
class MermaidCanvas extends StatefulWidget {
  final String code;
  final bool interactive;
  final ValueChanged<double>? onHeight;
  final ValueChanged<String>? onError;

  const MermaidCanvas({
    super.key,
    required this.code,
    this.interactive = false,
    this.onHeight,
    this.onError,
  });

  @override
  State<MermaidCanvas> createState() => _MermaidCanvasState();
}

class _MermaidCanvasState extends State<MermaidCanvas> {
  late final WebViewController _controller;
  Timer? _timeout;
  bool _loading = true;
  bool _failed = false;
  double _scale = 1.0;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController();
    unawaited(_configure());
    _timeout = Timer(const Duration(seconds: 12), () {
      _fail('渲染超时');
    });
  }

  @override
  void dispose() {
    _timeout?.cancel();
    super.dispose();
  }

  Future<void> _configure() async {
    try {
      await _controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await _controller.setBackgroundColor(_mermaidBackground);
      await _controller.enableZoom(widget.interactive);
      await _controller.addJavaScriptChannel(
        'MermaidBridge',
        onMessageReceived: _onMessage,
      );
      await _controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            final url = request.url;
            final allowed = url.isEmpty ||
                url.startsWith('about:') ||
                url.startsWith('data:') ||
                url.startsWith('file:');
            if (request.isMainFrame && allowed) {
              return NavigationDecision.navigate;
            }
            return NavigationDecision.prevent;
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame == true) {
              _fail('加载图表页面失败');
            }
          },
        ),
      );
      final mermaidJs = await _MermaidAssets.load();
      if (!mounted) return;
      await _controller.loadHtmlString(
        buildMermaidHtml(mermaidJs, widget.code,
            interactive: widget.interactive),
      );
    } catch (e) {
      _fail('加载 Mermaid 资源失败');
    }
  }

  void _onMessage(JavaScriptMessage message) {
    dynamic data;
    try {
      data = jsonDecode(message.message);
    } catch (_) {
      return;
    }
    if (data is! Map) return;
    if (data['type'] == 'ok') {
      _timeout?.cancel();
      final height = (data['height'] as num?)?.toDouble();
      if (height != null) widget.onHeight?.call(height);
      if (mounted) setState(() => _loading = false);
    } else if (data['type'] == 'error') {
      _fail(data['message']?.toString() ?? '渲染失败');
    }
  }

  void _fail(String message) {
    if (_failed || !mounted) return;
    _failed = true;
    _timeout?.cancel();
    if (mounted) setState(() => _loading = false);
    widget.onError?.call(message);
  }

  void _applyScale(double next) {
    final clamped = next.clamp(0.75, 4.0);
    setState(() => _scale = clamped);
    unawaited(
      _controller.runJavaScript(
        'window.__mermaidSetZoom && window.__mermaidSetZoom($clamped);',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        WebViewWidget(controller: _controller),
        if (_loading)
          const Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation(LqColors.accent),
              ),
            ),
          ),
        if (widget.interactive && !_loading && !_failed)
          Positioned(
            right: 12,
            bottom: 12,
            child: _ZoomControls(
              onZoomIn: () => _applyScale(_scale + 0.25),
              onZoomOut: () => _applyScale(_scale - 0.25),
              onReset: () => _applyScale(1.0),
            ),
          ),
      ],
    );
  }
}

class _ZoomControls extends StatelessWidget {
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onReset;

  const _ZoomControls({
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onReset,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xE615171E),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: LqColors.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _button(Icons.remove_rounded, '缩小', onZoomOut),
          _button(Icons.fit_screen_rounded, '适应屏幕', onReset),
          _button(Icons.add_rounded, '放大', onZoomIn),
        ],
      ),
    );
  }

  Widget _button(IconData icon, String tooltip, VoidCallback onTap) {
    return IconButton(
      onPressed: onTap,
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
      padding: const EdgeInsets.all(7),
      splashRadius: 18,
      icon: Icon(icon, size: 18, color: LqColors.fg),
    );
  }
}
