import 'dart:async';

import 'package:flutter/material.dart';

import '../api/protocol.dart';
import '../api/relay.dart';
import '../widgets/ai_consent.dart';
import '../widgets/message_bubble.dart';
import '../widgets/permission_card.dart';
import '../widgets/stuck_panel.dart';
import '../widgets/turn_summary.dart';
import 'chat_screen.dart';
import 'files_screen.dart';
import 'me_screen.dart';

/// 「运行」Tab：全局视图——实时显示桌面端 opencode 的运行现状（跨会话），
/// 可直接输入指令（发到当前会话），可切换/浏览电脑端工作目录。
class RunScreen extends StatefulWidget {
  final RelayApp app;
  const RunScreen({super.key, required this.app});

  @override
  State<RunScreen> createState() => _RunScreenState();
}

class _RunMsg {
  final String id;
  final String sessionId;
  String role;
  List<Part> parts;
  int time;
  _RunMsg({
    required this.id,
    required this.sessionId,
    required this.role,
    required this.parts,
    this.time = 0,
  });
}

class _RunScreenState extends State<RunScreen> {
  final List<_RunMsg> _items = [];
  final Map<String, String> _roles = {}; // messageID -> role
  final _input = TextEditingController();
  final _scroll = ScrollController();
  StreamSubscription<dynamic>? _sub;
  StreamSubscription<dynamic>? _recSub;

  String _state = '空闲';
  String? _error;
  bool _loading = true;
  DateTime _lastEvent = DateTime.now();
  Timer? _watchdog;
  Device? _device;
  String? _loadedDeviceId; // 当前已加载会话所属设备（设备切换时重置会话选择）

  // 引擎状态（工作目录等）
  String _agentDir = ''; // 展示用（可能跟随会话所属目录）
  String _serverDir = ''; // 引擎真实 cwd（/agent/status 返回）
  bool _dirStale = false; // 展示目录 ≠ 引擎真实目录时置位（新建会话前需先切换）
  String _selectedModel = ''; // 当前选中 "providerID/modelID"
  String _variant = ''; // 思考力度：从所选模型 variants 生成；空 = 用模型默认
  List<Map<String, dynamic>> _models = []; // 可用模型列表
  List<String> _variantKeys = []; // 当前模型的 variant 键（如 low/high/max）
  List<String> _variantLabels = []; // 对应中文（低/高/最高）

  // 会话（发送目标）
  List<Session> _sessions = [];
  Session? _current;

  PermissionAsk? _permission;
  bool _stuck = false; // 有任务卡在等待授权（提醒可能已错过）
  String? _otherBusy; // 其他会话正在运行（sessionID）
  bool _dirBusy = false;

  static const _maxItems = 500;

  Device? get _liveDevice {
    final id = _device?.id;
    if (id == null) return null;
    for (final d in widget.app.devices) {
      if (d.id == id) return d;
    }
    return _device;
  }

  @override
  void initState() {
    super.initState();
    _pickDevice();
    _load();
    _sub = widget.app.events.listen(_onEvent);
    _recSub = widget.app.reconnected.stream.listen((_) => _load());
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

  void _pickDevice() {
    final devices = widget.app.devices;
    final online = devices.where((d) => d.online).toList();
    _device = (online.isNotEmpty
        ? online.first
        : devices.isNotEmpty
            ? devices.first
            : null);
  }

  /// 拉取引擎状态 + 会话列表 + 运行中会话的历史消息（全局视图初始化）
  Future<void> _load() async {
    final device = _device;
    if (device == null) {
      // 无设备（重新配对中/未绑定）：停止转圈，显示等待设备状态
      if (mounted) setState(() => _loading = false);
      return;
    }
    if (!widget.app.wsAlive.value) await widget.app.connect();
    // 设备切换（重新配对/换电脑）后，旧设备上的会话在新设备不存在：
    // 重置会话选择，避免交互发到失效会话被报 session.error
    if (_loadedDeviceId != device.id) {
      _loadedDeviceId = device.id;
      _current = null;
      _sessions = [];
      _items.clear();
      _roles.clear();
      _otherBusy = null;
      _state = '空闲';
    }
    try {
      final r = await widget.app.cmd(device.id, 'GET', '/agent/status');
      if (r.ok && r.data is Map) {
        final d = r.data as Map<String, dynamic>;
        setState(() {
          _serverDir = d['dir'] as String? ?? '';
          if (!_dirStale) _agentDir = _serverDir;
        });
      }
      // 可用模型列表（模型选择器用）
      try {
        final rm = await widget.app.cmd(device.id, 'GET', '/agent/models');
        if (rm.ok && rm.data is List) {
          setState(() {
            _models = (rm.data as List).cast<Map<String, dynamic>>();
            _syncVariants();
          });
        }
      } catch (_) {}
      // 会话列表（发送目标 + 运行状态定位）
      final rl = await widget.app.cmd(device.id, 'GET', '/session');
      if (rl.ok && rl.data is List) {
        final list = (rl.data as List)
            .map((e) => Session.fromJson(e as Map<String, dynamic>))
            .toList()
          ..sort((a, b) => b.updated.compareTo(a.updated));
        setState(() {
          _sessions = list;
          if (_current == null && list.isNotEmpty) {
            _current = list.first;
            _syncSessionModel(_current);
          }
          _loading = false;
          _stuck = _detectStuck();
        });
      }
      // 当前会话的历史消息作为初始内容；其他会话 busy 时顶部提示
      if (_current != null) {
        await _seedSession(device.id, _current!.id);
      }
      final rs = await widget.app.cmd(device.id, 'GET', '/session/status');
      if (rs.ok && rs.data is Map) {
        final busy = (rs.data as Map<String, dynamic>)
            .entries
            .where((e) =>
                (e.value is Map && e.value['type'] == 'busy') ||
                e.value == 'busy')
            .map((e) => e.key)
            .toList();
        if (busy.isNotEmpty) {
          setState(() {
            if (_current != null && busy.contains(_current!.id)) {
              _state = '运行中';
            }
            _otherBusy = busy.firstWhere((s) => s != _current?.id,
                orElse: () => '');
            if (_otherBusy!.isEmpty) _otherBusy = null;
          });
        }
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 思考力度中文文案（opencode variant 键 → 中文）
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

  /// 按当前所选模型的 variants 同步思考档位；档位随模型变化（deepseek 为 low/high/max）
  void _syncVariants() {
    _variantKeys = [];
    _variantLabels = [];
    if (_selectedModel.isNotEmpty) {
      for (final m in _models) {
        final pid = (m['providerID'] ?? '').toString();
        final mid = (m['modelID'] ?? '').toString();
        if ('$pid/$mid' == _selectedModel) {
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
    // 若当前所选思考档位不在该模型支持范围内，回退到「默认」
    if (_variant.isNotEmpty && !_variantKeys.contains(_variant)) {
      _variant = '';
    }
  }

  /// 模型选择：bottom sheet + 搜索框 + 按 provider 分组
  Future<void> _openModelPicker() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => _ModelPickerSheet(
        models: _models,
        selected: _selectedModel,
      ),
    );
    if (picked != null && picked.isNotEmpty) {
      if (mounted) {
        setState(() {
          _selectedModel = picked;
          _syncVariants();
        });
      }
    }
  }

  /// 模型/思考力度改为手机端本机选择，切会话时不再跟随桌面端配置重置。
  void _syncSessionModel(Session? _) {}

  Future<void> _seedSession(String did, String sid) async {
    final r =
        await widget.app.cmd(did, 'GET', '/session/$sid/message?limit=30');
    if (!r.ok || r.data is! List) return;
    final msgs = (r.data as List)
        .map((e) => Message.fromJson(e as Map<String, dynamic>))
        .toList();
    if (msgs.isEmpty) return;
    setState(() {
      for (final m in msgs) {
        final key = '$sid:${m.id}';
        final item = _RunMsg(
            id: key,
            sessionId: sid,
            role: m.role,
            parts: m.parts,
            time: m.time);
        final i = _items.indexWhere((x) => x.id == key);
        if (i >= 0) {
          _items[i] = item;
        } else {
          _items.add(item);
        }
      }
      _trim();
    });
  }

  void _trim() {
    if (_items.length > _maxItems) {
      _items.removeRange(0, _items.length - _maxItems);
    }
  }

  /// 检测卡在等待授权的任务：运行中 + 存在未完成的工具 part
  bool _detectStuck() {
    if (_state != '运行中' || _permission != null) return false;
    for (final m in _items) {
      for (final p in m.parts) {
        if (p.type == 'tool' && p.state is Map) {
          final st = (p.state as Map)['status'];
          if (st == 'running' || st == 'pending') return true;
        }
      }
    }
    return false;
  }

  // ---------- 事件（聚焦当前会话；其他会话仅跟踪运行状态） ----------

  void _onEvent(Map<String, dynamic> ev) {
    final props = (ev['properties'] as Map?)?.cast<String, dynamic>() ?? {};
    final sid = props['sessionID'] as String? ?? '';
    _lastEvent = DateTime.now();
    final cur = _current;
    final isCur = cur == null || sid == cur.id;
    switch (ev['type']) {
      case 'message.created':
      case 'message.updated':
        if (!isCur) break;
        final info = props['info'];
        if (info is Map && info['id'] is String) {
          final mid = info['id'] as String;
          final role = info['role'] as String? ?? 'assistant';
          setState(() {
            _roles[mid] = role;
            final key = '$sid:$mid';
            final i = _items.indexWhere((x) => x.id == key);
            if (i >= 0) {
              _items[i].role = role;
            } else if (role == 'user') {
              // 用户消息回推：把本地乐观回显原地升级为正式消息，避免闪烁/重复
              final li = _items.indexWhere(
                  (x) => x.sessionId == sid && x.id.contains(':local_'));
              if (li >= 0) {
                _items[li] = _RunMsg(
                    id: key,
                    sessionId: sid,
                    role: role,
                    parts: _items[li].parts,
                    time: _items[li].time);
              } else {
                _items.add(_RunMsg(
                    id: key, sessionId: sid, role: role, parts: const []));
              }
            } else {
              _items.add(_RunMsg(
                  id: key, sessionId: sid, role: role, parts: const []));
            }
            _trim();
          });
        }
        break;
      case 'message.part.updated':
        if (!isCur) break;
        final part = props['part'];
        if (part is Map) {
          setState(() {
            _state = '运行中';
            _applyPart(Part.fromJson(part.cast<String, dynamic>()), sid);
          });
        }
        break;
      // 新版 opencode 的流式增量：文字/思考按 delta 追加
      case 'message.part.delta':
        if (!isCur) break;
        final pid = props['partID'];
        final mid = props['messageID'];
        final delta = props['delta'];
        if (pid is String &&
            mid is String &&
            delta is String &&
            delta.isNotEmpty) {
          setState(() {
            _state = '运行中';
            _applyDelta(mid, pid, delta, sid);
          });
        }
        break;
      case 'permission.asked':
      case 'permission.ask':
        if (!isCur) break;
        setState(() {
          _permission = PermissionAsk.fromProps(props);
          _stuck = false;
        });
        break;
      case 'session.status':
        final st = props['status'];
        final t = st is Map ? st['type'] : null;
        if (isCur) {
          setState(() {
            _state = t == 'busy' ? '运行中' : t == 'idle' ? '空闲' : '出错';
          });
        } else if (t == 'busy' || t == 'idle') {
          setState(() {
            if (t == 'busy') {
              _otherBusy = sid;
            } else if (_otherBusy == sid) {
              _otherBusy = null;
            }
          });
        }
        break;
      case 'session.idle':
        if (isCur) {
          setState(() {
            _state = '空闲';
            _stuck = false;
          });
        } else {
          setState(() {
            if (_otherBusy == sid) _otherBusy = null;
          });
        }
        break;
      case 'session.error':
        if (isCur) setState(() => _state = '出错');
        break;
      case 'device.list':
      case 'device.online':
        // 设备集合变化（配对/解绑/上下线）：重选设备，避免指令发到旧 deviceID
        final before = _device?.id;
        _pickDevice();
        if (ev['type'] == 'device.list') {
          _load();
        } else if (_device?.id != before) {
          _load();
        } else {
          setState(() {});
        }
        break;      default:
        break;
    }
  }

  void _applyPart(Part part, String sid) {
    final mid = part.messageID ?? '';
    final key = '$sid:$mid';
    final i = _items.indexWhere((x) => x.id == key);
    if (i >= 0) {
      final parts = List<Part>.from(_items[i].parts);
      final pi = parts.indexWhere((p) => p.id == part.id);
      if (pi >= 0) {
        parts[pi] = part;
      } else {
        // 乐观回显升级后本地 part 与服务端 part id 不同：按内容替换避免重复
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
      _items[i].parts = parts;
    } else {
      _items.add(_RunMsg(
          id: key,
          sessionId: sid,
          role: _roles[mid] ?? 'assistant',
          parts: [part]));
      _items.sort((a, b) => a.time.compareTo(b.time));
      _trim();
    }
  }

  /// 流式增量：按 part 追加文本（reasoning/text 都走 delta）
  void _applyDelta(String mid, String pid, String delta, String sid) {
    final key = '$sid:$mid';
    final i = _items.indexWhere((x) => x.id == key);
    if (i < 0) {
      _items.add(_RunMsg(
          id: key,
          sessionId: sid,
          role: _roles[mid] ?? 'assistant',
          parts: [Part(id: pid, type: 'text', text: delta)]));
      _items.sort((a, b) => a.time.compareTo(b.time));
      _trim();
      return;
    }
    final parts = List<Part>.from(_items[i].parts);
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
    _items[i].parts = parts;
  }

  // ---------- 发送（乐观回显，发到当前会话） ----------

  Future<Session> _ensureSession() async {
    final cur = _current;
    if (cur != null) return cur;
    final device = _liveDevice;
    if (device == null) throw ApiError('无可用设备');
    // 新建基于目录段所示工作目录：展示目录与引擎不一致时先切换
    if (_dirStale && _agentDir != _serverDir) {
      final ok = await _setDir(_agentDir);
      if (!ok) throw ApiError('切换工作目录失败: $_agentDir');
    }
    final r =
        await widget.app.cmd(device.id, 'POST', '/session', {'title': '手机新会话'});
    if (!r.ok) throw ApiError(r.error ?? '新建会话失败');
    final s = Session.fromJson(r.data as Map<String, dynamic>);
    if (mounted) {
      setState(() {
        _current = s;
        _sessions = [s, ..._sessions];
      });
      _syncSessionModel(s);
    }
    return s;
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _state == '运行中') return;
    // 隐私合规：发送数据前征询用户同意（Guideline 5.1.1/5.1.2）。
    // 放在设备检查之前，确保审核员未配对设备时也能看到该同意弹窗。
    final consented = await ensureAiDataConsent(context);
    if (!consented) return;
    final device = _liveDevice;
    if (device == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('尚未连接电脑设备，请先在「设备」页完成配对')));
      }
      return;
    }
    if (!widget.app.wsAlive.value) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('连接已断开，正在重连，请稍后再发')));
      }
      return;
    }
    Session session;
    try {
      session = await _ensureSession();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
      return;
    }
    // 乐观回显
    final localId = 'local_${DateTime.now().millisecondsSinceEpoch}';
    final localPart = Part(id: '${localId}_t', type: 'text', text: text);
    final key = '${session.id}:$localId';
    setState(() {
      _input.clear();
      _state = '运行中';
      _items.add(_RunMsg(
          id: key,
          sessionId: session.id,
          role: 'user',
          parts: [localPart],
          time: DateTime.now().millisecondsSinceEpoch));
      _trim();
    });
    _scrollToBottom();
    final body = <String, dynamic>{
      'parts': [
        {'type': 'text', 'text': text}
      ],
    };
    if (_selectedModel.isNotEmpty) {
      final parts = _selectedModel.split('/');
      if (parts.length == 2) {
        final model = {
          'providerID': parts[0],
          'modelID': parts[1],
        };
        // 思考力度由用户在手机端选择（off/low/high/max），随消息下发
        if (_variant.isNotEmpty) {
          model['variant'] = _variant;
        }
        body['model'] = model;
      }
    }
    final r = await widget.app
        .cmd(device.id, 'POST', '/session/${session.id}/prompt_async', body);
    if (!r.ok && mounted) {
      setState(() {
        _items.removeWhere((x) => x.id == key);
        _state = '空闲';
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('发送失败: ${r.error}')));
    }
  }

  Future<void> _abort() async {
    final device = _liveDevice;
    if (device == null) return;
    await widget.app.cmd(device.id, 'POST', '/session/abort');
    if (mounted) setState(() => _state = '空闲');
  }

  /// 点开卡住提示行：查询桌面端缓存的待审批权限，可补授权或中止
  Future<void> _openStuckPanel() async {
    final device = _liveDevice;
    if (device == null) return;
    final sid = _current?.id ?? '';
    if (sid.isEmpty) return;
    final responded = await showStuckPanel(
      context,
      widget.app,
      device,
      sid,
      onAbort: () async {
        await _abort();
        if (mounted) {
          setState(() {
            _stuck = false;
          });
        }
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
    final device = _liveDevice;
    if (p == null || device == null) return;
    setState(() {
      _permission = null;
      _stuck = false;
    });
    final r = await widget.app.cmd(
        device.id,
        'POST',
        '/session/${p.sessionId}/permissions/${p.permissionId}',
        {'response': response});
    if (!r.ok && mounted) {
      final e = r.error ?? '';
      // 该权限已被处理（比如其他端已答、或已随会话重启失效）：视同已答复，不再报错
      final alreadyHandled = e.contains('Permission request not found') ||
          (e.contains('404') && e.contains('/permissions/') && !e.contains('('));
      setState(() => _error = alreadyHandled ? null : e);
    }
  }

  // ---------- 会话切换 ----------

  /// 在当前目录下新建会话：设为发送目标并重建记录（不跳转页面）
  Future<void> _newSession() async {
    final device = _liveDevice;
    if (device == null) return;
    try {
      // 新建基于目录段所示工作目录：展示目录与引擎不一致时先切换
      if (_dirStale && _agentDir != _serverDir) {
        final ok = await _setDir(_agentDir);
        if (!ok) return;
      }
      final r = await widget.app
          .cmd(device.id, 'POST', '/session', {'title': '手机新会话'});
      if (!r.ok) throw ApiError(r.error ?? '新建失败');
      final s = Session.fromJson(r.data as Map<String, dynamic>);
      if (!mounted) return;
      setState(() {
        _current = s;
        _sessions = [s, ..._sessions];
        _items.clear();
        _roles.clear();
        _state = '空闲';
        _stuck = false;
        _otherBusy = null;
      });
      _syncSessionModel(s);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  /// 进入某个已有会话的聊天模式
  Future<void> _openSessionChat(Session s) async {
    final device = _liveDevice;
    if (device == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => ChatScreen(
              app: widget.app, device: device, session: s, title: s.title)),
    );
    _load();
  }

  /// 按目录分组（一级目录 → 二级会话），目录按最近使用排序
  List<(String, List<Session>)> get _dirGroups {
    final groups = <String, List<Session>>{};
    for (final s in _sessions) {
      final d = s.directory.isEmpty ? '(未指定目录)' : s.directory;
      (groups[d] ??= []).add(s);
    }
    final es = groups.entries.toList()
      ..sort((a, b) {
        final ua = a.value.first.updated, ub = b.value.first.updated;
        return ub.compareTo(ua);
      });
    return [for (final e in es) (e.key, e.value)];
  }

  Future<void> _pickSession() async {
    final device = _liveDevice;
    if (device == null) return;
    final picked = await showModalBottomSheet<_PickResult>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _SessionPickerSheet(
        groups: _dirGroups,
        initialDir: _current?.directory ?? _agentDir,
        onPick: (s, enterChat) => Navigator.pop(ctx, _PickResult(s, enterChat: enterChat)),
        onCreate: () async {
          Navigator.pop(ctx);
          await _newSession();
        },
      ),
    );
    if (picked == null || !mounted) return;
    if (picked.enterChat) {
      // 目录段跟随会话所属目录（进入聊天同样保持一致）
      final sd = picked.session.directory;
      setState(() {
        if (sd.isNotEmpty && sd != _serverDir) {
          _agentDir = sd;
          _dirStale = true;
        } else {
          _dirStale = false;
        }
      });
      await _openSessionChat(picked.session);
    } else {
      // 切换发送目标：重建当前会话记录；目录段跟随会话所属目录（避免错配）
      setState(() {
        _current = picked.session;
        _items.clear();
        _roles.clear();
        _stuck = false;
        _otherBusy = null;
        _state = '空闲';
        final sd = picked.session.directory;
        if (sd.isNotEmpty && sd != _serverDir) {
          _agentDir = sd;
          _dirStale = true;
        } else {
          _dirStale = false;
        }
      });
      _syncSessionModel(picked.session);
      final device = _liveDevice;
      if (device != null) await _seedSession(device.id, picked.session.id);
    }
  }

  // ---------- 工作目录选择 ----------

  Future<void> _openDirPicker() async {
    final device = _liveDevice;
    if (device == null || _dirBusy) return;
    _dirBusy = true;
    try {
      final picked = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _DirPickerSheet(
          app: widget.app,
          device: device,
          startPath: _agentDir,
        ),
      );
      if (picked != null && mounted) {
        await _setDir(picked);
      }
    } finally {
      _dirBusy = false;
    }
  }

  Future<bool> _setDir(String dir) async {
    final device = _liveDevice;
    if (device == null) return false;
    final r =
        await widget.app.cmd(device.id, 'POST', '/agent/dir', {'dir': dir});
    if (!r.ok) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('切换失败: ${r.error}')));
      }
      return false;
    }
    if (mounted) {
      setState(() {
        _serverDir = dir;
        _agentDir = dir;
        _dirStale = false;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('工作目录已切换: $dir')));
    }
    return true;
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(0,
          duration: const Duration(milliseconds: 120), curve: Curves.easeOut);
    });
  }

  // ---------- 渲染 ----------

  @override
  Widget build(BuildContext context) {
    final device = _liveDevice;
    final stateColor = switch (_state) {
      '运行中' => Colors.orange,
      '出错' => Colors.red,
      _ => Colors.green,
    };
    return Stack(
      children: [
        Scaffold(
          body: Column(
            children: [
              // 顶部：一行小字状态（opencode 状态 + 工作目录），不占空间
              SafeArea(
                bottom: false,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                  decoration: const BoxDecoration(
                    border:
                        Border(bottom: BorderSide(color: Color(0xFFF0F1F3))),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                            color: stateColor, shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 5),
                              GestureDetector(
                                onTap: _openModelPicker,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 2),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(
                                            maxWidth: 50),
                                        child: Text(
                                          _selectedModel.isEmpty
                                              ? '选模型'
                                              : _selectedModel.split('/').last,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                              fontSize: 11,
                                              color: Color(0xFF1F6FEB)),
                                        ),
                                      ),
                                      const Icon(Icons.arrow_drop_down,
                                          size: 14,
                                          color: Color(0xFF1F6FEB)),
                                    ],
                                  ),
                                ),
                              ),
                              PopupMenuButton<String>(
                          onSelected: (v) => setState(() => _variant = v),
                          itemBuilder: (_) => [
                            const PopupMenuItem(
                                value: '',
                                child: Text('思考: 默认',
                                    style: TextStyle(fontSize: 12))),
                            for (var i = 0; i < _variantKeys.length; i++)
                              PopupMenuItem(
                                  value: _variantKeys[i],
                                  child: Text('思考: ${_variantLabels[i]}',
                                      style: const TextStyle(fontSize: 12))),
                          ],
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Text('思考', style: TextStyle(fontSize: 11, color: Color(0xFF57606A))),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 40),
                                  child: Text(
                                    _variant.isEmpty ? '默认' : _variantCn(_variant),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 11,
                                        color: Color(0xFF1F6FEB)),
                                  ),
                                ),
                                 const Icon(Icons.arrow_drop_down,
                                     size: 14, color: Color(0xFF1F6FEB)),
                               ],
                              ),
                            ),
                          ),
                      if (device != null && !device.online)
                        const Icon(Icons.wifi_off, size: 13, color: Colors.red),
                      const Spacer(),
                      if (widget.app.devices.length > 1)
                        PopupMenuButton<String>(
                          tooltip: '切换设备',
                          padding: EdgeInsets.zero,
                          constraints:
                              const BoxConstraints(minWidth: 36, minHeight: 36),
                          iconSize: 16,
                          onSelected: (id) {
                            setState(() {
                              _device = widget.app.devices
                                  .firstWhere((d) => d.id == id);
                              _current = null;
                              _items.clear();
                              _loading = true;
                            });
                            _load();
                          },
                          itemBuilder: (_) => [
                            for (final d in widget.app.devices)
                              PopupMenuItem(
                                value: d.id,
                                child: Row(children: [
                                  Icon(
                                      d.online
                                          ? Icons.desktop_mac
                                          : Icons.desktop_mac_outlined,
                                      size: 16,
                                      color: d.online
                                          ? Colors.green
                                          : Colors.grey),
                                  const SizedBox(width: 8),
                                  Text(d.name,
                                      style: TextStyle(
                                          fontSize: 13,
                                          color: d.online
                                              ? null
                                              : Colors.grey)),
                                ]),
                              ),
                          ],
                        ),
                      IconButton(
                        tooltip: '浏览电脑文件',
                        icon: const Icon(Icons.folder_open_outlined, size: 16),
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 34, minHeight: 34),
                        onPressed: device == null || !device.online
                            ? null
                            : () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => FilesScreen(
                                      app: widget.app,
                                      device: device,
                                      startPath: _agentDir,
                                    ),
                                  ),
                                ),
                      ),
                      IconButton(
                        tooltip: '刷新',
                        icon: const Icon(Icons.refresh, size: 16),
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 34, minHeight: 34),
                        onPressed: _load,
                      ),
                      IconButton(
                        tooltip: '设置',
                        icon: const Icon(Icons.settings_outlined, size: 16),
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 34, minHeight: 34),
                        onPressed: () => showModalBottomSheet<void>(
                          context: context,
                          isScrollControlled: true,
                          backgroundColor: Colors.white,
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.vertical(
                                top: Radius.circular(16)),
                          ),
                          builder: (_) => SizedBox(
                            height:
                                MediaQuery.of(context).size.height * 0.88,
                            child: MeScreen(app: widget.app),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_error != null)
                Container(
                  width: double.infinity,
                  color: const Color(0xFFFFF1F0),
                  padding: const EdgeInsets.all(8),
                  child: Text(_error!,
                      style: const TextStyle(color: Colors.red, fontSize: 12)),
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
                              style: TextStyle(
                                  fontSize: 12, color: Color(0xFF8A6D1A))),
                        ),
                        Icon(Icons.chevron_right,
                            size: 16, color: Color(0xFF8A6D1A)),
                      ],
                    ),
                  ),
                ),
              if (_otherBusy != null)
                InkWell(
                  onTap: () async {
                    final device = _liveDevice;
                    if (device == null) return;
                    final s = _sessions
                        .where((x) => x.id == _otherBusy)
                        .toList();
                    if (s.isEmpty) return;
                    setState(() {
                      _current = s.first;
                      _items.clear();
                      _roles.clear();
                      _stuck = false;
                      _otherBusy = null;
                      _state = '运行中';
                      final sd = s.first.directory;
                      if (sd.isNotEmpty && sd != _serverDir) {
                        _agentDir = sd;
                        _dirStale = true;
                      } else {
                        _dirStale = false;
                      }
                    });
                    _syncSessionModel(s.first);
                    await _seedSession(device.id, s.first.id);
                  },
                  child: Container(
                    width: double.infinity,
                    color: const Color(0xFFEAF2FF),
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                    child: const Row(
                      children: [
                        Expanded(
                          child: Text('⚡ 其他会话正在运行，点击查看',
                              style: TextStyle(
                                  fontSize: 12, color: Color(0xFF1F6FEB))),
                        ),
                        Icon(Icons.chevron_right,
                            size: 16, color: Color(0xFF1F6FEB)),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _items.isEmpty && _state != '运行中'
                        ? Center(
                            child: Text(
                              device == null ? '等待设备上线…' : '暂无运行内容，发条指令试试',
                              style: const TextStyle(
                                  color: Colors.grey, fontSize: 13),
                            ),
                          )
                        : Builder(builder: (ctx) {
                            // 回合级折叠：思考/工具聚合为胶囊行
                            final (summaries, liveCur) = buildTurnSummariesLive(
                              _items.length,
                              (i) => _items[i].role,
                              (i) => _items[i].parts,
                              (i) => _items[i].parts.any((p) =>
                                  (p.type == 'text' &&
                                      (p.text ?? '').isNotEmpty) ||
                                  p.type == 'reasoning' ||
                                  p.type == 'tool'),
                            );
                            // live 滚动框本次是否实际渲染（运行中 + 无正文 + 有过程）
                            var liveBody = false;
                            for (var i = _items.length - 1; i >= 0; i--) {
                              final bm = _items[i];
                              if (bm.role == 'assistant') {
                                liveBody = bm.parts.any((p) =>
                                    p.type == 'text' &&
                                    (p.text ?? '').isNotEmpty);
                                break;
                              }
                            }
                            final liveShown = _state == '运行中' &&
                                !liveBody &&
                                liveCur != null &&
                                liveCur.hasAny;
                            final render = <Object>[];
                            // 新版 opencode 把一次回复拆成多条 assistant 消息
                            // （每条一个 step）。同回合内连续 assistant 消息合并为一个气泡
                            // （turn 同回合：user 消息开新回合）
                            final mergeItems = <TurnMergeItem>[];
                            var turnKey = 'a0';
                            for (final it in _items) {
                              if (it.role == 'user') turnKey = 'u:${it.id}';
                              mergeItems.add((
                                id: it.id,
                                role: it.role,
                                turn: '${it.sessionId}|$turnKey',
                                parts: it.parts,
                                time: it.time,
                              ));
                            }
                            final merged = mergeTurnAssistantTexts(mergeItems);
                            for (var i = 0; i < _items.length; i++) {
                              final m = _items[i];
                              final s = summaries[i];
                              if (s != null &&
                                  s.hasAny &&
                                  !(liveShown && identical(s, liveCur))) {
                                // 回合最后一条有正文消息的时间（最右侧）
                                var lastTime = 0;
                                for (var j = i;
                                    j < _items.length &&
                                        _items[j].role != 'user';
                                    j++) {
                                  if (_items[j].parts.any((p) =>
                                      p.type == 'text' &&
                                      (p.text ?? '').isNotEmpty)) {
                                    lastTime = _items[j].time;
                                  }
                                }
                                // 会话标签与思考/工具胶囊同一行，标签最左
                                render.add(TurnSummaryRow(
                                  summary: s,
                                  trailingText: lastTime > 0
                                      ? fmtTime(lastTime)
                                      : null,
                                  onTap: () =>
                                      showTurnSummarySheet(context, s),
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
                                  p.type == 'text' &&
                                  (p.text ?? '').isNotEmpty)) {
                                continue;
                              }
                              render.add(_RunMsg(
                                  id: bm.id,
                                  sessionId: m.sessionId,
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
                                onTap: () =>
                                    showTurnSummarySheet(context, liveCur),
                              ));
                            }
                            final showTyping =
                                _state == '运行中' && render.isEmpty;
                            return ListView.builder(
                              controller: _scroll,
                              reverse: true,
                              padding: const EdgeInsets.all(14),
                              itemCount:
                                  render.length + (showTyping ? 1 : 0),
                              itemBuilder: (_, i) {
                                if (showTyping && i == 0) {
                                  return const Align(
                                    alignment: Alignment.centerLeft,
                                    child: Padding(
                                      padding:
                                          EdgeInsets.symmetric(vertical: 6),
                                      child: Text('正在思考…',
                                          style: TextStyle(
                                              fontSize: 14,
                                              color: Color(0xFF8C959F))),
                                    ),
                                  );
                                }
                                final idx = render.length -
                                    1 -
                                    i +
                                    (showTyping ? 1 : 0);
                                final obj = render[idx];
                                if (obj is TurnSummaryRow) return obj;
                                final m = obj as _RunMsg;
                                return _RunItemView(
                                  item: m,
                                  running: _state == '运行中' &&
                                      m.id == _items.last.id &&
                                      m.role == 'assistant',
                                );
                              },
                            );
                          }),
              ),
              SafeArea(
                top: false,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                  decoration: const BoxDecoration(
                    border: Border(top: BorderSide(color: Color(0xFFE1E4E8))),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 新建 + 目录·会话 双段：输入框上方一行（新建放最左，远离发送按钮防误触）
                      Row(
                        children: [
                          TextButton.icon(
                            onPressed: _newSession,
                            icon: const Icon(Icons.add,
                                size: 15, color: Color(0xFF1F6FEB)),
                            label: const Text('新建',
                                style: TextStyle(
                                    fontSize: 11, color: Color(0xFF1F6FEB))),
                            style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 0),
                                minimumSize: Size.zero,
                                tapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Container(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF2F6FF),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: const Color(0xFFDCE7FF)),
                              ),
                              child: Row(
                                children: [
                                  Flexible(
                                    child: _SegTap(
                                      icon: Icons.folder_outlined,
                                      label: '目录',
                                      value: _dirName(_agentDir),
                                      onTap: _openDirPicker,
                                    ),
                                  ),
                                  Container(
                                      width: 1,
                                      height: 20,
                                      color: const Color(0xFFDCE7FF)),
                                  Flexible(
                                    child: _SegTap(
                                      icon: _current == null
                                          ? Icons.add_circle_outline
                                          : Icons.chat_bubble_outline,
                                      label: '会话',
                                      value: _current == null
                                          ? '新建会话'
                                          : (_current!.title.isEmpty
                                              ? '未命名会话'
                                              : _current!.title),
                                      onTap: _pickSession,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _input,
                              minLines: 1,
                              maxLines: 4,
                              decoration: const InputDecoration(
                                hintText: '给电脑上的 AI 下指令…',
                                border: OutlineInputBorder(
                                    borderRadius:
                                        BorderRadius.all(Radius.circular(18))),
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 14, vertical: 9),
                              ),
                              onSubmitted: (_) => _send(),
                            ),
                          ),
                          const SizedBox(width: 8),
                          // 空闲=发送；运行中=停止（点击中止任务）
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _state == '运行中'
                                  ? const Color(0xFFCF222E)
                                  : const Color(0xFF1F6FEB),
                              foregroundColor: Colors.white,
                              disabledBackgroundColor: const Color(0xFFB9C3CD),
                              disabledForegroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 18, vertical: 12),
                            ),
                            onPressed: _state == '运行中' ? _abort : _send,
                            child: _state == '运行中'
                                ? const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.stop, size: 16),
                                      SizedBox(width: 4),
                                      Text('停止'),
                                    ],
                                  )
                                : const Text('发送'),
                          ),
                        ],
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
          bottom: MediaQuery.of(context).viewInsets.bottom + 120,
          child: ValueListenableBuilder<int>(
            valueListenable: BubbleExpansion.count,
            builder: (_, c, __) => c > 0
                ? const FloatingActionButton.small(
                    heroTag: 'run_collapse',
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

/// 会话选择器：目录可折叠分组（点击目录头展开/收起会话列表）
class _SessionPickerSheet extends StatefulWidget {
  final List<(String, List<Session>)> groups;
  final String initialDir;
  final void Function(Session s, bool enterChat) onPick;
  final VoidCallback onCreate;
  const _SessionPickerSheet({
    required this.groups,
    required this.initialDir,
    required this.onPick,
    required this.onCreate,
  });

  @override
  State<_SessionPickerSheet> createState() => _SessionPickerSheetState();
}

class _SessionPickerSheetState extends State<_SessionPickerSheet> {
  late final Set<String> _expanded;

  @override
  void initState() {
    super.initState();
    // 默认展开当前会话所属目录
    _expanded = {widget.initialDir};
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('发送到会话 · 按工作目录分组',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.add,
                        size: 18, color: Color(0xFF1F6FEB)),
                    title: const Text('新建会话（当前目录）',
                        style: TextStyle(color: Color(0xFF1F6FEB))),
                    onTap: widget.onCreate,
                  ),
                  for (final (dir, sessions) in widget.groups) ...[
                    // ---- 一级：工作目录（可点击折叠/展开） ----
                    InkWell(
                      onTap: () => setState(() {
                        if (_expanded.contains(dir)) {
                          _expanded.remove(dir);
                        } else {
                          _expanded.add(dir);
                        }
                      }),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 12, 2),
                        child: Row(
                          children: [
                            const Icon(Icons.folder_outlined,
                                size: 15, color: Color(0xFF57606A)),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                dir,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF24292F)),
                              ),
                            ),
                            Text('${sessions.length} 个会话',
                                style: const TextStyle(
                                    fontSize: 11, color: Color(0xFF57606A))),
                            Icon(
                              _expanded.contains(dir)
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                              size: 18,
                              color: const Color(0xFF57606A),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // ---- 二级：目录下会话（展开时显示） ----
                    if (_expanded.contains(dir))
                      for (final s in sessions)
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.only(left: 40),
                          leading:
                              const Icon(Icons.chat_bubble_outline, size: 18),
                          title: Text(s.title.isEmpty ? '未命名会话' : s.title,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          onTap: () => widget.onPick(s, false),
                          trailing: IconButton(
                            tooltip: '进入聊天',
                            icon: const Icon(Icons.forum_outlined,
                                size: 18, color: Color(0xFF1F6FEB)),
                            onPressed: () => widget.onPick(s, true),
                          ),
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

/// 会话选择结果：仅作为发送目标，或直接进入聊天模式
class _PickResult {
  final Session session;
  final bool enterChat;
  const _PickResult(this.session, {this.enterChat = false});
}

/// 「目录 · 会话」双段控钮的一段：小标签 + 值，点击进入对应选择器
class _SegTap extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final VoidCallback onTap;
  const _SegTap({
    required this.icon,
    required this.label,
    required this.value,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label,
                      style: const TextStyle(
                          fontSize: 10.5, color: Color(0xFF8C959F))),
                  const SizedBox(width: 4),
                  Icon(icon, size: 13, color: const Color(0xFF1F6FEB)),
                  const SizedBox(width: 3),
                  Flexible(
                    child: Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 11, color: Color(0xFF1F6FEB)),
                    ),
                  ),
                  const Icon(Icons.arrow_drop_down,
                      size: 13, color: Color(0xFF1F6FEB)),
                ],
              ),
            ),
    );
  }
}

/// 目录路径取末段显示（如 /a/b/c → c）
String _dirName(String dir) {
  final s = dir.trim();
  if (s.isEmpty) return '未选择';
  final segs = s.split(RegExp(r'[/\\]')).where((x) => x.isNotEmpty).toList();
  return segs.isEmpty ? s : segs.last;
}

/// 单条运行消息：气泡（复用聊天气泡组件；会话标签在回合摘要行）
class _RunItemView extends StatelessWidget {
  final _RunMsg item;
  final bool running;
  const _RunItemView({required this.item, required this.running});

  @override
  Widget build(BuildContext context) {
    return MessageBubble(
      role: item.role,
      parts: item.parts,
      running: running,
    );
  }
}

/// 工作目录浏览器：列出电脑端目录，选择后返回路径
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

  void _goUp() {
    if (_parent.isEmpty) return;
    _path = _parent;
    _load();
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
                  onPressed: _parent.isEmpty ? null : _goUp,
                ),
                Expanded(
                  child: Text(_path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 13, color: Color(0xFF57606A))),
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
            child: Text('点击文件夹进入浏览，最后点「选择此目录」完成切换',
                style: TextStyle(fontSize: 11, color: Color(0xFF8C959F))),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(_error!,
                            style: const TextStyle(
                                color: Colors.red, fontSize: 13)),
                      )
                    : ListView.builder(
                        itemCount: _dirs.length,
                        itemBuilder: (_, i) {
                          final d = _dirs[i];
                          final path = d['path'] ?? '';
                          return ListTile(
                            dense: true,
                            leading: const Icon(Icons.folder_outlined,
                                size: 18, color: Color(0xFF8C959F)),
                            title: Text(d['name'] ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13)),
                            subtitle: Text(path,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 10, color: Color(0xFF8C959F))),
                            // 点击进入子目录（逐级展开），最后点「选择此目录」完成切换
                            onTap: () {
                              _path = path;
                              _load();
                            },
                            trailing: const Icon(Icons.chevron_right,
                                size: 18, color: Color(0xFFB9C3CD)),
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

/// 模型选择 bottom sheet：搜索框 + 按 provider 分组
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
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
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
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: grouped.isEmpty
                  ? const Center(
                      child: Text('无匹配模型',
                          style: TextStyle(color: Colors.grey, fontSize: 12)))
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
                                    color: Color(0xFF57606A))),
                          ),
                          for (final m in entry.value)
                            ListTile(
                              dense: true,
                              title: Text(
                                  (m['name'] ?? m['modelID'] ?? '').toString(),
                                  style: const TextStyle(fontSize: 13)),
                              subtitle: Text(
                                  (m['modelID'] ?? '').toString(),
                                  style: const TextStyle(
                                      fontSize: 11, color: Color(0xFF9AA1AC))),
                              trailing: widget.selected ==
                                      '${m['providerID']}/${m['modelID']}'
                                  ? const Icon(Icons.check,
                                      color: Color(0xFF1F6FEB), size: 18)
                                  : null,
                              onTap: () => Navigator.pop(
                                  context, '${m['providerID']}/${m['modelID']}'),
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
