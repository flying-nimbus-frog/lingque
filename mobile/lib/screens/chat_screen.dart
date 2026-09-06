import 'dart:async';

import 'package:flutter/material.dart';

import '../api/protocol.dart';
import '../api/relay.dart';
import '../widgets/message_bubble.dart';
import '../widgets/permission_card.dart';
import '../widgets/stuck_panel.dart';
import '../widgets/turn_summary.dart';

class ChatScreen extends StatefulWidget {
  final RelayApp app;
  final Device device;
  final Session session;
  final String title;
  const ChatScreen({
    super.key,
    required this.app,
    required this.device,
    required this.session,
    required this.title,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  List<Message> _messages = [];
  final _input = TextEditingController();
  final _scroll = ScrollController();
  StreamSubscription<dynamic>? _sub;
  StreamSubscription<dynamic>? _recSub;

  String _state = '空闲';
  PermissionAsk? _permission;
  bool _stuck = false; // 任务卡在等待授权（权限提醒可能已错过）
  bool _loading = true;
  String? _error;
  DateTime _lastEvent = DateTime.now();
  Timer? _watchdog;

  String get _sid => widget.session.id;
  String get _did => widget.device.id;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = widget.app.events.listen(_onEvent);
    // 重连成功后自动补拉消息（恢复断开期间错过的内容）
    _recSub = widget.app.reconnected.stream.listen((_) => _load());
    // 看门狗：运行中超过 90s 无任何事件 → 视为卡死，重置状态并刷新
    _watchdog = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_state == '运行中' &&
          DateTime.now().difference(_lastEvent).inSeconds > 90) {
        setState(() => _state = '空闲');
        _load();
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _recSub?.cancel();
    _watchdog?.cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await widget.app.cmd(_did, 'GET', '/session/$_sid/message?limit=200');
      if (!r.ok) throw ApiError(r.error ?? '加载失败');
      setState(() {
        _error = null; // 成功加载时清除历史错误（如"opencode 未启动"）
        _messages = (r.data as List?)
                ?.map((e) => Message.fromJson(e as Map<String, dynamic>))
                .toList() ??
            [];
        _loading = false;
        _stuck = _detectStuck();
      });
      _scrollToBottom();
    } catch (e) {
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  /// 检测卡在等待授权的任务：运行中 + 历史里有未完成的工具 part。
  /// 权限提醒是瞬时事件，断线/切后台可能错过且无法补发，只能提示中止。
  bool _detectStuck() {
    if (_state != '运行中' || _permission != null) return false;
    for (final m in _messages) {
      for (final p in m.parts) {
        if (p.type == 'tool' && p.state is Map) {
          final st = (p.state as Map)['status'];
          if (st == 'running' || st == 'pending') return true;
        }
      }
    }
    return false;
  }

  void _onEvent(Map<String, dynamic> ev) {
    final props = (ev['properties'] as Map?)?.cast<String, dynamic>() ?? {};
    final sid = props['sessionID'];
    if (sid != _sid) return;
    _lastEvent = DateTime.now();
    switch (ev['type']) {
      case 'message.created':
      case 'message.updated':
        _onMessageMeta(props);
        break;
      case 'message.part.updated':
        final part = props['part'];
        if (part is Map) {
          final p = Part.fromJson(part.cast<String, dynamic>());
          setState(() {
            _state = '运行中';
            _applyPart(p);
          });
        }
        break;
      // 新版 opencode 的流式增量：文字/思考按 delta 追加，updated 只在开头/结尾
      case 'message.part.delta':
        final pid = props['partID'];
        final mid = props['messageID'];
        final delta = props['delta'];
        if (pid is String && mid is String && delta is String && delta.isNotEmpty) {
          setState(() {
            _state = '运行中';
            _applyDelta(mid, pid, delta);
          });
        }
        break;
      case 'permission.asked':
      case 'permission.ask':
        setState(() {
          _permission = PermissionAsk.fromProps(props);
          _stuck = false;
        });
        break;
      case 'session.status':
        final st = props['status'];
        final t = st is Map ? st['type'] : null;
        if (t == 'busy') {
          setState(() => _state = '运行中');
        } else if (t == 'idle') {
          setState(() => _state = '空闲');
          _load();
        }
        break;
      case 'session.idle':
        setState(() {
          _state = '空闲';
          _stuck = false;
        });
        _load();
        break;
      case 'session.error':
        setState(() => _state = '出错');
        _load();
        break;
      default:
        break;
    }
  }

  /// 按 messageID 归组更新消息（同一消息的所有 part 合并进一个气泡）
  void _applyPart(Part part) {
    final mid = (part.messageID?.isNotEmpty ?? false) ? part.messageID : null;
    Message? target;
    int targetIdx = -1;
    for (var i = 0; i < _messages.length; i++) {
      if (_messages[i].id == mid ||
          (mid == null && _messages[i].parts.any((p) => p.id == part.id))) {
        target = _messages[i];
        targetIdx = i;
        break;
      }
    }
    if (target == null) {
      // 服务端回推的正式消息替换本地乐观气泡（按文本去重），避免重复
      final last = _messages.isNotEmpty ? _messages.last : null;
      if (last != null &&
          last.role == 'user' &&
          last.id.startsWith('local_') &&
          last.parts.length == 1 &&
          last.parts.first.type == 'text' &&
          (last.parts.first.text ?? '') == (part.text ?? '')) {
        final parts = List<Part>.from(last.parts);
        final pi = parts.indexWhere((p) => p.id == part.id);
        if (pi >= 0) {
          parts[pi] = part;
        } else {
          parts.add(part);
        }
        _messages = [
          ..._messages.take(_messages.length - 1),
          Message(id: mid ?? last.id, role: 'user', parts: parts, time: last.time),
        ];
        return;
      }
      // 新消息：role 由 message.created 事件保证（见 _onMessageMeta），兜底用 _lastRole
      _messages = [
        ..._messages,
        Message(id: mid ?? '', role: _lastRole(), parts: [part])
      ];
      return;
    }
    final parts = List<Part>.from(target.parts);
    final idx = parts.indexWhere((p) => p.id == part.id);
    if (idx >= 0) {
      parts[idx] = part;
    } else {
      // 乐观回显升级后本地 part 与服务端 part id 不同：
      // 同内容的本地 part 直接替换，避免同一输入渲染两行
      final li = parts.indexWhere((p) =>
          p.type == part.type &&
          (p.type != 'text' || (p.text ?? '') == (part.text ?? '')) &&
          (p.id?.startsWith('local_') ?? false));
      if (li >= 0) {
        parts[li] = part;
      } else {
        parts.add(part);
      }
    }
    _messages[targetIdx] =
        Message(id: target.id, role: target.role, parts: parts, time: target.time);
  }

  /// 流式增量：按 part 追加文本（reasoning/text 都走 delta）
  void _applyDelta(String mid, String pid, String delta) {
    final i = _messages.indexWhere((m) => m.id == mid);
    if (i < 0) {
      // delta 先于 message 元信息到达的兜底：先建一个临时消息
      _messages = [
        ..._messages,
        Message(
            id: mid, role: _lastRole(), parts: [
          Part(id: pid, type: 'text', text: delta)
        ])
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
      // 升级后的本地 part：直接在其上追加增量，避免重复
      final li = parts.indexWhere((p) =>
          (p.id?.startsWith('local_') ?? false) && p.type == 'text');
      if (li >= 0) {
        final p = parts[li];
        parts[li] = Part(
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
    }
    _messages[i] = Message(
        id: _messages[i].id,
        role: _messages[i].role,
        parts: parts,
        time: _messages[i].time);
  }

  /// message.created/updated 事件：记录消息 role，确保用户/助手消息在正确一侧
  void _onMessageMeta(Map<String, dynamic> props) {
    final info = props['info'];
    if (info is Map && info['id'] is String) {
      final id = info['id'] as String;
      final role = info['role'] as String? ?? 'assistant';
      setState(() {
        final i = _messages.indexWhere((m) => m.id == id);
        if (i >= 0) {
          final m = _messages[i];
          _messages[i] = Message(id: id, role: role, parts: m.parts, time: m.time);
        } else if (role == 'user') {
          // 用户消息回推：把本地乐观回显原地升级为正式消息，避免闪烁/重复
          final li = _messages.indexWhere((m) => m.id.startsWith('local_'));
          if (li >= 0) {
            final m = _messages[li];
            _messages[li] =
                Message(id: id, role: role, parts: m.parts, time: m.time);
          } else {
            _messages = [..._messages, Message(id: id, role: role, parts: [])];
          }
        } else {
          _messages = [..._messages, Message(id: id, role: role, parts: [])];
        }
      });
    }
  }

  String _lastRole() {
    if (_messages.isEmpty) return 'assistant';
    final last = _messages.last;
    return last.role == 'user' ? 'assistant' : 'user';
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      // reverse 列表：offset 0 = 最新消息在底部
      _scroll.animateTo(0,
          duration: const Duration(milliseconds: 150), curve: Curves.easeOut);
    });
  }

  // ---------- 发送 ----------

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _state == '运行中') return;
    if (!widget.app.wsAlive.value) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('连接已断开，正在重连，请稍后再发')));
      }
      return;
    }
    // 乐观回显：先把用户消息立刻上屏，不等电脑端回推
    final localId = 'local_${DateTime.now().millisecondsSinceEpoch}';
    final localPart = Part(id: '${localId}_t', type: 'text', text: text);
    setState(() {
      _input.clear();
      _state = '运行中';
      _messages = [
        ..._messages,
        Message(id: localId, role: 'user', parts: [localPart],
            time: DateTime.now().millisecondsSinceEpoch),
      ];
    });
    _scrollToBottom();
    final r = await widget.app.cmd(_did, 'POST', '/session/$_sid/prompt_async',
        {'parts': [{'type': 'text', 'text': text}]});
    if (r.ok && mounted) {
      setState(() => _error = null);
    }
    if (!r.ok && mounted) {
      setState(() {
        // 发送失败：回滚本地乐观气泡，避免留下发不出去的消息
        _messages = _messages.where((m) => m.id != localId).toList();
        _state = '空闲';
        _error = r.error;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('发送失败: ${r.error}')));
    }
  }

  Future<void> _abort() async {
    await widget.app.cmd(_did, 'POST', '/session/$_sid/abort');
    if (mounted) setState(() => _state = '空闲');
  }

  /// 点开卡住提示行：查询桌面端缓存的待审批权限，可补授权或中止
  Future<void> _openStuckPanel() async {
    final responded = await showStuckPanel(
      context,
      widget.app,
      widget.device,
      _sid,
      onAbort: () async {
        await _abort();
        if (mounted) setState(() => _stuck = false);
      },
    );
    if (responded && mounted) {
      setState(() {
        _stuck = false;
        _state = '空闲';
      });
    }
  }

  Future<void> _respond(String response) async {
    final p = _permission;
    if (p == null) return;
    setState(() {
      _permission = null;
      _stuck = false;
    });
    // question 工具：回答以文本形式提交（response 直接传答案）
    final body = {'response': response};
    final r = await widget.app.cmd(_did, 'POST',
        '/session/$_sid/permissions/${p.permissionId}', body);
    if (!r.ok && mounted) {
      final e = r.error ?? '';
      // 该权限已被处理（比如其他端已答、或已随会话重启失效）：视同已答复，不再报错
      final alreadyHandled = e.contains('Permission request not found') ||
          (e.contains('404') && e.contains('/permissions/') && !e.contains('('));
      setState(() => _error = alreadyHandled ? null : e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stateColor = switch (_state) {
      '运行中' => Colors.orange,
      '出错' => Colors.red,
      _ => Colors.green,
    };
    return Stack(
      children: [
        Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title.isEmpty ? '会话' : widget.title,
                style: const TextStyle(fontSize: 16)),
            Row(children: [
              Container(
                  width: 8, height: 8,
                  decoration: BoxDecoration(color: stateColor, shape: BoxShape.circle)),
              const SizedBox(width: 4),
              Text(_state, style: const TextStyle(fontSize: 11, color: Colors.grey)),
            const SizedBox(width: 6),
            ValueListenableBuilder<bool>(
              valueListenable: widget.app.wsAlive,
              builder: (_, alive, __) => alive
                  ? const SizedBox.shrink()
                  : const Text('重连中…',
                      style: TextStyle(fontSize: 11, color: Color(0xFF8C959F))),
            ),
            ]),
          ],
        ),
        actions: [
          if (_state == '运行中')
            TextButton(
              onPressed: _abort,
              child: const Text('中止', style: TextStyle(color: Colors.red)),
            ),
        ],
      ),
      body: Column(
        children: [
          if (_error != null)
            Container(
              width: double.infinity,
              color: const Color(0xFFFFF1F0),
              padding: const EdgeInsets.all(8),
              child: Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : Builder(builder: (ctx) {
                    // 回合级折叠：思考/工具聚合为胶囊行，放在最终回答上方
                    final (summaries, liveCur) = buildTurnSummariesLive(
                      _messages.length,
                      (i) => _messages[i].role,
                      (i) => _messages[i].parts,
                      (i) => _messages[i].parts.any((p) =>
                          (p.type == 'text' && (p.text ?? '').isNotEmpty) ||
                          p.type == 'reasoning' ||
                          p.type == 'tool'),
                    );
                    // 渲染项：摘要行或消息
                    var liveBody = false;
                    for (var i = _messages.length - 1; i >= 0; i--) {
                      final bm = _messages[i];
                      if (bm.role == 'assistant') {
                        liveBody = bm.parts.any((p) =>
                            p.type == 'text' && (p.text ?? '').isNotEmpty);
                        break;
                      }
                    }
                    // live 滚动框本次是否实际渲染（运行中 + 无正文 + 有过程）
                    final liveShown = _state == '运行中' &&
                        !liveBody &&
                        liveCur != null &&
                        liveCur.hasAny;
                    final render = <Object>[];
                    // 新版 opencode 把一次回复拆成多条 assistant 消息
                      // （每条一个 step）。同回合内连续 assistant 消息合并为一个气泡
                      // （turn 按回合编号：每组 assistant 归属其前面最近的 user 消息）
                      final mergeItems = <TurnMergeItem>[];
                      var turnKey = 'a0';
                      for (final m in _messages) {
                        if (m.role == 'user') turnKey = 'u:${m.id}';
                        mergeItems.add((
                          id: m.id,
                          role: m.role,
                          turn: turnKey,
                          parts: m.parts,
                          time: m.time,
                        ));
                      }
                      final merged = mergeTurnAssistantTexts(mergeItems);
                      for (var i = 0; i < _messages.length; i++) {
                        final s = summaries[i];
                        if (s != null &&
                            s.hasAny &&
                            !(liveShown && identical(s, liveCur))) {
                          // 回合最后一条有正文消息的时间（显示在胶囊行最右侧）
                          var lastTime = 0;
                          for (var j = i;
                              j < _messages.length &&
                                  _messages[j].role != 'user';
                              j++) {
                            if (_messages[j].parts.any((p) =>
                                p.type == 'text' &&
                                (p.text ?? '').isNotEmpty)) {
                              lastTime = _messages[j].time;
                            }
                          }
                          render.add(TurnSummaryRow(
                            summary: s,
                            trailingText:
                                lastTime > 0 ? fmtTime(lastTime) : null,
                            onTap: () => showTurnSummarySheet(context, s),
                          ));
                        }
                        // 被并入上一气泡的后续 step：跳过
                        if (i > 0 && identical(merged[i], merged[i - 1])) {
                          continue;
                        }
                        final bm = merged[i]!;
                        // 只有正文的新气泡才渲染；纯工具/思考消息不占行，
                        // 否则工具执行错误时会产生空行堆积（屏幕一片白）
                        if (!bm.parts.any((p) =>
                            p.type == 'text' && (p.text ?? '').isNotEmpty)) {
                          continue;
                        }
                        render.add(Message(
                            id: bm.id,
                            role: bm.role,
                            parts: bm.parts,
                            time: bm.time));
                      }
                    // 运行中：进行中回合的实时滚动日志框固定在最底部
                    // （仅当过程已开始、正文还没流出时展示；正文一来就收起为胶囊）
                    if (liveShown) {
                      render.add(TurnSummaryRow(
                        summary: liveCur,
                        live: true,
                        onTap: () => showTurnSummarySheet(context, liveCur),
                      ));
                    }
                    final showTyping = _state == '运行中' && render.isEmpty;
                    final lastAssistantId = _messages.isNotEmpty
                        ? _messages.lastWhere(
                            (m) => m.role == 'assistant',
                            orElse: () => _messages.last,
                          ).id
                        : '';
                    return ListView.builder(
                      controller: _scroll,
                      reverse: true, // 底部锚定：新消息/键盘弹出都不遮挡最新内容
                      padding: const EdgeInsets.all(14),
                      itemCount: render.length + (showTyping ? 1 : 0),
                      itemBuilder: (_, i) {
                        if (showTyping && i == 0) {
                          // 单一"正在思考"指示（运行中且尚无正文时）
                          return const Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: EdgeInsets.symmetric(vertical: 6),
                              child: Text('正在思考…',
                                  style: TextStyle(
                                      fontSize: 14, color: Color(0xFF8C959F))),
                            ),
                          );
                        }
                        final idx =
                            render.length - 1 - i + (showTyping ? 1 : 0);
                        final obj = render[idx];
                        if (obj is TurnSummaryRow) return obj;
                        final m = obj as Message;
                        return MessageBubble(
                            key: ValueKey('${m.id}_${m.role}'),
                            role: m.role,
                            parts: m.parts,
                            running:
                                m.id == lastAssistantId && _state == '运行中');
                      },
                    );
                  }),
          ),
          if (_stuck)
            InkWell(
              onTap: _openStuckPanel,
              child: Container(
                width: double.infinity,
                color: const Color(0xFFFFF8E1),
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: const Row(
                  children: [
                    Expanded(
                      child: Text('⚠️ 任务在等待授权，提醒可能已错过（点击处理）',
                          style:
                              TextStyle(fontSize: 12, color: Color(0xFF8A6D1A))),
                    ),
                    Icon(Icons.chevron_right,
                        size: 16, color: Color(0xFF8A6D1A)),
                  ],
                ),
              ),
            ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: Color(0xFFE1E4E8))),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      minLines: 1,
                      maxLines: 4,
                      // 运行中也保持可用（键盘不收起，可提前输入下一条）
                      decoration: const InputDecoration(
                        hintText: '给电脑上的 AI 下指令…',
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.all(Radius.circular(18))),
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                      ),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1F6FEB),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: const Color(0xFFB9C3CD),
                      disabledForegroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                    ),
                    onPressed: _state == '运行中' ? null : _send,
                    child: const Text('发送'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
        ),
        if (_permission != null)
          PermissionCard(
            permission: _permission!,
            keyboardInset: MediaQuery.of(context).viewInsets.bottom,
            onRespond: _respond,
          ),
        // 有展开的回答时，右侧悬浮「收起」按钮（长内容不用滑到底部）
        Positioned(
          right: 12,
          bottom: MediaQuery.of(context).viewInsets.bottom + 76,
          child: ValueListenableBuilder<int>(
            valueListenable: BubbleExpansion.count,
            builder: (_, c, __) => c > 0
                ? const FloatingActionButton.small(
                    heroTag: 'chat_collapse',
                    tooltip: '收起展开的回答',
                    backgroundColor: Color(0xFF57606A),
                    foregroundColor: Colors.white,
                    onPressed: BubbleExpansion.collapseAll,
                    child: Icon(Icons.unfold_less, size: 20),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }
}
