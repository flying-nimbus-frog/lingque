/// 与 PROTOCOL.md 一致的协议类型。
library;

import 'dart:convert';
import 'dart:typed_data';

class Device {
  final String id;
  final String name;
  final bool online;
  final String status; // active | pending
  final String? version;
  final int lastSeen;

  const Device({
    required this.id,
    required this.name,
    required this.online,
    this.status = 'active',
    this.version,
    required this.lastSeen,
  });

  bool get isPending => status == 'pending';

  factory Device.fromJson(Map<String, dynamic> j) => Device(
        id: j['id'] as String,
        name: j['name'] as String,
        online: j['online'] as bool? ?? false,
        status: j['status'] as String? ?? 'active',
        version: j['version'] as String?,
        lastSeen: j['lastSeen'] as int? ?? 0,
      );
}

class CmdRequest {
  final String id;
  final String deviceId;
  final String method;
  final String path;
  final Map<String, dynamic>? body;

  const CmdRequest({
    required this.id,
    required this.deviceId,
    required this.method,
    required this.path,
    this.body,
  });

  Map<String, dynamic> toJson() => {
        'type': 'cmd',
        'id': id,
        'deviceID': deviceId,
        'cmd': {
          'method': method,
          'path': path,
          if (body != null) 'body': body,
        },
      };
}

class CmdResult {
  final String id;
  final bool ok;
  final dynamic data;
  final String? error;

  const CmdResult({required this.id, required this.ok, this.data, this.error});
}

// ---------- opencode 会话/消息类型（与 v1 实测一致） ----------

class Session {
  final String id;
  final String title;
  final String directory;
  final int updated;

  const Session({
    required this.id,
    required this.title,
    required this.directory,
    required this.updated,
  });

  factory Session.fromJson(Map<String, dynamic> j) => Session(
        id: j['id'] as String,
        title: j['title'] as String? ?? '',
        directory: j['directory'] as String? ?? '',
        updated: (j['time'] is Map ? j['time']['updated'] : null) as int? ?? 0,
      );
}

class Attachment {
  final String? id;
  final String name;
  final String mime;
  final int size;
  final String path;
  final String url;
  final String dataUrl;
  final String source;
  final Uint8List? bytes; // 仅本地乐观消息使用

  const Attachment({
    this.id,
    required this.name,
    required this.mime,
    this.size = 0,
    this.path = '',
    this.url = '',
    this.dataUrl = '',
    this.source = '',
    this.bytes,
  });

  bool get hasRelayId => id != null && id!.startsWith('att_');

  bool get isImage {
    final m = mime.toLowerCase();
    if (m.startsWith('image/')) return true;
    final lower = name.toLowerCase();
    return lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.heic') ||
        lower.endsWith('.bmp');
  }

  String get extension {
    final i = name.lastIndexOf('.');
    return i >= 0 && i < name.length - 1
        ? name.substring(i + 1).toLowerCase()
        : '';
  }

  Map<String, dynamic> toPromptJson() => {
        'type': 'attachment',
        if (id != null) 'id': id,
        'name': name,
        'mime': mime,
        'size': size,
      };
}

String _attachmentNameFrom(String pathOrUrl) {
  final clean = pathOrUrl.split('?').first;
  final seg = clean.split(RegExp(r'[/\\]')).where((e) => e.isNotEmpty).toList();
  return seg.isEmpty ? '附件' : seg.last;
}

String _attachmentMimeGuess(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.gif')) return 'image/gif';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.pdf')) return 'application/pdf';
  if (lower.endsWith('.txt') ||
      lower.endsWith('.md') ||
      lower.endsWith('.json')) {
    return 'text/plain';
  }
  if (lower.endsWith('.zip')) return 'application/zip';
  return 'application/octet-stream';
}

class Part {
  final String? id;
  final String type;
  final String? text;
  final String? tool;
  final String? messageID;
  final dynamic state;
  final dynamic input;
  final Attachment? attachment;

  const Part({
    this.id,
    required this.type,
    this.text,
    this.tool,
    this.messageID,
    this.state,
    this.input,
    this.attachment,
  });

  bool get isAttachment => type == 'attachment' || attachment != null;

  factory Part.fromJson(Map<String, dynamic> j) {
    final type = j['type'] as String? ?? 'text';
    Attachment? attachment;
    if (type == 'attachment' || type == 'file' || type == 'image') {
      final raw = j['attachment'] is Map
          ? (j['attachment'] as Map).cast<String, dynamic>()
          : j;
      var path =
          (raw['path'] ?? raw['filePath'] ?? raw['file_path'] ?? '').toString();
      var url = (raw['url'] ?? raw['uri'] ?? '').toString();
      var dataUrl = (raw['dataUrl'] ?? '').toString();
      if (dataUrl.isEmpty && url.startsWith('data:')) {
        dataUrl = url;
        url = '';
      }
      var name = (raw['name'] ?? raw['filename'] ?? raw['title'] ?? '')
          .toString()
          .trim();
      if (name.isEmpty) {
        final probe = path.isNotEmpty ? path : url;
        name = probe.isEmpty ? '附件' : _attachmentNameFrom(probe);
      }
      var mime = (raw['mime'] ?? raw['mimeType'] ?? raw['contentType'] ?? '')
          .toString()
          .trim();
      if (mime.isEmpty) mime = _attachmentMimeGuess(name);
      final rawId = (raw['id'] ?? j['id'] ?? '').toString();
      final size = (raw['size'] as num?)?.toInt() ?? 0;
      attachment = Attachment(
        id: rawId.startsWith('att_') ? rawId : null,
        name: name,
        mime: mime,
        size: size,
        path: path,
        url: url,
        dataUrl: dataUrl,
        source: (raw['source'] ?? '').toString(),
      );
    }
    return Part(
      id: j['id'] as String?,
      type: type,
      text: j['text'] as String?,
      tool: j['tool'] as String?,
      messageID: j['messageID'] as String?,
      state: j['state'],
      input: j['input'],
      attachment: attachment,
    );
  }

  bool get isTool => type == 'tool';

  String get toolStatus {
    final s = state;
    if (s is String) return s;
    if (s is Map && s['status'] is String) return s['status'] as String;
    return 'pending';
  }

  dynamic get toolInput {
    if (state is Map && state!['input'] != null) return state!['input'];
    return input;
  }
}

final _legacyAttachmentPattern = RegExp(
  r'\[附件:\s*(.+?)\s*\(([^,]+),\s*(\d+)\s*bytes\)\]\s*\n?本机路径:\s*([^\n]+)\n?',
);
final _jsonAttachmentPattern =
    RegExp(r'<<LQ_ATTACHMENT:(\{.*?\})>>', dotAll: true);

List<Part> _expandTextAttachments(Part part) {
  final text = part.text ?? '';
  if (text.isEmpty) return [part];
  final attachments = <Attachment>[];
  var cleaned = text;
  for (final m in _legacyAttachmentPattern.allMatches(text).toList()) {
    final path = m.group(4)!.trim();
    final idMatch = RegExp(r'/(att_[a-z0-9]+)_').firstMatch(path);
    attachments.add(Attachment(
      id: idMatch?.group(1),
      name: m.group(1)!.trim(),
      mime: m.group(2)!.trim(),
      size: int.tryParse(m.group(3)!) ?? 0,
      path: path,
      source: 'desktop',
    ));
  }
  cleaned = cleaned.replaceAll(_legacyAttachmentPattern, '');
  for (final m in _jsonAttachmentPattern.allMatches(text).toList()) {
    try {
      final j = jsonDecode(m.group(1)!) as Map<String, dynamic>;
      attachments.add(Attachment(
        id: (j['id'] ?? '').toString().startsWith('att_')
            ? j['id'].toString()
            : null,
        name: (j['name'] ?? '附件').toString(),
        mime: (j['mime'] ?? 'application/octet-stream').toString(),
        size: (j['size'] as num?)?.toInt() ?? 0,
        path: (j['path'] ?? '').toString(),
        source: 'desktop',
      ));
    } catch (_) {}
  }
  cleaned = cleaned.replaceAll(_jsonAttachmentPattern, '');
  if (attachments.isEmpty) return [part];
  cleaned = cleaned.trim();
  final out = <Part>[];
  if (cleaned.isNotEmpty) {
    out.add(Part(
      id: part.id,
      type: 'text',
      text: cleaned,
      tool: part.tool,
      messageID: part.messageID,
      state: part.state,
      input: part.input,
    ));
  }
  for (var i = 0; i < attachments.length; i++) {
    out.add(Part(
      id: '${part.id ?? 'p'}:att:$i',
      type: 'attachment',
      messageID: part.messageID,
      attachment: attachments[i],
    ));
  }
  return out;
}

class Message {
  final String id;
  final String role;
  final List<Part> parts;
  final int time; // 创建时间（毫秒时间戳），0 = 未知

  const Message({
    required this.id,
    required this.role,
    required this.parts,
    this.time = 0,
  });

  factory Message.fromJson(Map<String, dynamic> j) {
    final rawParts = (j['parts'] as List?) ?? const [];
    final info = j['info'];
    final tm = info is Map ? info['time'] : null;
    final parsed = <Part>[];
    for (final raw in rawParts) {
      final p = Part.fromJson(raw as Map<String, dynamic>);
      if (p.type == 'text') {
        parsed.addAll(_expandTextAttachments(p));
      } else {
        parsed.add(p);
      }
    }
    return Message(
      id: (info is Map ? info['id'] : null) as String? ?? '',
      role: (info is Map ? info['role'] : null) as String? ?? 'assistant',
      time: (tm is Map ? tm['created'] : null) as int? ?? 0,
      parts: parsed,
    );
  }
}

String formatOpencodeError(dynamic err) {
  if (err == null) return '执行出错';
  if (err is String) {
    final t = err.trim();
    return t.isEmpty ? '执行出错' : t;
  }
  if (err is Map) {
    for (final k in const [
      'message',
      'text',
      'error',
      'name',
      'type',
      'reason'
    ]) {
      final v = err[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    final data = err['data'];
    if (data is Map) {
      for (final k in const ['message', 'text', 'error', 'name', 'type']) {
        final v = data[k];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
    }
    final s = err.toString().trim();
    return s.length > 240
        ? '${s.substring(0, 240)}…'
        : (s.isEmpty ? '执行出错' : s);
  }
  final s = err.toString().trim();
  return s.isEmpty ? '执行出错' : s;
}

class PermissionAsk {
  final String permissionId;
  final String sessionId;
  final String tool;
  final dynamic input;
  final String? userText;

  const PermissionAsk({
    required this.permissionId,
    required this.sessionId,
    required this.tool,
    this.input,
    this.userText,
  });

  factory PermissionAsk.fromProps(Map<String, dynamic> p) => PermissionAsk(
        permissionId: (p['id'] ?? p['permissionID']) as String,
        sessionId: p['sessionID'] as String? ?? '',
        tool: (p['permission'] ?? p['tool'] ?? 'unknown') as String,
        input: p['metadata'] ?? p['patterns'] ?? p['input'],
        userText: p['userText'] as String?,
      );
}

// ---------- v2 question 结构化表单 ----------

class QuestionOption {
  final String value;
  final String label;
  final String? description;
  const QuestionOption({
    required this.value,
    required this.label,
    this.description,
  });

  factory QuestionOption.fromJson(Map<String, dynamic> j) => QuestionOption(
        value: (j['value'] ?? '') as String,
        label: (j['label'] ?? j['value'] ?? '') as String,
        description: j['description'] as String?,
      );
}

class QuestionCondition {
  final String key;
  final String op;
  final dynamic value;
  const QuestionCondition({required this.key, required this.op, this.value});

  factory QuestionCondition.fromJson(Map<String, dynamic> j) =>
      QuestionCondition(
        key: (j['key'] ?? '') as String,
        op: (j['op'] ?? 'eq') as String,
        value: j['value'],
      );

  bool matches(Map<String, dynamic> answers) {
    final actual = answers[key];
    final eq = actual == value || actual.toString() == value.toString();
    return op == 'neq' ? !eq : eq;
  }
}

class QuestionField {
  final String key;
  final String type;
  final String title;
  final String? description;
  final bool required;
  final bool hidden;
  final bool custom;
  final List<QuestionOption> options;
  final List<QuestionCondition> when;
  final dynamic defaultValue;
  final String? placeholder;
  final String? url;

  const QuestionField({
    required this.key,
    required this.type,
    required this.title,
    this.description,
    this.required = false,
    this.hidden = false,
    this.custom = false,
    this.options = const [],
    this.when = const [],
    this.defaultValue,
    this.placeholder,
    this.url,
  });

  bool isVisible(Map<String, dynamic> answers) {
    if (hidden) return false;
    if (when.isEmpty) return true;
    return when.every((c) => c.matches(answers));
  }

  factory QuestionField.fromJson(Map<String, dynamic> j) {
    final rawOpts = j['options'] as List? ?? const [];
    final rawWhen = j['when'] as List? ?? const [];
    return QuestionField(
      key: (j['key'] ?? '') as String,
      type: (j['type'] ?? 'string') as String,
      title: (j['title'] ?? j['key'] ?? '') as String,
      description: j['description'] as String?,
      required: j['required'] == true,
      hidden: j['hidden'] == true,
      custom: j['custom'] == true,
      options: rawOpts
          .whereType<Map>()
          .map((o) => QuestionOption.fromJson(o.cast<String, dynamic>()))
          .toList(),
      when: rawWhen
          .whereType<Map>()
          .map((w) => QuestionCondition.fromJson(w.cast<String, dynamic>()))
          .toList(),
      defaultValue: j['default'],
      placeholder: j['placeholder'] as String?,
      url: j['url'] as String?,
    );
  }
}

class QuestionAsk {
  final String id;
  final String sessionId;
  final String title;
  final List<QuestionField> fields;
  final Map<String, dynamic> metadata;

  const QuestionAsk({
    required this.id,
    required this.sessionId,
    required this.title,
    required this.fields,
    this.metadata = const {},
  });

  /// 兼容新事件 `question.asked`（fields 在顶层）与旧事件 permission=question（fields 在 metadata）。
  factory QuestionAsk.fromProps(Map<String, dynamic> p) {
    final meta = (p['metadata'] as Map?)?.cast<String, dynamic>() ?? const {};
    final rawFields =
        p['fields'] ?? meta['fields'] ?? p['patterns'] ?? const [];
    final fields = (rawFields is List ? rawFields : const [])
        .whereType<Map>()
        .map((f) => QuestionField.fromJson(f.cast<String, dynamic>()))
        .toList();
    final rawTitle =
        ((p['title'] ?? meta['question'] ?? p['userText'] ?? '') as String)
            .trim();
    final title = rawTitle.isEmpty || rawTitle.toLowerCase() == 'questions'
        ? '需要你回答问题'
        : rawTitle;
    return QuestionAsk(
      id: (p['id'] ?? p['permissionID'] ?? '') as String,
      sessionId: (p['sessionID'] ?? '') as String,
      title: title,
      fields: fields,
      metadata: meta,
    );
  }
}
