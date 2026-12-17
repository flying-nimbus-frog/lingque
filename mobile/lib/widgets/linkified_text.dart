import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

const linkColor = Color(0xFF4F7CFF);

/// 末尾标点（ASCII + 中文全角），用于从 URL 尾巴上剥掉，避免链接被污染
final trailingPunct = RegExp(r'''[?!.,;:*_~…"'）)]+$''');

/// URL 可用的字符集：排除空白、引号、括号、以及中日韩文字/全角符号，
/// 避免 URL 后面紧跟中文时被整段吞进链接
const urlCharClass =
    r'''[^\s<>"'`（）()\[\]\u4e00-\u9fff\u3400-\u4dbf\u3000-\u303f\uff00-\uffef\u3040-\u30ff\uac00-\ud7af]''';

/// 常见网站顶级域名白名单：裸域名（如 zhileai.net）只在这些后缀下才当链接，
/// 避免把 file.md、config.json、v1.2.3 等误判成链接
const webTlds =
    r'''com|net|org|io|ai|co|me|tv|info|biz|app|dev|tech|online|site|store|shop|top|xyz|live|blog|pro|vip|name|cc|cloud|space|digital|design|media|news|video|game|one|mobi|asia|club|fun|cool|world|life|today|work|run|us|uk|de|fr|jp|kr|ru|au|ca|br|mx|nl|se|ch|it|es|pl|no|fi|dk|at|be|pt|gr|ie|tr|sg|hk|tw|my|th|vn|id|ph|nz|za|il|ae|in|cn''';

// ignore: prefer_interpolation_to_compose_strings
const bareHost = r'''(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+(?:''' +
    webTlds +
    r''')|(?:\d{1,3}\.){3}\d{1,3}|localhost''';

// ignore: prefer_interpolation_to_compose_strings
const urlPattern = r'''(?:https?://''' +
    urlCharClass +
    r'''+|www\.''' +
    urlCharClass +
    r'''*|''' +
    bareHost +
    r''')''' +
    r'''(?::\d{1,5})?''' +
    urlCharClass +
    r'''*''';

// ignore: prefer_interpolation_to_compose_strings
const backtickUrlPattern = r'''`(''' + urlPattern + r''')`''';

/// 纯文本里的 URL（含反引号包裹的），让折叠预览与代码块也能识别
final RegExp linkUrlRegex = RegExp(urlPattern, caseSensitive: false);

/// 没有协议时补上 http://（裸域名 / IP / localhost）
String normalizeHref(String url) {
  final lower = url.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    return url;
  }
  return 'http://$url';
}

/// 把 raw 里的 URL 清理成可用的链接地址与显示文本
String cleanUrl(String raw) {
  var s = raw.trim();
  while (s.startsWith('`')) {
    s = s.substring(1);
  }
  while (s.endsWith('`')) {
    s = s.substring(0, s.length - 1);
  }
  s = s.replaceFirst(trailingPunct, '');
  return s;
}

Future<void> openLink(String? href) async {
  if (href == null || href.isEmpty) return;
  final uri = Uri.tryParse(href);
  if (uri == null || !uri.hasScheme) return;
  try {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {}
}

/// 把纯文本拆成可点击链接的 TextSpan 列表。
/// [recognizers] 由调用方持有并在 dispose 时释放。
List<InlineSpan> linkifyText(
  String text, {
  required TextStyle linkStyle,
  required List<TapGestureRecognizer> recognizers,
}) {
  final spans = <InlineSpan>[];
  var last = 0;
  for (final m in linkUrlRegex.allMatches(text)) {
    if (m.start > last) {
      spans.add(TextSpan(text: text.substring(last, m.start)));
    }
    final raw = m[0]!;
    final clean = cleanUrl(raw);
    final href = normalizeHref(clean);
    final r = TapGestureRecognizer()..onTap = () => openLink(href);
    recognizers.add(r);
    spans.add(TextSpan(
      text: clean,
      style: linkStyle,
      recognizer: r,
    ));
    last = m.end;
  }
  if (last < text.length) {
    spans.add(TextSpan(text: text.substring(last)));
  }
  return spans;
}

/// 把一段纯文本里的 URL 自动识别为可点击链接
class LinkifiedText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final int? maxLines;
  final TextStyle? linkStyle;
  const LinkifiedText({
    super.key,
    required this.text,
    required this.style,
    this.maxLines,
    this.linkStyle,
  });

  @override
  State<LinkifiedText> createState() => _LinkifiedTextState();
}

class _LinkifiedTextState extends State<LinkifiedText> {
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        style: widget.style,
        children: linkifyText(
          widget.text,
          linkStyle: widget.linkStyle ??
              const TextStyle(
                color: linkColor,
                decoration: TextDecoration.underline,
              ),
          recognizers: _recognizers,
        ),
      ),
      maxLines: widget.maxLines,
      overflow: widget.maxLines == null ? null : TextOverflow.ellipsis,
    );
  }
}
