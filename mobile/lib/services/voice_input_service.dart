import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:record/record.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

enum VoicePhase { idle, connecting, recording, finishing }

/// 语音转写会话：采集 PCM 16kHz/16bit/单声道 → Relay WS → 千问实时语音（仅转写）。
class VoiceInputService {
  final String relayUrl;
  final String token;
  final void Function(VoicePhase phase)? onPhase;
  final void Function(String partial)? onPartial;
  final void Function(String finalText)? onFinal;
  final void Function(String message)? onError;

  static const int maxSeconds = 60;
  static const Duration _readyTimeout = Duration(seconds: 6);
  static const Duration _finishTimeout = Duration(seconds: 10);

  VoiceInputService({
    required this.relayUrl,
    required this.token,
    this.onPhase,
    this.onPartial,
    this.onFinal,
    this.onError,
  });

  WebSocketChannel? _ws;
  StreamSubscription<dynamic>? _wsSub;
  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _audioSub;
  Timer? _maxTimer;
  Timer? _finishTimer;
  Completer<void>? _ready;
  VoicePhase _phase = VoicePhase.idle;
  bool _closed = false;

  VoicePhase get phase => _phase;

  void _setPhase(VoicePhase p) {
    if (_closed) return;
    _phase = p;
    onPhase?.call(p);
  }

  Uri get _wsUri {
    final base = relayUrl
        .replaceFirst('https://', 'wss://')
        .replaceFirst('http://', 'ws://');
    return Uri.parse(
        '$base/ws/voice/asr?token=${Uri.encodeQueryComponent(token)}');
  }

  Future<void> start() async {
    _setPhase(VoicePhase.connecting);
    try {
      _recorder = AudioRecorder();
      final hasPermission = await _recorder!.hasPermission();
      if (!hasPermission) {
        throw StateError('需要麦克风权限，请在系统设置中允许灵雀使用麦克风');
      }
      final ws = WebSocketChannel.connect(_wsUri);
      _ws = ws;
      await ws.ready.timeout(_readyTimeout);
      _ready = Completer<void>();
      _wsSub = ws.stream.listen(_onWsData, onError: (Object e) {
        _fail('语音连接中断，请重试');
      }, onDone: () {
        if (!_closed && _phase == VoicePhase.finishing) {
          _finish();
        }
      });
      await _ready!.future.timeout(_readyTimeout, onTimeout: () {
        throw TimeoutException('连接语音服务超时');
      });
      if (_closed) return;

      final stream = await _recorder!.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
      ));
      _setPhase(VoicePhase.recording);
      _audioSub = stream.listen((data) {
        if (_closed || _phase != VoicePhase.recording) return;
        try {
          _ws?.sink.add(data);
        } catch (_) {
          _fail('语音连接中断，请重试');
        }
      }, onError: (Object e) {
        _fail('录音失败：$e');
      });
      _maxTimer = Timer(const Duration(seconds: maxSeconds), stop);
    } catch (e) {
      _fail(_humanError(e));
    }
  }

  Future<void> stop() async {
    if (_phase != VoicePhase.recording) return;
    _setPhase(VoicePhase.finishing);
    _maxTimer?.cancel();
    await _stopRecording();
    _sendJson({'type': 'voice.stop'});
    _finishTimer = Timer(_finishTimeout, () {
      _fail('语音识别超时，请重试');
    });
  }

  Future<void> cancel() async {
    if (_closed) return;
    _sendJson({'type': 'voice.cancel'});
    await _finish();
  }

  void _sendJson(Map<String, dynamic> payload) {
    try {
      _ws?.sink.add(jsonEncode(payload));
    } catch (_) {}
  }

  void _onWsData(dynamic raw) {
    if (_closed) return;
    if (raw is! String) return;
    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      msg = decoded.cast<String, dynamic>();
    } catch (_) {
      return;
    }
    switch (msg['type']) {
      case 'asr.ready':
        if (_ready != null && !_ready!.isCompleted) _ready!.complete();
        break;
      case 'asr.partial':
        final text = (msg['text'] ?? '').toString();
        if (text.isNotEmpty) onPartial?.call(text);
        break;
      case 'asr.final':
        final text = (msg['text'] ?? '').toString();
        if (text.isNotEmpty) onFinal?.call(text);
        break;
      case 'asr.done':
        _finish();
        break;
      case 'asr.error':
        _fail((msg['message'] ?? '语音识别出错，请重试').toString());
        break;
      case 'pong':
        break;
    }
  }

  String _humanError(Object e) {
    final s = e.toString();
    if (s.contains('Network') || s.contains('SocketException')) {
      return '网络不可用，请检查连接后重试';
    }
    if (s.contains('WebSocket')) return '无法连接语音服务，请稍后重试';
    if (s.startsWith('Bad state: ')) return s.substring('Bad state: '.length);
    return s.replaceFirst('Exception: ', '');
  }

  void _fail(String message) {
    if (_closed) return;
    onError?.call(message);
    _finish();
  }

  Future<void> _stopRecording() async {
    try {
      await _audioSub?.cancel();
    } catch (_) {}
    _audioSub = null;
    try {
      await _recorder?.stop();
    } catch (_) {}
  }

  Future<void> _finish() async {
    if (_closed) return;
    _closed = true;
    _maxTimer?.cancel();
    _finishTimer?.cancel();
    await _stopRecording();
    try {
      await _wsSub?.cancel();
    } catch (_) {}
    _wsSub = null;
    try {
      await _ws?.sink.close();
    } catch (_) {}
    _ws = null;
    try {
      await _recorder?.dispose();
    } catch (_) {}
    _recorder = null;
    _phase = VoicePhase.idle;
    onPhase?.call(VoicePhase.idle);
  }
}
