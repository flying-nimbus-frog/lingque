import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/attachments.dart';
import '../api/protocol.dart';
import '../api/prompt_actions.dart';
import '../api/relay.dart';
import '../api/session_preview.dart';
import '../state/pending_center.dart';
import '../state/task_center.dart';
import '../store/voice_input_prefs.dart';
import '../theme/lingque_theme.dart';
import '../widgets/ai_consent.dart';
import '../widgets/app_states.dart';
import '../widgets/attachment_view.dart';
import '../widgets/message_bubble.dart';
import '../widgets/prompt_sheet.dart';
import '../widgets/turn_summary.dart' show fmtTime;
import '../widgets/voice_input_button.dart';
import 'devices_screen.dart';
import 'files_screen.dart';
import 'history_screen.dart';
import 'me_screen.dart';
import 'task_detail_screen.dart';

/// 会话 Tab 默认首页：多任务驾驶舱。
/// 顶部横向任务条并列所有运行任务，中间为选中任务工作区，底部输入区常驻。
class WorkbenchScreen extends StatefulWidget {
  final RelayApp app;
  const WorkbenchScreen({super.key, required this.app});

  @override
  State<WorkbenchScreen> createState() => _WorkbenchScreenState();
}

class _WorkbenchScreenState extends State<WorkbenchScreen>
    with WidgetsBindingObserver {
  Device? _device;
  List<Session> _sessions = [];
  final Map<String, String> _sessionStatus = {}; // busy / error，缺省 idle
  final Set<String> _errorSessions = {};
  final Map<String, String> _actionBySession = {};
  final Map<String, SessionPreview> _previews = {};
  final Map<String, List<Map<String, dynamic>>> _queuedBySession = {};
  final Set<String> _unreadDone = {};
  String? _loadedDeviceId;
  Session? _target;
  bool _newTaskMode = false;

  final _pending = PendingCenter();

  String _agentDir = '';
  String _serverDir = '';
  String _selectedModel = '';
  String _variant = '';
  List<Map<String, dynamic>> _models = [];
  List<String> _variantKeys = [];
  List<String> _variantLabels = [];

  final _input = TextEditingController();
  final _chatScroll = ScrollController();
  final List<_DraftAttachment> _drafts = [];
  int _draftSeq = 0;
  final _topBarKey = GlobalKey();
  final _bodyStackKey = GlobalKey();
  final _panelTick = ValueNotifier<int>(0);
  _TopPanel _openPanel = _TopPanel.none;
  double _panelTop = 54;

  List<Message> _messages = [];
  String? _messagesForSession;
  bool _messagesLoading = false;
  String? _messagesError;
  int _msgSeq = 0;
  int _localSeq = 0;
  int _errorSeq = 0;

  bool _loading = true;
  bool _sending = false;
  String? _error;
  String? _toastMessage;
  String? _toastActionLabel;
  VoidCallback? _toastAction;
  _ToastTone _toastTone = _ToastTone.info;
  Timer? _toastTimer;
  Timer? _reloadTimer;
  StreamSubscription<dynamic>? _sub;
  StreamSubscription<dynamic>? _recSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sub = widget.app.events.listen(_onEvent);
    _recSub = widget.app.reconnected.stream.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _reloadTimer?.cancel();
    _toastTimer?.cancel();
    _sub?.cancel();
    _recSub?.cancel();
    _input.dispose();
    _chatScroll.dispose();
    _panelTick.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Device? get _liveDevice {
    final id = _device?.id;
    if (id == null) return null;
    for (final d in widget.app.devices) {
      if (d.id == id) return d;
    }
    return _device;
  }

  void _pickDevice() {
    final devices = widget.app.devices;
    final online = devices.where((d) => d.online).toList();
    final next = online.isNotEmpty
        ? online.first
        : (devices.isNotEmpty ? devices.first : null);
    if (next?.id != _device?.id) {
      _device = next;
      _target = null;
      _sessions = [];
      _previews.clear();
      _sessionStatus.clear();
      _actionBySession.clear();
      _queuedBySession.clear();
      _errorSessions.clear();
      _openPanel = _TopPanel.none;
      _newTaskMode = false;
      _messages = [];
      _messagesForSession = null;
      _messagesLoading = false;
      _messagesError = null;
      _msgSeq++;
    }
  }

  bool _isBusy(String sid) => _sessionStatus[sid] == 'busy';

  List<Session> get _runningSessions =>
      _sessions.where((s) => _isBusy(s.id)).toList()
        ..sort((a, b) => b.updated.compareTo(a.updated));

  int get _pendingCount => _pending.count;

  String _displayTitle(Session s) => sessionDisplayTitle(s, _previews[s.id]);

  String _displayTitleForSession(String sid) {
    final s = _sessions.where((e) => e.id == sid).firstOrNull;
    return s == null ? '未知任务' : _displayTitle(s);
  }

  String _messageText(Message m) => m.parts
      .where((p) => p.type == 'text')
      .map((p) => p.text ?? '')
      .join()
      .trim();

  Future<void> _syncMessagesFor(Session? session, {bool force = false}) async {
    final sid = session?.id;
    if (sid == null) {
      _msgSeq++;
      if (mounted &&
          (_messages.isNotEmpty ||
              _messagesForSession != null ||
              _messagesLoading)) {
        setState(() {
          _messages = [];
          _messagesForSession = null;
          _messagesLoading = false;
          _messagesError = null;
        });
      }
      return;
    }
    if (!force && _messagesForSession == sid) return;
    final device = _liveDevice;
    if (device == null) return;
    final seq = ++_msgSeq;
    final switching = _messagesForSession != sid;
    if (mounted) {
      setState(() {
        _messagesForSession = sid;
        if (switching) {
          _messages = [];
          _messagesLoading = true;
        }
        _messagesError = null;
      });
    }
    try {
      final r = await widget.app
          .cmd(device.id, 'GET', '/session/$sid/message?limit=100');
      if (!r.ok) throw ApiError(r.error ?? '加载消息失败');
      final msgs = (r.data as List?)
              ?.whereType<Map>()
              .map((e) => Message.fromJson(e.cast<String, dynamic>()))
              .toList() ??
          [];
      // 保留尚未被服务端回显的本地乐观消息（含本地附件）
      for (final lm in _messages.where((m) => m.id.startsWith('local_'))) {
        final text = _messageText(lm);
        final localAtts = lm.parts
            .where((p) => p.isAttachment && p.attachment != null)
            .map((p) => p.attachment!)
            .toList();
        final idx = msgs.lastIndexWhere((m) =>
            m.role == 'user' &&
            _messageText(m) == text &&
            (text.isNotEmpty || localAtts.isNotEmpty));
        if (idx >= 0) {
          if (localAtts.isNotEmpty &&
              !msgs[idx].parts.any((p) => p.isAttachment)) {
            final server = msgs[idx];
            msgs[idx] = Message(
              id: server.id,
              role: server.role,
              parts: [
                ...server.parts,
                for (var i = 0; i < localAtts.length; i++)
                  Part(
                    id: '${server.id}_att_$i',
                    type: 'attachment',
                    attachment: localAtts[i],
                  ),
              ],
              time: server.time,
            );
          }
        } else {
          msgs.add(lm);
        }
      }
      if (!mounted || seq != _msgSeq || _target?.id != sid) return;
      setState(() {
        _messages = msgs;
        _messagesLoading = false;
        _messagesError = null;
      });
      _scrollChatToBottom();
    } catch (e) {
      if (mounted && seq == _msgSeq && _target?.id == sid) {
        setState(() {
          _messagesLoading = false;
          _messagesError = '$e';
        });
      }
    }
  }

  void _scrollChatToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_chatScroll.hasClients) return;
      _chatScroll.animateTo(0,
          duration: const Duration(milliseconds: 120), curve: Curves.easeOut);
    });
  }

  void _applyPart(Part part) {
    final mid = (part.messageID?.isNotEmpty ?? false) ? part.messageID : null;
    final i = _messages.indexWhere((m) => m.id == mid);
    if (i < 0) {
      _messages = [
        ..._messages,
        Message(id: mid ?? '', role: _lastRole(), parts: [part]),
      ];
      return;
    }
    final parts = List<Part>.from(_messages[i].parts);
    final idx = parts.indexWhere((p) => p.id == part.id);
    if (idx >= 0) {
      parts[idx] = part;
    } else {
      parts.add(part);
    }
    _messages[i] = Message(
        id: _messages[i].id,
        role: _messages[i].role,
        parts: parts,
        time: _messages[i].time);
  }

  void _applyDelta(String mid, String pid, String delta) {
    final i = _messages.indexWhere((m) => m.id == mid);
    if (i < 0) {
      _messages = [
        ..._messages,
        Message(
            id: mid,
            role: _lastRole(),
            parts: [Part(id: pid, type: 'text', text: delta)]),
      ];
      return;
    }
    final parts = List<Part>.from(_messages[i].parts);
    final pi = parts.indexWhere((p) => p.id == pid);
    if (pi >= 0) {
      final p = parts[pi];
      parts[pi] = Part(
        id: p.id,
        type: p.type,
        text: (p.text ?? '') + delta,
        tool: p.tool,
        messageID: p.messageID,
        state: p.state,
        input: p.input,
      );
    } else {
      parts.add(Part(id: pid, type: 'text', text: delta));
    }
    _messages[i] = Message(
        id: _messages[i].id,
        role: _messages[i].role,
        parts: parts,
        time: _messages[i].time);
  }

  void _onMessageMeta(Map<String, dynamic> props) {
    final info = props['info'];
    if (info is Map && info['id'] is String) {
      final id = info['id'] as String;
      final role = info['role'] as String? ?? 'assistant';
      final i = _messages.indexWhere((m) => m.id == id);
      if (i >= 0) {
        final m = _messages[i];
        _messages[i] =
            Message(id: id, role: role, parts: m.parts, time: m.time);
      } else {
        _messages = [
          ..._messages,
          Message(id: id, role: role, parts: const [])
        ];
      }
    }
  }

  String _lastRole() {
    if (_messages.isEmpty) return 'assistant';
    return _messages.last.role == 'user' ? 'assistant' : 'user';
  }

  List<Message> get _visibleChatMessages {
    final serverUserTexts = _messages
        .where((m) => !m.id.startsWith('local_') && m.role == 'user')
        .map(_messageText)
        .where((t) => t.isNotEmpty)
        .toSet();
    final source = <Message>[];
    for (final m in _messages) {
      if (m.role == 'user' &&
          m.id.startsWith('local_') &&
          serverUserTexts.contains(_messageText(m))) {
        continue;
      }
      source.add(m);
    }
    final out = <Message>[];
    final pendingTexts = <String>[];
    final pendingAtts = <Attachment>[];
    var pendingId = '';
    var pendingTime = 0;

    void flushAssistant() {
      if (pendingTexts.isEmpty && pendingAtts.isEmpty) return;
      final parts = <Part>[];
      if (pendingTexts.isNotEmpty) {
        parts.add(Part(
          id: pendingId,
          type: 'text',
          text: pendingTexts.join('\n\n'),
        ));
      }
      for (var i = 0; i < pendingAtts.length; i++) {
        parts.add(Part(
          id: '${pendingId}_att_$i',
          type: 'attachment',
          attachment: pendingAtts[i],
        ));
      }
      out.add(Message(
        id: pendingId,
        role: 'assistant',
        parts: parts,
        time: pendingTime,
      ));
      pendingTexts.clear();
      pendingAtts.clear();
      pendingId = '';
      pendingTime = 0;
    }

    for (final m in source) {
      if (m.role == 'user') {
        flushAssistant();
        final parts = <Part>[];
        final text = m.parts
            .where((p) => p.type == 'text' && (p.text ?? '').trim().isNotEmpty)
            .map((p) => p.text!)
            .join('\n');
        if (text.trim().isNotEmpty) {
          parts.add(Part(id: '${m.id}_t', type: 'text', text: text));
        }
        for (final p in m.parts.where((p) => p.isAttachment)) {
          parts.add(p);
        }
        if (parts.isNotEmpty) {
          out.add(Message(
            id: m.id,
            role: 'user',
            parts: parts,
            time: m.time,
          ));
        }
      } else {
        final errors = m.parts
            .where((p) => p.type == 'error' && (p.text ?? '').trim().isNotEmpty)
            .map((p) => p.text!.trim())
            .toList();
        if (errors.isNotEmpty) {
          flushAssistant();
          out.add(Message(
            id: m.id,
            role: 'assistant',
            parts: [
              Part(id: '${m.id}_error', type: 'error', text: errors.join('\n'))
            ],
            time: m.time,
          ));
          continue;
        }
        final text = m.parts
            .where((p) => p.type == 'text' && (p.text ?? '').trim().isNotEmpty)
            .map((p) => p.text!.trim())
            .join('\n')
            .trim();
        final atts = m.parts
            .where((p) => p.isAttachment && p.attachment != null)
            .map((p) => p.attachment!)
            .toList();
        if (text.isEmpty && atts.isEmpty) continue;
        if (text.isNotEmpty) pendingTexts.add(text);
        pendingAtts.addAll(atts);
        pendingId = m.id;
        if (m.time > 0) pendingTime = m.time;
      }
    }
    flushAssistant();
    return out;
  }

  bool _showTypingFor(String sid) {
    if (!_isBusy(sid)) return false;
    var lastUser = -1;
    for (var i = _messages.length - 1; i >= 0; i--) {
      if (_messages[i].role == 'user') {
        lastUser = i;
        break;
      }
    }
    for (var i = lastUser + 1; i < _messages.length; i++) {
      final m = _messages[i];
      if (m.role == 'assistant' && _messageText(m).isNotEmpty) return false;
    }
    return true;
  }

  Future<void> _load({bool forceMessages = false}) async {
    try {
      await widget.app.fetchDevices();
    } catch (_) {}
    _pickDevice();
    final device = _liveDevice;
    if (device == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
        });
      }
      return;
    }
    if (!widget.app.wsAlive.value) {
      try {
        await widget.app.connect();
      } catch (_) {}
    }
    if (_loadedDeviceId != device.id) {
      _loadedDeviceId = device.id;
      _target = null;
      _messages = [];
      _messagesForSession = null;
      _msgSeq++;
    }
    try {
      final rs = await widget.app.cmd(device.id, 'GET', '/agent/status');
      if (rs.ok && rs.data is Map) {
        final d = rs.data as Map<String, dynamic>;
        _serverDir = d['dir'] as String? ?? '';
        if (_agentDir.isEmpty) _agentDir = _serverDir;
      }
      final rm = await widget.app.cmd(device.id, 'GET', '/agent/models');
      if (rm.ok && rm.data is List) {
        _models = (rm.data as List).cast<Map<String, dynamic>>();
        _syncVariants();
      }
      final rl = await widget.app.cmd(device.id, 'GET', '/session');
      List<Session> sessions = [];
      if (rl.ok && rl.data is List) {
        sessions = (rl.data as List)
            .map((e) => Session.fromJson(e as Map<String, dynamic>))
            .toList()
          ..sort((a, b) => b.updated.compareTo(a.updated));
      }
      final rstat = await widget.app.cmd(device.id, 'GET', '/session/status');
      final status = <String, String>{};
      if (rstat.ok && rstat.data is Map) {
        (rstat.data as Map).forEach((k, v) {
          final t = v is Map ? v['type'] : v;
          if (t == 'busy') {
            status[k.toString()] = 'busy';
          } else if (t == 'error') {
            status[k.toString()] = 'error';
          }
        });
      }
      _errorSessions.removeWhere((sid) => status[sid] == 'busy');
      for (final sid in _errorSessions) {
        status.putIfAbsent(sid, () => 'error');
      }
      status.forEach((sid, st) {
        if (st == 'error') _errorSessions.add(sid);
      });
      final questions =
          await PromptActions.fetchPendingQuestions(widget.app, device.id);
      final permissions =
          await PromptActions.fetchPendingPermissions(widget.app, device.id);

      Session? target;
      if (_newTaskMode) {
        target = null;
      } else {
        if (_target != null) {
          for (final s in sessions) {
            if (s.id == _target!.id) target = s;
          }
        }
        target ??= sessions.where((s) => status[s.id] == 'busy').firstOrNull;
      }

      final previews = await loadSessionPreviews(
        widget.app,
        device.id,
        sessions,
        limit: 4,
        extraIds: {
          if (target != null) target.id,
          ...sessions.where((s) => status[s.id] == 'busy').map((s) => s.id),
        },
      );

      if (!mounted) return;
      setState(() {
        _sessions = sessions;
        _sessionStatus
          ..clear()
          ..addAll(status);
        _target = target;
        _previews.addAll(previews);
        _pending.replaceAll(questions: questions, permissions: permissions);
        _loading = false;
        _error = null;
      });
      unawaited(_syncMessagesFor(_target, force: forceMessages));
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$e';
        });
      }
    }
  }

  String _variantCn(String k) {
    switch (k) {
      case 'off':
      case 'none':
        return '关';
      case 'low':
        return '低';
      case 'high':
        return '高';
      case 'max':
        return '最高';
      default:
        return k;
    }
  }

  void _syncVariants() {
    _variantKeys = [];
    _variantLabels = [];
    if (_selectedModel.isNotEmpty) {
      for (final m in _models) {
        if ('${m['providerID']}/${m['modelID']}' == _selectedModel) {
          final vs = m['variants'];
          if (vs is Map) {
            for (final k in vs.keys.cast<String>()) {
              _variantKeys.add(k);
              _variantLabels.add(_variantCn(k));
            }
          }
          break;
        }
      }
    }
    if (_variant.isNotEmpty && !_variantKeys.contains(_variant)) {
      _variant = '';
    }
  }

  void _showToast(
    String message, {
    _ToastTone tone = _ToastTone.info,
    String? actionLabel,
    VoidCallback? onAction,
    Duration duration = const Duration(seconds: 4),
  }) {
    if (!mounted) return;
    _toastTimer?.cancel();
    setState(() {
      _toastMessage = message;
      _toastTone = tone;
      _toastActionLabel = actionLabel;
      _toastAction = onAction;
    });
    _toastTimer = Timer(duration, _hideToast);
  }

  void _hideToast() {
    _toastTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _toastMessage = null;
      _toastActionLabel = null;
      _toastAction = null;
    });
  }

  void _scheduleReload([int ms = 500, bool forceMessages = false]) {
    _reloadTimer?.cancel();
    _reloadTimer = Timer(Duration(milliseconds: ms), () {
      if (mounted) _load(forceMessages: forceMessages);
    });
  }

  void _completeSession(String sid) {
    if (_sessionStatus[sid] != 'busy') return;
    final wasSelected = _target?.id == sid;
    setState(() {
      _sessionStatus.remove(sid);
      _errorSessions.remove(sid);
      _actionBySession.remove(sid);
      _unreadDone.add(sid);
    });
    // 当前会话完成时保持对话不变，只停止“生成中”状态，不弹顶部提示、不清空消息；
    // 稍后强制刷新一次消息，补拿最终回复内容。
    _scheduleReload(300, wasSelected);
    _flushQueue(sid);
  }

  Future<void> _flushQueue(String sid) async {
    final list = _queuedBySession[sid];
    if (list == null || list.isEmpty) return;
    final device = _liveDevice;
    if (device == null) return;
    await Future.delayed(const Duration(milliseconds: 250));
    if (!mounted) return;
    final body = list.first;
    final r = await widget.app
        .cmd(device.id, 'POST', '/session/$sid/prompt_async', body);
    if (!mounted) return;
    if (r.ok) {
      setState(() {
        list.removeAt(0);
        if (list.isEmpty) _queuedBySession.remove(sid);
        _sessionStatus[sid] = 'busy';
        _actionBySession[sid] = '已发送排队的指令，等待响应…';
      });
      _showToast('已发送排队的指令');
      _scheduleReload(400);
    } else {
      _showToast('排队指令发送失败: ${r.error}', tone: _ToastTone.error);
    }
  }

  void _onEvent(Map<String, dynamic> ev) {
    final props = (ev['properties'] as Map?)?.cast<String, dynamic>() ?? {};
    final sid = props['sessionID'] as String? ?? '';
    switch (ev['type']) {
      case 'device.list':
      case 'device.online':
        _pickDevice();
        _scheduleReload(100);
        break;
      case 'session.status':
        final st = props['status'];
        final t = st is Map ? st['type'] : null;
        if (sid.isEmpty) break;
        if (t == 'busy') {
          setState(() {
            _sessionStatus[sid] = 'busy';
            _errorSessions.remove(sid);
            _messages = _messages
                .where((m) => !m.id.startsWith('error_local_'))
                .toList();
            _actionBySession.putIfAbsent(sid, () => '正在处理…');
          });
          if (!_sessions.any((s) => s.id == sid)) _scheduleReload(300);
        } else if (t == 'idle') {
          _completeSession(sid);
        }
        break;
      case 'session.idle':
        if (sid.isNotEmpty) _completeSession(sid);
        break;
      case 'session.error':
        if (sid.isNotEmpty) {
          final wasBusy = _sessionStatus[sid] == 'busy';
          final errText = formatOpencodeError(props['error']);
          setState(() {
            _sessionStatus[sid] = 'error';
            _errorSessions.add(sid);
            _actionBySession.remove(sid);
            if (wasBusy) _unreadDone.add(sid);
            if (sid == _messagesForSession || _target?.id == sid) {
              _messages = [
                ..._messages.where((m) => !m.id.startsWith('error_local_')),
                Message(
                  id: 'error_local_${_errorSeq++}',
                  role: 'assistant',
                  parts: [
                    Part(
                      id: 'error_local_p',
                      type: 'error',
                      text: errText,
                    )
                  ],
                  time: DateTime.now().millisecondsSinceEpoch,
                ),
              ];
            }
          });
          if (sid == _messagesForSession) _scrollChatToBottom();
          _scheduleReload(300);
        }
        break;
      case 'message.created':
      case 'message.updated':
        if (sid.isNotEmpty && sid == _messagesForSession) {
          setState(() => _onMessageMeta(props));
        }
        break;
      case 'message.part.updated':
        final part = props['part'];
        if (part is Map && sid.isNotEmpty) {
          final p = Part.fromJson(part.cast<String, dynamic>());
          setState(() {
            _sessionStatus[sid] = 'busy';
            _errorSessions.remove(sid);
            _messages = _messages
                .where((m) => !m.id.startsWith('error_local_'))
                .toList();
            _actionBySession[sid] = _describePart(p);
            if (sid == _messagesForSession) _applyPart(p);
          });
          if (sid == _messagesForSession) _scrollChatToBottom();
          if (!_sessions.any((s) => s.id == sid)) _scheduleReload(300);
        }
        break;
      case 'message.part.delta':
        if (sid.isNotEmpty) {
          final delta = props['delta'];
          final pid = props['partID'];
          final mid = props['messageID'];
          if (delta is String && delta.isNotEmpty) {
            setState(() {
              _sessionStatus[sid] = 'busy';
              _errorSessions.remove(sid);
              _actionBySession[sid] = _actionBySession[sid] ?? '正在生成回复…';
              if (sid == _messagesForSession &&
                  pid is String &&
                  mid is String) {
                _applyDelta(mid, pid, delta);
              }
            });
            if (sid == _messagesForSession) _scrollChatToBottom();
            if (!_sessions.any((s) => s.id == sid)) _scheduleReload(300);
          }
        }
        break;
      case 'question.asked':
        final q = QuestionAsk.fromProps(props);
        if (q.id.isNotEmpty) {
          setState(() => _pending.addQuestion(q));
        }
        break;
      case 'question.replied':
        final id = (props['id'] ?? '').toString();
        if (id.isNotEmpty) setState(() => _pending.removeQuestion(id));
        _scheduleReload();
        break;
      case 'permission.replied':
        final id = (props['id'] ?? '').toString();
        if (id.isNotEmpty) setState(() => _pending.removePermission(id));
        _scheduleReload();
        break;
      case 'permission.asked':
      case 'permission.ask':
        if (PromptActions.isLegacyQuestionPermission(props)) {
          final q = QuestionAsk.fromProps(props);
          if (q.id.isNotEmpty) setState(() => _pending.addQuestion(q));
        } else {
          final p = PermissionAsk.fromProps(props);
          if (p.permissionId.isNotEmpty) {
            setState(() => _pending.addPermission(p));
          }
        }
        break;
      default:
        break;
    }
  }

  String _describePart(Part p) {
    if (p.type == 'reasoning') return '思考中…';
    if (p.type == 'text') return '正在生成回复…';
    if (p.type == 'tool') {
      final input = p.input;
      String detail = '';
      if (input is Map) {
        for (final k in const ['path', 'filePath', 'command', 'query', 'url']) {
          final v = input[k];
          if (v is String && v.isNotEmpty) {
            detail = v.length > 36 ? '${v.substring(0, 36)}…' : v;
            break;
          }
        }
      }
      final name = p.tool ?? 'tool';
      return detail.isEmpty ? '调用工具 $name' : '$name · $detail';
    }
    return '正在处理…';
  }

  // ---------- 顶部操作 ----------

  Future<void> _pickModel() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ModelPickerSheet(
        models: _models,
        selected: _selectedModel,
      ),
    );
    if (picked != null && picked.isNotEmpty && mounted) {
      setState(() {
        _selectedModel = picked;
        _syncVariants();
      });
    }
  }

  Future<void> _openDirPicker() async {
    final device = _liveDevice;
    if (device == null) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _DirPickerSheet(
        app: widget.app,
        device: device,
        startPath: _agentDir,
      ),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final r =
        await widget.app.cmd(device.id, 'POST', '/agent/dir', {'dir': picked});
    if (!mounted) return;
    if (r.ok) {
      setState(() {
        _agentDir = picked;
        _serverDir = picked;
      });
      _showToast('工作目录已切换: $picked', tone: _ToastTone.success);
    } else {
      _showToast('切换失败: ${r.error}', tone: _ToastTone.error);
    }
  }

  Future<void> _openContextSheet() async {
    final target = _target;
    final isNew = target == null || _newTaskMode;
    final pendingIds = _sessions
        .where((s) => _pending.hasPendingForSession(s.id))
        .map((s) => s.id)
        .toSet();
    final result = await showModalBottomSheet<_ContextSheetResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ContextSheet(
        sessions: _sessions,
        previews: _previews,
        status: _sessionStatus,
        pendingIds: pendingIds,
        selectedId: isNew ? null : target.id,
        newTaskMode: isNew,
        directory: !isNew && target.directory.isNotEmpty
            ? target.directory
            : _agentDir,
        canChangeDirectory: isNew,
      ),
    );
    if (!mounted || result == null) return;
    switch (result.kind) {
      case _ContextSheetKind.newTask:
        _startNewTask();
        break;
      case _ContextSheetKind.changeDir:
        await _openDirPicker();
        break;
      case _ContextSheetKind.select:
        final s = result.session;
        if (s != null) _openTaskConversation(s);
        break;
    }
  }

  void _openTaskConversation(Session s) {
    _closePanel();
    setState(() {
      _target = s;
      _newTaskMode = false;
      _messages = [];
      _messagesForSession = null;
      _messagesLoading = false;
      _messagesError = null;
      if (s.directory.isNotEmpty) _agentDir = s.directory;
    });
    unawaited(_syncMessagesFor(s, force: true));
  }

  void _startNewTask() {
    _closePanel();
    setState(() {
      _target = null;
      _newTaskMode = true;
    });
    unawaited(_syncMessagesFor(null));
  }

  Future<void> _openHistory() async {
    final device = _liveDevice;
    if (device == null) return;
    if (_unreadDone.isNotEmpty) setState(() => _unreadDone.clear());
    final picked = await Navigator.of(context).push<Session>(MaterialPageRoute(
      builder: (_) => HistoryScreen(app: widget.app, device: device),
    ));
    if (!mounted) return;
    if (picked != null) {
      _openTaskConversation(picked);
    } else {
      _scheduleReload(120);
    }
  }

  Future<void> _openDetail(Session s) async {
    final device = _liveDevice;
    if (device == null) return;
    final picked = await Navigator.of(context).push<Session>(MaterialPageRoute(
      builder: (_) => TaskDetailScreen(
        app: widget.app,
        device: device,
        session: s,
        title: _displayTitle(s),
      ),
    ));
    if (!mounted) return;
    if (picked != null) {
      _openTaskConversation(picked);
    } else {
      _scheduleReload(150);
    }
  }

  Future<void> _stopTask(Session s) async {
    final device = _liveDevice;
    if (device == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('停止当前任务？'),
        content: Text('将中止会话「${_displayTitle(s)}」正在执行的任务。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('继续运行')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: LqColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('停止任务'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final r = await widget.app.cmd(device.id, 'POST', '/session/${s.id}/abort');
    if (!mounted) return;
    if (r.ok) {
      setState(() {
        _sessionStatus.remove(s.id);
        _actionBySession.remove(s.id);
      });
      _scheduleReload(200);
    } else {
      _showToast('停止失败: ${r.error}', tone: _ToastTone.error);
    }
  }

  // ---------- 附件 ----------

  String _mimeFromName(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.heic')) return 'image/heic';
    if (lower.endsWith('.pdf')) return 'application/pdf';
    if (lower.endsWith('.txt') ||
        lower.endsWith('.md') ||
        lower.endsWith('.json') ||
        lower.endsWith('.log') ||
        lower.endsWith('.csv')) {
      return 'text/plain';
    }
    if (lower.endsWith('.zip')) return 'application/zip';
    return 'application/octet-stream';
  }

  Future<void> _pickAttachmentSource() async {
    if (_drafts.length >= 5) {
      _showToast('最多添加 5 个附件');
      return;
    }
    final source = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        top: false,
        child: Container(
          decoration: const BoxDecoration(
            color: LqColors.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
            border: Border(
              top: BorderSide(color: LqColors.line),
              left: BorderSide(color: LqColors.line),
              right: BorderSide(color: LqColors.line),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Row(
                  children: [
                    const Text('添加附件',
                        style: TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(Icons.close,
                          size: 17, color: LqColors.dim),
                    ),
                  ],
                ),
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.image_outlined,
                    size: 20, color: LqColors.accent),
                title: const Text('照片 / 图片', style: TextStyle(fontSize: 13.5)),
                subtitle: const Text('从相册选择图片',
                    style: TextStyle(fontSize: 11, color: LqColors.dim2)),
                onTap: () => Navigator.pop(ctx, 'image'),
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.attach_file,
                    size: 20, color: LqColors.accent),
                title: const Text('文件', style: TextStyle(fontSize: 13.5)),
                subtitle: const Text('PDF / 文档 / 文本等',
                    style: TextStyle(fontSize: 11, color: LqColors.dim2)),
                onTap: () => Navigator.pop(ctx, 'file'),
              ),
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
    if (source == null || !mounted) return;
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        type: source == 'image' ? FileType.image : FileType.any,
        allowMultiple: true,
        withData: true,
      );
    } catch (e) {
      if (mounted) _showToast('选择附件失败: $e', tone: _ToastTone.error);
      return;
    }
    if (result == null || !mounted) return;
    for (final f in result.files) {
      if (_drafts.length >= 5) {
        _showToast('最多添加 5 个附件');
        break;
      }
      if (f.size > AttachmentApi.maxBytes) {
        _showToast('「${f.name}」超过 20MB 限制', tone: _ToastTone.error);
        continue;
      }
      Uint8List? bytes = f.bytes;
      if (bytes == null && f.path != null) {
        try {
          bytes = await File(f.path!).readAsBytes();
        } catch (_) {}
      }
      if (bytes == null || bytes.isEmpty) {
        _showToast('读取「${f.name}」失败', tone: _ToastTone.error);
        continue;
      }
      final draft = _DraftAttachment(
        localId: 'd_${_draftSeq++}',
        name: f.name,
        mime:
            f.extension == null ? _mimeFromName(f.name) : _mimeFromName(f.name),
        bytes: bytes,
      );
      setState(() => _drafts.add(draft));
      unawaited(_uploadDraft(draft));
    }
  }

  Future<void> _uploadDraft(_DraftAttachment d) async {
    setState(() {
      d.uploading = true;
      d.error = null;
    });
    try {
      final att = await AttachmentApi.upload(
        relayUrl: widget.app.relayUrl,
        token: widget.app.token,
        name: d.name,
        mime: d.mime,
        bytes: d.bytes,
      );
      if (!mounted || !_drafts.contains(d)) return;
      setState(() {
        d.uploaded = att;
        d.uploading = false;
        d.error = null;
      });
    } catch (e) {
      if (!mounted || !_drafts.contains(d)) return;
      setState(() {
        d.uploading = false;
        d.error = '$e';
      });
    }
  }

  void _removeDraft(_DraftAttachment d) {
    setState(() => _drafts.remove(d));
  }

  Widget _buildDraftsTray() {
    return SizedBox(
      height: 42,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(bottom: 6),
        itemCount: _drafts.length,
        separatorBuilder: (_, __) => const SizedBox(width: 6),
        itemBuilder: (_, i) {
          final d = _drafts[i];
          final isImage = d.mime.startsWith('image/');
          return Container(
            constraints: const BoxConstraints(maxWidth: 170),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: LqColors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: d.error != null ? LqColors.danger : LqColors.line,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isImage)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Image.memory(
                      d.bytes,
                      width: 26,
                      height: 26,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    ),
                  )
                else
                  const Icon(Icons.insert_drive_file_outlined,
                      size: 16, color: LqColors.accent),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    d.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: LqColors.fg),
                  ),
                ),
                const SizedBox(width: 4),
                if (d.uploading)
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      valueColor: AlwaysStoppedAnimation(LqColors.accent),
                    ),
                  )
                else if (d.error != null)
                  InkWell(
                    onTap: () => _uploadDraft(d),
                    child: const Icon(Icons.refresh,
                        size: 16, color: LqColors.danger),
                  ),
                InkWell(
                  onTap: () => _removeDraft(d),
                  child: const Padding(
                    padding: EdgeInsets.only(left: 4),
                    child: Icon(Icons.close, size: 15, color: LqColors.dim2),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ---------- 派单发送 ----------

  Map<String, dynamic> _promptBody(String text, List<_DraftAttachment> drafts) {
    final body = <String, dynamic>{
      'parts': [
        if (text.isNotEmpty) {'type': 'text', 'text': text},
        for (final d in drafts)
          if (d.uploaded != null) d.uploaded!.toPromptJson(),
      ],
    };
    if (_selectedModel.isNotEmpty) {
      final parts = _selectedModel.split('/');
      if (parts.length == 2) {
        body['model'] = {
          'providerID': parts[0],
          'modelID': parts[1],
          if (_variant.isNotEmpty) 'variant': _variant,
        };
      }
    }
    return body;
  }

  bool _looksBusyError(String error) {
    final e = error.toLowerCase();
    return e.contains('busy') ||
        e.contains('already running') ||
        e.contains('session is running') ||
        e.contains('conflict') ||
        e.contains('409');
  }

  Future<Session> _createSession(Device device, String text) async {
    final dir = _agentDir;
    if (dir.isNotEmpty && dir != _serverDir) {
      final rd =
          await widget.app.cmd(device.id, 'POST', '/agent/dir', {'dir': dir});
      if (rd.ok) _serverDir = dir;
    }
    final title = summarizeLine(text, 20);
    final r = await widget.app.cmd(device.id, 'POST', '/session', {
      'title': title.isEmpty ? '手机新会话' : title,
    });
    if (!r.ok) throw ApiError(r.error ?? '新建会话失败');
    return Session.fromJson(r.data as Map<String, dynamic>);
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if ((text.isEmpty && _drafts.isEmpty) || _sending) return;
    if (_drafts.any((d) => d.uploading)) {
      _showToast('附件上传中，请稍候');
      return;
    }
    if (_drafts.any((d) => d.uploaded == null)) {
      _showToast('有附件上传失败，请重试或移除', tone: _ToastTone.error);
      return;
    }
    final targetId = _target?.id ?? '';
    if (targetId.isNotEmpty && _pending.hasPendingForSession(targetId)) {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('当前会话有待确认事项'),
          content: const Text('可以先处理确认事项，也可以继续发送。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, 'handle'),
                child: const Text('去处理')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, 'send'),
                child: const Text('继续发送')),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice == 'handle') {
        final item = _pending.ordered.firstOrNull;
        if (item != null) await _openPrompt(item);
        return;
      }
    }
    final consented = await ensureAiDataConsent(context);
    if (!consented || !mounted) return;
    final device = _liveDevice;
    if (device == null) {
      _showToast('尚未连接电脑设备，请先在「设备」页完成配对', tone: _ToastTone.error);
      return;
    }
    if (!widget.app.wsAlive.value) {
      _showToast('连接已断开，正在重连，请稍后再发', tone: _ToastTone.error);
      return;
    }
    final cur = _target;
    final draftsSnapshot = List<_DraftAttachment>.from(_drafts);
    final body = _promptBody(text, draftsSnapshot);
    final localId =
        'local_${DateTime.now().microsecondsSinceEpoch}_${_localSeq++}';
    final localParts = <Part>[
      if (text.isNotEmpty) Part(id: '${localId}_p', type: 'text', text: text),
      for (var i = 0; i < draftsSnapshot.length; i++)
        Part(
          id: '${localId}_att_$i',
          type: 'attachment',
          attachment: Attachment(
            id: draftsSnapshot[i].uploaded?.id,
            name: draftsSnapshot[i].name,
            mime: draftsSnapshot[i].mime,
            size: draftsSnapshot[i].bytes.length,
            bytes: draftsSnapshot[i].bytes,
          ),
        ),
    ];
    final localMsg = Message(
      id: localId,
      role: 'user',
      parts: localParts,
      time: DateTime.now().millisecondsSinceEpoch,
    );
    setState(() {
      _sending = true;
      _input.clear();
      _drafts.clear();
      if (cur != null && _messagesForSession == cur.id) {
        _messages = [
          ..._messages.where((m) => !m.id.startsWith('error_local_')),
          localMsg,
        ];
      }
    });
    if (cur != null) _scrollChatToBottom();
    try {
      var target = cur;
      if (target == null) {
        target = await _createSession(device, text);
        if (!mounted) return;
        final created = target;
        setState(() {
          _newTaskMode = false;
          _target = created;
          _messages = [localMsg];
          _messagesForSession = created.id;
          _messagesLoading = false;
          _messagesError = null;
        });
        _scrollChatToBottom();
      }
      final r = await widget.app
          .cmd(device.id, 'POST', '/session/${target.id}/prompt_async', body);
      if (!r.ok) {
        final err = r.error ?? '发送失败';
        if (cur != null && _looksBusyError(err)) {
          if (!mounted) return;
          final choice = await showDialog<String>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('当前任务正在执行'),
              content: Text('「${_displayTitle(cur)}」还在运行。这条指令要怎么处理？'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消')),
                TextButton(
                    onPressed: () => Navigator.pop(ctx, 'queue'),
                    child: const Text('排队等待')),
                FilledButton(
                    onPressed: () => Navigator.pop(ctx, 'new'),
                    child: const Text('改为新任务')),
              ],
            ),
          );
          if (!mounted) return;
          if (choice == null) {
            setState(() {
              _messages = _messages.where((m) => m.id != localId).toList();
              _drafts
                ..clear()
                ..addAll(draftsSnapshot);
              if (_input.text.trim().isEmpty) _input.text = text;
            });
            return;
          }
          if (choice == 'queue') {
            setState(() {
              _queuedBySession.putIfAbsent(cur.id, () => []).add(body);
              _messages = _messages.where((m) => m.id != localId).toList();
            });
            _showToast('已加入待发送队列，当前任务结束后自动发送');
            return;
          }
          if (choice == 'new') {
            final fresh = await _createSession(device, text);
            final r2 = await widget.app.cmd(
                device.id, 'POST', '/session/${fresh.id}/prompt_async', body);
            if (!r2.ok) throw ApiError(r2.error ?? '发送失败');
            if (!mounted) return;
            target = fresh;
            setState(() {
              _target = fresh;
              _newTaskMode = false;
              _messagesForSession = fresh.id;
              _messages = [localMsg];
              _messagesLoading = false;
              _messagesError = null;
            });
            _scrollChatToBottom();
          }
        } else {
          throw ApiError(err);
        }
      }
      if (!mounted) return;
      final sentSession = target;
      final appended = cur != null && sentSession.id == cur.id;
      setState(() {
        _newTaskMode = false;
        _target = sentSession;
        _sessions = [
          if (!_sessions.any((s) => s.id == sentSession.id)) sentSession,
          ..._sessions.where((s) => s.id != sentSession.id),
        ]..sort((a, b) => b.updated.compareTo(a.updated));
        _sessionStatus[sentSession.id] = 'busy';
        _errorSessions.remove(sentSession.id);
        _actionBySession[sentSession.id] =
            appended ? '已追加指令，等待响应…' : '已发送指令，等待响应…';
        final old = _previews[sentSession.id];
        _previews[sentSession.id] = SessionPreview(
          goal: old?.goal.isNotEmpty == true
              ? old!.goal
              : summarizeLine(text, 60),
          result: old?.result ?? '',
          files: old?.files ?? 0,
        );
      });
      _scheduleReload(500);
    } catch (e) {
      if (mounted) {
        setState(() {
          _messages = _messages.where((m) => m.id != localId).toList();
          _drafts
            ..clear()
            ..addAll(draftsSnapshot);
          if (_input.text.trim().isEmpty) _input.text = text;
        });
        _showToast('$e', tone: _ToastTone.error);
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  // ---------- 待处理交互 ----------

  String? _progressLabel(PendingItem item) => _pending.progressLabel(item);

  Future<void> _openPrompt(PendingItem item) async {
    if (item.isPermission) {
      final p = item.permission!;
      await showPermissionPromptSheet(
        context,
        permission: p,
        progressLabel: _progressLabel(item),
        onRespond: (response) => _respondPermission(p, response),
      );
    } else {
      final q = item.question!;
      await showQuestionPromptSheet(
        context,
        question: q,
        progressLabel: _progressLabel(item),
        onSubmit: (answers) => _submitQuestion(q, answers),
        onCancel: () => _cancelQuestion(q),
      );
    }
  }

  Future<PromptResult> _submitQuestion(
      QuestionAsk q, Map<String, dynamic> answers) async {
    final device = _liveDevice;
    if (device == null) return const PromptResult.stay('设备未连接');
    final r =
        await PromptActions.submitQuestion(widget.app, device.id, q, answers);
    if (!mounted) return const PromptResult.close();
    if (r.ok) {
      setState(() => _pending.removeQuestion(q.id));
      _scheduleReload(200);
      return const PromptResult.close();
    }
    final e = r.error ?? '提交失败';
    if (PromptActions.questionGone(e)) {
      setState(() => _pending.removeQuestion(q.id));
      _scheduleReload(200);
      _showToast('该问题已在其他端处理，卡片已关闭');
      return const PromptResult.close();
    }
    return PromptResult.stay(e);
  }

  Future<PromptResult> _cancelQuestion(QuestionAsk q) async {
    final device = _liveDevice;
    if (device == null) return const PromptResult.stay('设备未连接');
    final r = await PromptActions.cancelQuestion(widget.app, device.id, q);
    if (!mounted) return const PromptResult.close();
    if (r.ok || PromptActions.questionGone(r.error ?? '')) {
      setState(() => _pending.removeQuestion(q.id));
      _scheduleReload(200);
      return const PromptResult.close();
    }
    return PromptResult.stay(r.error ?? '取消失败');
  }

  Future<PromptResult> _respondPermission(
      PermissionAsk p, String response) async {
    final device = _liveDevice;
    if (device == null) return const PromptResult.stay('设备未连接');
    final r = await PromptActions.respondPermission(
        widget.app, device.id, p, response);
    if (!mounted) return const PromptResult.close();
    final gone = !r.ok && PromptActions.permissionGone(r.error ?? '');
    if (r.ok || gone) {
      setState(() => _pending.removePermission(p.permissionId));
      _scheduleReload(250);
      if (!r.ok) {
        _showToast('该授权已在其他端处理，卡片已关闭');
      }
      return const PromptResult.close();
    }
    return PromptResult.stay('授权失败: ${r.error}');
  }

  // ---------- 渲染 ----------

  @override
  Widget build(BuildContext context) {
    final device = _liveDevice;
    if (_openPanel != _TopPanel.none) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _panelTick.value++;
      });
    }
    return Scaffold(
      body: Stack(
        key: _bodyStackKey,
        children: [
          Column(
            children: [
              KeyedSubtree(
                key: _topBarKey,
                child: _buildTopBar(device),
              ),
              if (_toastMessage != null) _buildToastBar(),
              if (_error != null)
                Container(
                  width: double.infinity,
                  color: LqColors.dangerBg,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Text(_error!,
                      style: const TextStyle(
                          color: LqColors.danger, fontSize: 12)),
                ),
              Expanded(child: _buildBody(device)),
              if (!_loading) _buildComposer(device),
            ],
          ),
          if (_openPanel != _TopPanel.none)
            Positioned.fill(child: _buildTopOverlay()),
        ],
      ),
    );
  }

  Widget _buildTopOverlay() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final rawH = constraints.maxHeight - _panelTop - 120;
        final capH = constraints.maxHeight * 0.62;
        final maxH = rawH < 180 ? 180.0 : (rawH > capH ? capH : rawH);
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _closePanel,
                child: Container(color: Colors.black26),
              ),
            ),
            Positioned(
              left: 12,
              right: 12,
              top: _panelTop + 4,
              child: _openPanel == _TopPanel.tasks
                  ? _TaskCenterPanel(
                      refresh: _panelTick,
                      data: _taskEntries,
                      maxHeight: maxH,
                      onClose: _closePanel,
                      onOpenChat: (s) => _openTaskConversation(s),
                      onOpenDetail: (s) {
                        _closePanel();
                        unawaited(_openDetail(s));
                      },
                      onStop: (s) {
                        _closePanel();
                        unawaited(_stopTask(s));
                      },
                      onOpenHistory: () {
                        _closePanel();
                        unawaited(_openHistory());
                      },
                    )
                  : _PendingCenterPanel(
                      refresh: _panelTick,
                      items: () => _pending.ordered,
                      subtitleOf: (item) =>
                          '所属：${_displayTitleForSession(item.sessionId)}',
                      maxHeight: maxH,
                      onClose: _closePanel,
                      onHandle: (item) {
                        _closePanel();
                        unawaited(_openPrompt(item));
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  List<TaskEntry> _taskEntries() {
    final pendingIds = _sessions
        .where((s) => _pending.hasPendingForSession(s.id))
        .map((s) => s.id)
        .toSet();
    return buildTaskEntries(
      sessions: _sessions,
      status: _sessionStatus,
      previews: _previews,
      actions: _actionBySession,
      pendingSessionIds: pendingIds,
    );
  }

  void _togglePanel(_TopPanel mode) {
    if (_openPanel == mode) {
      _closePanel();
      return;
    }
    final topBox = _topBarKey.currentContext?.findRenderObject() as RenderBox?;
    final stackBox =
        _bodyStackKey.currentContext?.findRenderObject() as RenderBox?;
    var top = 54.0;
    if (topBox != null && stackBox != null && topBox.hasSize) {
      top = topBox.localToGlobal(Offset.zero, ancestor: stackBox).dy +
          topBox.size.height;
    }
    setState(() {
      _panelTop = top;
      _openPanel = mode;
    });
  }

  void _closePanel() {
    if (_openPanel == _TopPanel.none) return;
    setState(() => _openPanel = _TopPanel.none);
  }

  Widget _buildToastBar() {
    final isError = _toastTone == _ToastTone.error;
    final isSuccess = _toastTone == _ToastTone.success;
    final bg = isError
        ? LqColors.dangerBg
        : isSuccess
            ? const Color(0xFF10251B)
            : LqColors.infoBg;
    final fg = isError
        ? LqColors.danger
        : isSuccess
            ? LqColors.success
            : LqColors.accent;
    final icon = isError
        ? Icons.error_outline_rounded
        : isSuccess
            ? Icons.check_circle_outline_rounded
            : Icons.info_outline_rounded;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
      decoration: BoxDecoration(
        color: bg,
        border: const Border(
          bottom: BorderSide(color: LqColors.line),
        ),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _toastMessage!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: LqColors.fg,
              ),
            ),
          ),
          if (_toastActionLabel != null && _toastAction != null)
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: fg,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 34),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: _toastAction,
              child: Text(_toastActionLabel!,
                  style: const TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w600)),
            ),
          IconButton(
            tooltip: '关闭提示',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            onPressed: _hideToast,
            icon: const Icon(Icons.close, size: 15, color: LqColors.dim2),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(Device? device) {
    if (_loading) return const AppLoadingState(label: '正在同步电脑状态…');
    return _buildWorkspace(device, _runningSessions);
  }

  Widget _buildTopBar(Device? device) {
    final stateColor = device == null
        ? LqColors.dim2
        : device.online
            ? LqColors.success
            : LqColors.danger;
    return SafeArea(
      bottom: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
        decoration: const BoxDecoration(
          color: LqColors.surface,
          border: Border(bottom: BorderSide(color: LqColors.line)),
        ),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration:
                  BoxDecoration(color: stateColor, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            _modelChip(),
            const SizedBox(width: 6),
            _variantMenu(),
            if (_pendingCount > 0) ...[
              const SizedBox(width: 6),
              _pendingButton(),
            ],
            const SizedBox(width: 6),
            _taskButton(),
            const Spacer(),
            _moreMenu(device),
          ],
        ),
      ),
    );
  }

  Widget _taskButton() {
    final running = _runningSessions.length;
    final hasError = _sessions.any((s) => _sessionStatus[s.id] == 'error');
    final compact = MediaQuery.of(context).size.width < 600;
    final open = _openPanel == _TopPanel.tasks;
    final pill = InkWell(
      borderRadius: BorderRadius.circular(99),
      onTap: () => _togglePanel(_TopPanel.tasks),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: open ? const Color(0xFF1B2647) : LqColors.infoBg,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: open ? LqColors.accent : const Color(0xFF2A3B66),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.bolt_rounded, size: 13, color: LqColors.warning),
            if (!compact) ...[
              const SizedBox(width: 3),
              const Text('任务',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: LqColors.accent)),
            ],
            const SizedBox(width: 4),
            Container(
              constraints: const BoxConstraints(minWidth: 16),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color: running > 0 ? LqColors.accent : LqColors.surfaceHigh,
                borderRadius: BorderRadius.circular(99),
              ),
              child: Text(
                '$running',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: running > 0 ? Colors.white : LqColors.dim,
                  height: 1.3,
                ),
              ),
            ),
            const Icon(Icons.arrow_drop_down, size: 15, color: LqColors.accent),
          ],
        ),
      ),
    );
    return Tooltip(
      message: '任务中心',
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          pill,
          if (hasError)
            Positioned(
              right: 0,
              top: -1,
              child: Container(
                width: 7,
                height: 7,
                decoration: const BoxDecoration(
                  color: LqColors.danger,
                  shape: BoxShape.circle,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _pendingButton() {
    final count = _pendingCount;
    final compact = MediaQuery.of(context).size.width < 600;
    final open = _openPanel == _TopPanel.pending;
    return Tooltip(
      message: '待处理事项',
      child: InkWell(
        borderRadius: BorderRadius.circular(99),
        onTap: () => _togglePanel(_TopPanel.pending),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: open ? const Color(0xFF3A2C12) : LqColors.warningBg,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(
              color: open ? LqColors.warning : const Color(0xFF453518),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.warning_amber_rounded,
                  size: 14, color: LqColors.warning),
              if (!compact) ...[
                const SizedBox(width: 3),
                const Text('待处理',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: LqColors.warning)),
              ],
              const SizedBox(width: 4),
              Container(
                constraints: const BoxConstraints(minWidth: 16),
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                  color: LqColors.warning,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(
                  count > 9 ? '9+' : '$count',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    height: 1.3,
                  ),
                ),
              ),
              const Icon(Icons.arrow_drop_down,
                  size: 15, color: LqColors.warning),
            ],
          ),
        ),
      ),
    );
  }

  Widget _moreMenu(Device? device) {
    final online = device != null && device.online;
    return PopupMenuButton<String>(
      tooltip: '更多',
      padding: EdgeInsets.zero,
      onSelected: (v) {
        if (v == 'devices') {
          Navigator.of(context)
              .push(MaterialPageRoute(
            builder: (_) => DevicesScreen(app: widget.app),
          ))
              .then((_) {
            if (mounted) unawaited(_load());
          });
        } else if (v == 'mine') {
          Navigator.of(context)
              .push(MaterialPageRoute(
            builder: (_) => MeScreen(app: widget.app),
          ))
              .then((_) {
            if (mounted) unawaited(_load());
          });
        } else if (v == 'history') {
          unawaited(_openHistory());
        } else if (v == 'files') {
          if (device == null || !device.online) return;
          Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => FilesScreen(
              app: widget.app,
              device: device,
              startPath: _agentDir,
            ),
          ));
        } else if (v == 'refresh') {
          unawaited(_load(forceMessages: true));
        } else if (v.startsWith('dev:')) {
          final id = v.substring(4);
          setState(() {
            _device = widget.app.devices.firstWhere((d) => d.id == id);
            _target = null;
            _newTaskMode = false;
            _messages = [];
            _messagesForSession = null;
            _msgSeq++;
          });
          unawaited(_load());
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'devices',
          child: Row(children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                const Icon(Icons.devices_outlined,
                    size: 18, color: LqColors.dim),
                if (widget.app.devices.isEmpty ||
                    widget.app.devices.any((d) => d.isPending || !d.online))
                  Positioned(
                    right: -2,
                    top: -2,
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: LqColors.danger,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 10),
            const Text('设备管理', style: TextStyle(fontSize: 13)),
          ]),
        ),
        const PopupMenuItem(
          value: 'mine',
          child: Row(children: [
            Icon(Icons.person_outline, size: 18, color: LqColors.dim),
            SizedBox(width: 10),
            Text('我的', style: TextStyle(fontSize: 13)),
          ]),
        ),
        if (widget.app.devices.length > 1) ...[
          const PopupMenuDivider(),
          for (final d in widget.app.devices)
            PopupMenuItem(
              value: 'dev:${d.id}',
              child: Row(children: [
                Icon(d.online ? Icons.desktop_mac : Icons.desktop_mac_outlined,
                    size: 16,
                    color: d.online ? LqColors.success : LqColors.dim2),
                const SizedBox(width: 8),
                Text(d.name, style: const TextStyle(fontSize: 13)),
              ]),
            ),
        ],
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: 'history',
          child: Row(children: [
            Icon(Icons.history_rounded, size: 18, color: LqColors.dim),
            SizedBox(width: 10),
            Text('历史回执', style: TextStyle(fontSize: 13)),
          ]),
        ),
        if (online)
          const PopupMenuItem(
            value: 'files',
            child: Row(children: [
              Icon(Icons.folder_open_outlined, size: 18, color: LqColors.dim),
              SizedBox(width: 10),
              Text('浏览电脑文件', style: TextStyle(fontSize: 13)),
            ]),
          ),
        const PopupMenuItem(
          value: 'refresh',
          child: Row(children: [
            Icon(Icons.refresh, size: 18, color: LqColors.dim),
            SizedBox(width: 10),
            Text('刷新', style: TextStyle(fontSize: 13)),
          ]),
        ),
      ],
      icon: Stack(
        clipBehavior: Clip.none,
        children: [
          const Icon(Icons.more_horiz_rounded, size: 21, color: LqColors.dim),
          if (_unreadDone.isNotEmpty || device == null || !device.online)
            Positioned(
              right: -1,
              top: 1,
              child: Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: _unreadDone.isNotEmpty
                      ? LqColors.danger
                      : LqColors.warning,
                  shape: BoxShape.circle,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _modelChip() {
    return InkWell(
      onTap: _pickModel,
      borderRadius: BorderRadius.circular(99),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: LqColors.infoBg,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: const Color(0xFF2A3B66)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 84),
              child: Text(
                _selectedModel.isEmpty ? '选模型' : _selectedModel.split('/').last,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: LqColors.accent),
              ),
            ),
            const Icon(Icons.arrow_drop_down, size: 14, color: LqColors.accent),
          ],
        ),
      ),
    );
  }

  Widget _variantMenu() {
    return PopupMenuButton<String>(
      onSelected: (v) => setState(() => _variant = v),
      itemBuilder: (_) => [
        const PopupMenuItem(
            value: '', child: Text('思考: 默认', style: TextStyle(fontSize: 12))),
        for (var i = 0; i < _variantKeys.length; i++)
          PopupMenuItem(
              value: _variantKeys[i],
              child: Text('思考: ${_variantLabels[i]}',
                  style: const TextStyle(fontSize: 12))),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: LqColors.surface,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: LqColors.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('思考',
                style: TextStyle(fontSize: 11, color: LqColors.dim)),
            const SizedBox(width: 3),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 40),
              child: Text(
                _variant.isEmpty ? '默认' : _variantCn(_variant),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, color: LqColors.fg),
              ),
            ),
            const Icon(Icons.arrow_drop_down, size: 14, color: LqColors.dim),
          ],
        ),
      ),
    );
  }

  Widget _buildWorkspace(Device? device, List<Session> running) {
    final target = _target;
    if (target != null) {
      final live =
          _sessions.where((s) => s.id == target.id).firstOrNull ?? target;
      return _buildConversationView(live);
    }
    if (running.isNotEmpty) return _buildNewTaskHint();
    return _idleFocus(device);
  }

  Widget _buildConversationView(Session live) {
    if ((_messagesLoading && _messages.isEmpty) ||
        _messagesForSession == null) {
      return const AppLoadingState(label: '正在加载对话…');
    }
    if (_messagesError != null && _messages.isEmpty) {
      return AppErrorState(
        message: _messagesError!,
        onRetry: () => _syncMessagesFor(live, force: true),
      );
    }
    final visible = _visibleChatMessages;
    final showTyping = _showTypingFor(live.id);
    if (visible.isEmpty && !showTyping) {
      return const AppEmptyState(
        icon: Icons.chat_bubble_outline,
        title: '还没有消息',
        subtitle: '发条指令开始对话',
      );
    }
    final count = visible.length + (showTyping ? 1 : 0);
    return ListView.builder(
      controller: _chatScroll,
      reverse: true,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
      itemCount: count,
      itemBuilder: (_, i) {
        if (showTyping && i == 0) {
          return const Padding(
            padding: EdgeInsets.only(top: 2, bottom: 2),
            child: _TypingDots(),
          );
        }
        final idx = showTyping ? visible.length - i : visible.length - 1 - i;
        final m = visible[idx];
        final errParts = m.parts.where((p) => p.type == 'error').toList();
        if (errParts.isNotEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: _ErrorBubble(
              message: errParts.map((p) => p.text ?? '').join('\n').trim(),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: MessageBubble(
            role: m.role,
            parts: m.parts,
            running: false,
            attachmentBuilder: (ctx, att) => AttachmentView(
              app: widget.app,
              deviceId: _liveDevice?.id ?? '',
              attachment: att,
            ),
          ),
        );
      },
    );
  }

  Widget _buildNewTaskHint() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                gradient: LqColors.brandGradient,
                borderRadius: BorderRadius.circular(16),
              ),
              child:
                  const Icon(Icons.add_rounded, size: 26, color: Colors.white),
            ),
            const SizedBox(height: 14),
            const Text('新建任务',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            const Text(
              '输入指令后将新建一个会话，不影响正在运行的任务',
              textAlign: TextAlign.center,
              style:
                  TextStyle(fontSize: 12.5, height: 1.6, color: LqColors.dim2),
            ),
          ],
        ),
      ),
    );
  }

  Widget _idleFocus(Device? device) {
    final online = device != null && device.online;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                gradient: LqColors.brandGradient,
                borderRadius: BorderRadius.circular(20),
                boxShadow: const [
                  BoxShadow(color: Color(0x334F7CFF), blurRadius: 28),
                ],
              ),
              child: const Icon(Icons.auto_awesome_rounded,
                  size: 28, color: Colors.white),
            ),
            const SizedBox(height: 18),
            Text(
              online ? '今天想做点什么？' : '等待电脑上线',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              device == null
                  ? '请先在电脑端打开灵雀并登录同一账号，配对后即可派单'
                  : online
                      ? '电脑上的 AI 已就绪，发条指令开始干活'
                      : '电脑当前离线，上线后即可发送指令',
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 13, height: 1.6, color: LqColors.dim2),
            ),
          ],
        ),
      ),
    );
  }

  KeyEventResult _onComposerKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    // 中文输入法组合态按回车先提交候选，不触发发送
    if (_input.value.composing.isValid) return KeyEventResult.ignored;
    _send();
    return KeyEventResult.handled;
  }

  Widget _buildComposer(Device? device) {
    final online = device != null && device.online;
    final canSend = online && !_sending;
    final target = _target;
    final isNew = target == null || _newTaskMode;
    final hint = isNew
        ? '给电脑上的 AI 下个新任务…'
        : '继续「${summarizeLine(_displayTitle(target), 14)}」';
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
        decoration: const BoxDecoration(
          color: Color(0xFF0B0C10),
          border: Border(top: BorderSide(color: LqColors.line)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_drafts.isNotEmpty) _buildDraftsTray(),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Tooltip(
                  message: '上下文与目标会话',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(13),
                    onTap: _openContextSheet,
                    child: Container(
                      width: 42,
                      height: 44,
                      decoration: BoxDecoration(
                        color: isNew ? LqColors.infoBg : LqColors.surface,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(
                          color:
                              isNew ? const Color(0xFF2A3B66) : LqColors.line,
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            isNew
                                ? Icons.add_rounded
                                : Icons.chat_bubble_outline,
                            size: 16,
                            color: isNew ? LqColors.accent : LqColors.dim,
                          ),
                          Icon(
                            Icons.arrow_drop_down,
                            size: 15,
                            color: isNew ? LqColors.accent : LqColors.dim2,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Focus(
                    canRequestFocus: false,
                    onKeyEvent: _onComposerKey,
                    child: TextField(
                      controller: _input,
                      minLines: 1,
                      maxLines: 4,
                      style: const TextStyle(fontSize: 14, color: LqColors.fg),
                      decoration: InputDecoration(
                        hintText: hint,
                        hintMaxLines: 1,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 10),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(18),
                            borderSide: const BorderSide(color: LqColors.line)),
                        enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(18),
                            borderSide: const BorderSide(color: LqColors.line)),
                        focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(18),
                            borderSide: const BorderSide(
                                color: LqColors.accent, width: 1.2)),
                      ),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: '添加附件',
                  onPressed: online ? _pickAttachmentSource : null,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 36, minHeight: 44),
                  icon: Icon(
                    Icons.attach_file,
                    size: 20,
                    color: online ? LqColors.dim : LqColors.dim2,
                  ),
                ),
                const SizedBox(width: 2),
                ValueListenableBuilder<VoiceInputMode>(
                  valueListenable: VoiceInputPrefs.mode,
                  builder: (_, mode, __) => VoiceInputButton(
                    relayUrl: widget.app.relayUrl,
                    token: widget.app.token,
                    controller: _input,
                    enabled: canSend,
                    mode: mode,
                    onAutoSend: _send,
                  ),
                ),
                const SizedBox(width: 4),
                SizedBox(
                  width: 64,
                  child: BrandButton(
                    label: '发送',
                    busy: _sending,
                    onPressed: canSend ? _send : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DraftAttachment {
  final String localId;
  final String name;
  final String mime;
  final Uint8List bytes;
  Attachment? uploaded;
  bool uploading = true;
  String? error;

  _DraftAttachment({
    required this.localId,
    required this.name,
    required this.mime,
    required this.bytes,
  });
}

enum _ToastTone { info, success, error }

enum _TopPanel { none, tasks, pending }

class _TaskCenterPanel extends StatefulWidget {
  final ValueListenable<int> refresh;
  final List<TaskEntry> Function() data;
  final double maxHeight;
  final VoidCallback onClose;
  final void Function(Session session) onOpenChat;
  final void Function(Session session) onOpenDetail;
  final void Function(Session session) onStop;
  final VoidCallback onOpenHistory;

  const _TaskCenterPanel({
    required this.refresh,
    required this.data,
    required this.maxHeight,
    required this.onClose,
    required this.onOpenChat,
    required this.onOpenDetail,
    required this.onStop,
    required this.onOpenHistory,
  });

  @override
  State<_TaskCenterPanel> createState() => _TaskCenterPanelState();
}

class _TaskCenterPanelState extends State<_TaskCenterPanel> {
  TaskCategory? _tab;

  TaskCategory _defaultTab(List<TaskEntry> entries) {
    if (entries.any((e) => e.category == TaskCategory.running)) {
      return TaskCategory.running;
    }
    if (entries.any((e) => e.category == TaskCategory.error)) {
      return TaskCategory.error;
    }
    return TaskCategory.done;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: widget.refresh,
      builder: (_, __, ___) {
        final entries = widget.data();
        int count(TaskCategory c) =>
            entries.where((e) => e.category == c).length;
        final tab = _tab ?? _defaultTab(entries);
        final filtered = entries.where((e) => e.category == tab).toList();
        return Material(
          color: Colors.transparent,
          child: Container(
            constraints: BoxConstraints(maxHeight: widget.maxHeight),
            decoration: BoxDecoration(
              color: LqColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: LqColors.line),
              boxShadow: const [
                BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 28,
                    offset: Offset(0, 10)),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 6, 4),
                  child: Row(
                    children: [
                      const Icon(Icons.bolt_rounded,
                          size: 16, color: LqColors.warning),
                      const SizedBox(width: 5),
                      const Text('任务中心',
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w700)),
                      const Spacer(),
                      IconButton(
                        tooltip: '收起',
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 32, minHeight: 32),
                        onPressed: widget.onClose,
                        icon: const Icon(Icons.close,
                            size: 17, color: LqColors.dim),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Row(
                    children: [
                      _tabPill('进行中', count(TaskCategory.running),
                          TaskCategory.running, tab),
                      const SizedBox(width: 6),
                      _tabPill('已完成', count(TaskCategory.done),
                          TaskCategory.done, tab),
                      const SizedBox(width: 6),
                      _tabPill('出错', count(TaskCategory.error),
                          TaskCategory.error, tab),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: filtered.isEmpty
                      ? SizedBox(
                          height: 120,
                          child: Center(
                            child: Text(
                              switch (tab) {
                                TaskCategory.running => '暂无正在执行的任务',
                                TaskCategory.done => '暂无已完成的任务',
                                TaskCategory.error => '暂无出错的任务',
                              },
                              style: const TextStyle(
                                  fontSize: 12.5, color: LqColors.dim2),
                            ),
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) => const Divider(
                              height: 1, indent: 44, color: LqColors.line),
                          itemBuilder: (_, i) => _taskRow(filtered[i]),
                        ),
                ),
                if (tab == TaskCategory.done)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
                    child: SizedBox(
                      width: double.infinity,
                      child: TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: LqColors.accent,
                          minimumSize: const Size(0, 34),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: widget.onOpenHistory,
                        child: const Text('查看全部历史',
                            style: TextStyle(fontSize: 12.5)),
                      ),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
                    child: Text(
                      tab == TaskCategory.running
                          ? '点任务切换对话 · 「详情」看概览/过程/变更'
                          : '点任务切换对话 · 「详情」看回执/过程',
                      style:
                          const TextStyle(fontSize: 10.5, color: LqColors.dim2),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _tabPill(
      String label, int count, TaskCategory category, TaskCategory active) {
    final selected = category == active;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(99),
        onTap: () => setState(() => _tab = category),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6),
          decoration: BoxDecoration(
            color: selected ? LqColors.infoBg : LqColors.surfaceAlt,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(
              color: selected ? LqColors.accent : LqColors.line,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? LqColors.fg : LqColors.dim,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: selected ? LqColors.accent : LqColors.dim2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _taskRow(TaskEntry entry) {
    final s = entry.session;
    final isRunning = entry.category == TaskCategory.running;
    final icon = switch (entry.category) {
      TaskCategory.running => Icons.bolt_rounded,
      TaskCategory.done => Icons.check_circle_outline_rounded,
      TaskCategory.error => Icons.error_outline_rounded,
    };
    final iconColor = switch (entry.category) {
      TaskCategory.running => LqColors.warning,
      TaskCategory.done => LqColors.success,
      TaskCategory.error => LqColors.danger,
    };
    return InkWell(
      onTap: () => widget.onOpenChat(s),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Row(
          children: [
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: LqColors.surfaceAlt,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: LqColors.line),
              ),
              child: Icon(icon, size: 14, color: iconColor),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (entry.hasPending)
                        const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Icon(Icons.notifications_active_outlined,
                              size: 13, color: LqColors.warning),
                        ),
                      Expanded(
                        child: Text(
                          entry.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: LqColors.fg),
                        ),
                      ),
                      if (s.updated > 0)
                        Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: Text(
                            fmtTime(s.updated),
                            style: const TextStyle(
                                fontSize: 10, color: LqColors.dim2),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    entry.detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        const TextStyle(fontSize: 11.5, color: LqColors.dim2),
                  ),
                ],
              ),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: LqColors.accent,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => widget.onOpenDetail(s),
              child: const Text('详情', style: TextStyle(fontSize: 11.5)),
            ),
            if (isRunning)
              IconButton(
                tooltip: '停止任务',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                onPressed: () => widget.onStop(s),
                icon: const Icon(Icons.stop_circle_outlined,
                    size: 19, color: LqColors.danger),
              )
            else
              const SizedBox(width: 6),
          ],
        ),
      ),
    );
  }
}

class _PendingCenterPanel extends StatelessWidget {
  final ValueListenable<int> refresh;
  final List<PendingItem> Function() items;
  final String Function(PendingItem item) subtitleOf;
  final double maxHeight;
  final VoidCallback onClose;
  final void Function(PendingItem item) onHandle;

  const _PendingCenterPanel({
    required this.refresh,
    required this.items,
    required this.subtitleOf,
    required this.maxHeight,
    required this.onClose,
    required this.onHandle,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: refresh,
      builder: (_, __, ___) {
        final list = items();
        return Material(
          color: Colors.transparent,
          child: Container(
            constraints: BoxConstraints(maxHeight: maxHeight),
            decoration: BoxDecoration(
              color: LqColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: LqColors.line),
              boxShadow: const [
                BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 28,
                    offset: Offset(0, 10)),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 6, 4),
                  child: Row(
                    children: [
                      const Icon(Icons.warning_amber_rounded,
                          size: 16, color: LqColors.warning),
                      const SizedBox(width: 5),
                      Text('待处理 ${list.length}',
                          style: const TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w700)),
                      const Spacer(),
                      IconButton(
                        tooltip: '收起',
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 32, minHeight: 32),
                        onPressed: onClose,
                        icon: const Icon(Icons.close,
                            size: 17, color: LqColors.dim),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: list.isEmpty
                      ? const SizedBox(
                          height: 100,
                          child: Center(
                            child: Text('暂无待处理事项',
                                style: TextStyle(
                                    fontSize: 12.5, color: LqColors.dim2)),
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          itemCount: list.length,
                          separatorBuilder: (_, __) => const Divider(
                              height: 1, indent: 44, color: LqColors.line),
                          itemBuilder: (_, i) {
                            final item = list[i];
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
                              child: Row(
                                children: [
                                  Container(
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      color: LqColors.surfaceAlt,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: LqColors.line),
                                    ),
                                    child: Icon(
                                      item.isPermission
                                          ? Icons.shield_outlined
                                          : Icons.help_outline_rounded,
                                      size: 14,
                                      color: LqColors.warning,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          item.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color: LqColors.fg),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          subtitleOf(item),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                              fontSize: 11,
                                              color: LqColors.dim2),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 12),
                                      minimumSize: const Size(0, 32),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(9)),
                                    ),
                                    onPressed: () => onHandle(item),
                                    child: const Text('处理',
                                        style: TextStyle(fontSize: 12)),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(14, 6, 14, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text('点击「处理」填写表单或确认授权；稍后不提交',
                        style: TextStyle(fontSize: 10.5, color: LqColors.dim2)),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ErrorBubble extends StatelessWidget {
  final String message;
  const _ErrorBubble({required this.message});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.88,
        ),
        decoration: BoxDecoration(
          color: LqColors.dangerBg,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(4),
            bottomRight: Radius.circular(16),
          ),
          border: Border.all(color: const Color(0xFF4A2724)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(Icons.error_outline_rounded,
                  size: 16, color: LqColors.danger),
            ),
            const SizedBox(width: 7),
            Flexible(
              child: SelectableText(
                message.isEmpty ? '执行出错' : message,
                style: const TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: LqColors.danger,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TypingDots extends StatefulWidget {
  const _TypingDots();

  @override
  State<_TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<_TypingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1100))
      ..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFF15171E),
          border: Border.all(color: const Color(0xFF242835)),
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(4),
            bottomRight: Radius.circular(16),
          ),
        ),
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (_, __) {
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < 3; i++)
                  Padding(
                    padding: EdgeInsets.only(right: i == 2 ? 0 : 5),
                    child: Opacity(
                      opacity: _dotOpacity(i),
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: const BoxDecoration(
                          color: LqColors.dim,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  double _dotOpacity(int i) {
    final x = (_ctrl.value + i * 0.2) % 1.0;
    if (x < 0.5) return 0.25 + x * 1.5;
    return 1.0 - (x - 0.5) * 1.5;
  }
}

String _dirName(String dir) {
  final s = dir.trim();
  if (s.isEmpty) return '未选择';
  final segs = s.split(RegExp(r'[/\\]')).where((x) => x.isNotEmpty).toList();
  return segs.isEmpty ? s : segs.last;
}

enum _ContextSheetKind { newTask, select, changeDir }

class _ContextSheetResult {
  final _ContextSheetKind kind;
  final Session? session;
  const _ContextSheetResult(this.kind, [this.session]);
}

class _ContextSheet extends StatelessWidget {
  final List<Session> sessions;
  final Map<String, SessionPreview> previews;
  final Map<String, String> status;
  final Set<String> pendingIds;
  final String? selectedId;
  final bool newTaskMode;
  final String directory;
  final bool canChangeDirectory;

  const _ContextSheet({
    required this.sessions,
    required this.previews,
    required this.status,
    required this.pendingIds,
    required this.selectedId,
    required this.newTaskMode,
    required this.directory,
    required this.canChangeDirectory,
  });

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.of(context).size.height * 0.78;
    final dirLabel = _dirName(directory);
    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(maxHeight: maxH),
        decoration: const BoxDecoration(
          color: LqColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          border: Border(
            top: BorderSide(color: LqColors.line),
            left: BorderSide(color: LqColors.line),
            right: BorderSide(color: LqColors.line),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 9, bottom: 2),
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: LqColors.dim2,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 8, 8),
              child: Row(
                children: [
                  const Text('上下文',
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                  const Spacer(),
                  IconButton(
                    tooltip: '关闭',
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    onPressed: () => Navigator.pop(context),
                    icon:
                        const Icon(Icons.close, size: 17, color: LqColors.dim),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 10),
                children: [
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.add_circle_outline,
                        size: 19, color: LqColors.accent),
                    title: const Text('新建任务',
                        style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: LqColors.accent)),
                    subtitle: const Text('创建一个新会话，不影响正在运行的任务',
                        style: TextStyle(fontSize: 11, color: LqColors.dim2)),
                    trailing: newTaskMode
                        ? const Icon(Icons.check,
                            size: 18, color: LqColors.accent)
                        : null,
                    onTap: () => Navigator.pop(context,
                        const _ContextSheetResult(_ContextSheetKind.newTask)),
                  ),
                  const Divider(height: 1, indent: 16),
                  if (canChangeDirectory)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.folder_outlined,
                          size: 19, color: LqColors.dim),
                      title: Text(dirLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 13.5, fontWeight: FontWeight.w600)),
                      subtitle: Text('工作目录：$directory',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 11, color: LqColors.dim2)),
                      trailing: const Icon(Icons.chevron_right,
                          size: 18, color: LqColors.dim2),
                      onTap: () => Navigator.pop(
                          context,
                          const _ContextSheetResult(
                              _ContextSheetKind.changeDir)),
                    )
                  else
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.folder_outlined,
                          size: 19, color: LqColors.dim2),
                      title: Text(dirLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 13.5, color: LqColors.dim)),
                      subtitle: Text(
                          directory.isEmpty ? '跟随当前会话' : '跟随当前会话：$directory',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 11, color: LqColors.dim2)),
                    ),
                  const Divider(height: 1, indent: 16),
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 10, 16, 4),
                    child: Text('选择会话',
                        style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: LqColors.dim2)),
                  ),
                  if (sessions.isEmpty)
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: Text('还没有会话，直接新建任务开始',
                          style: TextStyle(fontSize: 12, color: LqColors.dim2)),
                    ),
                  for (final s in sessions)
                    ListTile(
                      dense: true,
                      leading: Icon(
                        pendingIds.contains(s.id)
                            ? Icons.notifications_active_outlined
                            : status[s.id] == 'busy'
                                ? Icons.bolt_rounded
                                : Icons.chat_bubble_outline,
                        size: 18,
                        color: pendingIds.contains(s.id)
                            ? LqColors.warning
                            : status[s.id] == 'busy'
                                ? LqColors.accent
                                : LqColors.dim,
                      ),
                      title: Text(
                        sessionDisplayTitle(s, previews[s.id]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13.5),
                      ),
                      subtitle: Text(
                        s.directory.isNotEmpty ? s.directory : '未指定目录',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            const TextStyle(fontSize: 11, color: LqColors.dim2),
                      ),
                      trailing: selectedId == s.id
                          ? const Icon(Icons.check,
                              size: 18, color: LqColors.accent)
                          : null,
                      onTap: () => Navigator.pop(
                        context,
                        _ContextSheetResult(_ContextSheetKind.select, s),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModelPickerSheet extends StatefulWidget {
  final List<Map<String, dynamic>> models;
  final String selected;
  const _ModelPickerSheet({required this.models, required this.selected});

  @override
  State<_ModelPickerSheet> createState() => _ModelPickerSheetState();
}

class _ModelPickerSheetState extends State<_ModelPickerSheet> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final filtered = widget.models.where((m) {
      if (q.isEmpty) return true;
      final pid = (m['providerID'] ?? '').toString().toLowerCase();
      final mid = (m['modelID'] ?? '').toString().toLowerCase();
      final name = (m['name'] ?? '').toString().toLowerCase();
      return pid.contains(q) || mid.contains(q) || name.contains(q);
    }).toList();
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final m in filtered) {
      final pid = (m['providerID'] ?? '默认').toString();
      grouped.putIfAbsent(pid, () => []).add(m);
    }
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.72,
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text('选择模型',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                onChanged: (v) => setState(() => _q = v),
                decoration: const InputDecoration(
                  hintText: '搜索模型 / 提供商',
                  prefixIcon: Icon(Icons.search, size: 18),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: grouped.isEmpty
                  ? const Center(
                      child: Text('无匹配模型',
                          style: TextStyle(color: LqColors.dim2, fontSize: 12)))
                  : ListView(
                      padding: const EdgeInsets.only(bottom: 12),
                      children: [
                        for (final entry in grouped.entries) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
                            child: Text(entry.key,
                                style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: LqColors.dim)),
                          ),
                          for (final m in entry.value)
                            ListTile(
                              dense: true,
                              title: Text(
                                  (m['name'] ?? m['modelID'] ?? '').toString(),
                                  style: const TextStyle(fontSize: 13)),
                              subtitle: Text((m['modelID'] ?? '').toString(),
                                  style: const TextStyle(
                                      fontSize: 11, color: LqColors.dim2)),
                              trailing: widget.selected ==
                                      '${m['providerID']}/${m['modelID']}'
                                  ? const Icon(Icons.check,
                                      color: LqColors.accent, size: 18)
                                  : null,
                              onTap: () => Navigator.pop(context,
                                  '${m['providerID']}/${m['modelID']}'),
                            ),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DirPickerSheet extends StatefulWidget {
  final RelayApp app;
  final Device device;
  final String startPath;
  const _DirPickerSheet({
    required this.app,
    required this.device,
    required this.startPath,
  });

  @override
  State<_DirPickerSheet> createState() => _DirPickerSheetState();
}

class _DirPickerSheetState extends State<_DirPickerSheet> {
  String _path = '';
  String _parent = '';
  List<Map<String, String>> _dirs = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _path = widget.startPath;
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await widget.app.cmd(widget.device.id, 'GET',
          '/dir?path=${Uri.encodeQueryComponent(_path)}');
      if (!r.ok) throw ApiError(r.error ?? '获取目录失败');
      final d = r.data as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _path = d['path'] as String? ?? _path;
        _parent = d['parent'] as String? ?? '';
        _dirs = ((d['dirs'] as List?) ?? const [])
            .map((e) => {
                  'name': (e as Map)['name'] as String? ?? '',
                  'path': e['path'] as String? ?? '',
                })
            .toList();
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.of(context).size.height * 0.7;
    return SizedBox(
      height: height,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
            child: Row(
              children: [
                IconButton(
                  tooltip: '上一级',
                  icon: const Icon(Icons.arrow_upward, size: 18),
                  onPressed: _parent.isEmpty
                      ? null
                      : () {
                          _path = _parent;
                          _load();
                        },
                ),
                Expanded(
                  child: Text(_path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(fontSize: 13, color: LqColors.dim)),
                ),
                IconButton(
                  tooltip: '刷新',
                  icon: const Icon(Icons.refresh, size: 18),
                  onPressed: _load,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('点击文件夹进入浏览，最后点「选择此目录」完成切换',
                  style: TextStyle(fontSize: 11, color: LqColors.dim2)),
            ),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: _loading
                ? const AppLoadingState(label: '正在读取目录…')
                : _error != null
                    ? AppErrorState(message: _error!, onRetry: _load)
                    : ListView.builder(
                        itemCount: _dirs.length,
                        itemBuilder: (_, i) {
                          final d = _dirs[i];
                          final path = d['path'] ?? '';
                          return ListTile(
                            dense: true,
                            leading: const Icon(Icons.folder_outlined,
                                size: 18, color: LqColors.dim2),
                            title: Text(d['name'] ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13)),
                            subtitle: Text(path,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 10, color: LqColors.dim2)),
                            onTap: () {
                              _path = path;
                              _load();
                            },
                          );
                        },
                      ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: LqColors.line),
                        foregroundColor: LqColors.dim,
                      ),
                      onPressed: () => Navigator.pop(context),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.pop(context, _path),
                      child: const Text('选择此目录'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
