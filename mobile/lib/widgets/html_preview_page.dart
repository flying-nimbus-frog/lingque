import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../theme/lingque_theme.dart';

const _csp =
    "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:;";

/// 把 HTML 片段/文档包进带 CSP 的沙盒文档
String buildHtmlPreviewDocument(String code) {
  const cspMeta = '<meta http-equiv="Content-Security-Policy" content="$_csp">';
  const viewportMeta =
      '<meta name="viewport" content="width=device-width, initial-scale=1.0">';
  final head = RegExp(r'<head\b[^>]*>', caseSensitive: false);
  final lower = code.toLowerCase();
  if (lower.contains('<html') && head.hasMatch(code)) {
    return code.replaceFirstMapped(
      head,
      (m) => '${m.group(0)}$cspMeta$viewportMeta',
    );
  }
  if (lower.contains('<html')) {
    return code.replaceFirstMapped(
      RegExp(r'<html\b[^>]*>', caseSensitive: false),
      (m) => '${m.group(0)}<head>$cspMeta$viewportMeta</head>',
    );
  }
  return '<!DOCTYPE html><html><head><meta charset="utf-8">$cspMeta'
      '$viewportMeta</head><body>$code</body></html>';
}

/// HTML 源码预览：不执行脚本、不加载外部资源、禁止跳转
class HtmlPreviewPage extends StatefulWidget {
  final String code;

  const HtmlPreviewPage({super.key, required this.code});

  @override
  State<HtmlPreviewPage> createState() => _HtmlPreviewPageState();
}

class _HtmlPreviewPageState extends State<HtmlPreviewPage> {
  late final WebViewController _controller;
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController();
    _configure();
  }

  Future<void> _configure() async {
    try {
      await _controller.setJavaScriptMode(JavaScriptMode.disabled);
      await _controller.setBackgroundColor(Colors.white);
      await _controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            final url = request.url;
            final allowed = url.isEmpty ||
                url.startsWith('about:') ||
                url.startsWith('data:');
            if (request.isMainFrame && allowed) {
              return NavigationDecision.navigate;
            }
            return NavigationDecision.prevent;
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _loading = false);
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame == true && mounted) {
              setState(() {
                _loading = false;
                _failed = true;
              });
            }
          },
        ),
      );
      if (!mounted) return;
      await _controller.loadHtmlString(buildHtmlPreviewDocument(widget.code));
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: const Color(0xFF15171E),
        foregroundColor: LqColors.fg,
        title: const Text('HTML 预览', style: TextStyle(fontSize: 16)),
      ),
      body: SafeArea(
        child: _failed
            ? const Center(
                child: Text(
                  'HTML 预览加载失败',
                  style: TextStyle(color: LqColors.dim, fontSize: 13),
                ),
              )
            : Stack(
                fit: StackFit.expand,
                children: [
                  WebViewWidget(controller: _controller),
                  if (_loading)
                    const Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor: AlwaysStoppedAnimation(LqColors.accent),
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}
