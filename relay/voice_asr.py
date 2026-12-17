"""语音转写网关：手机端 PCM 流 → 千问实时语音识别（仅 ASR，不做推理）。

协议：
  手机 → Relay（WebSocket /ws/voice/asr?token=JWT）
    - 二进制帧：PCM 16kHz / 16bit / 单声道
    - 文本帧：{"type":"voice.stop"} 结束并等待最终结果
              {"type":"voice.cancel"} 取消并丢弃
  Relay → 手机（JSON 文本帧）
    - {"type":"asr.ready"}                      可以开始发送音频
    - {"type":"asr.partial","text":"..."}       当前片段实时转写
    - {"type":"asr.final","text":"..."}         一个片段的最终结果（可能多次）
    - {"type":"asr.done"}                       会话结束
    - {"type":"asr.error","code":"...","message":"..."}

配置（relay/.env 或部署环境变量）：
  QWEN_API_KEY / qwen_api_key / DASHSCOPE_API_KEY
  QWEN_ASR_MODEL       默认 qwen3-asr-flash-realtime
  QWEN_ASR_WS_URL      可选，完整覆盖上游 WS 地址
  QWEN_ASR_LANGUAGE    可选，默认 zh
  VOICE_MAX_SECONDS    单次最长时长，默认 60
  VOICE_STOP_TIMEOUT   停止后等待最终结果秒数，默认 10
"""

import asyncio
import base64
import inspect
import json
import logging
import os
import time
from urllib.parse import quote

import websockets
from auth import decode_token
from fastapi import APIRouter, WebSocket, WebSocketDisconnect

log = logging.getLogger("relay.voice")

router = APIRouter()

SAMPLE_RATE = 16000
BYTES_PER_SECOND = SAMPLE_RATE * 2  # PCM16 mono

_active_users: set[str] = set()


def _env(*names: str) -> str:
    for name in names:
        val = os.environ.get(name, "").strip()
        if val:
            return val
    return ""


def _api_key() -> str:
    return _env("QWEN_API_KEY", "qwen_api_key", "DASHSCOPE_API_KEY")


def _model() -> str:
    return _env("QWEN_ASR_MODEL") or "qwen3-asr-flash-realtime"


def _max_seconds() -> float:
    try:
        return max(5.0, min(180.0, float(_env("VOICE_MAX_SECONDS") or "60")))
    except ValueError:
        return 60.0


def _stop_timeout() -> float:
    try:
        return max(2.0, min(30.0, float(_env("VOICE_STOP_TIMEOUT") or "10")))
    except ValueError:
        return 10.0


def _event_id() -> str:
    return f"event_{int(time.time() * 1000)}_{id(object()) % 100000}"


def _upstream_url() -> str:
    override = _env("QWEN_ASR_WS_URL")
    if override:
        return override
    return (
        "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"
        f"?model={quote(_model())}"
    )


async def _connect_upstream(api_key: str):
    headers = {"Authorization": f"Bearer {api_key}"}
    kwargs = {
        "open_timeout": 10,
        "ping_interval": 20,
        "ping_timeout": 20,
        "max_size": 4 * 1024 * 1024,
    }
    params = inspect.signature(websockets.connect).parameters
    if "additional_headers" in params:
        kwargs["additional_headers"] = headers
    else:
        kwargs["extra_headers"] = headers
    return await websockets.connect(_upstream_url(), **kwargs)


def _session_update() -> dict:
    language = _env("QWEN_ASR_LANGUAGE") or "zh"
    try:
        silence_ms = int(_env("QWEN_ASR_VAD_SILENCE_MS") or "600")
    except ValueError:
        silence_ms = 600
    return {
        "event_id": _event_id(),
        "type": "session.update",
        "session": {
            "modalities": ["text"],
            "input_audio_format": "pcm",
            "sample_rate": SAMPLE_RATE,
            "input_audio_transcription": {"language": language},
            "turn_detection": {
                "type": "server_vad",
                "threshold": 0.2,
                "silence_duration_ms": silence_ms,
            },
        },
    }


async def _send_json(ws: WebSocket, payload: dict) -> None:
    try:
        await ws.send_text(json.dumps(payload, ensure_ascii=False))
    except Exception:
        pass


def _extract_partial(ev: dict) -> str:
    text = ev.get("text")
    stash = ev.get("stash")
    if isinstance(text, str) or isinstance(stash, str):
        return (text or "") + (stash or "")
    transcript = ev.get("transcript")
    return transcript if isinstance(transcript, str) else ""


@router.websocket("/ws/voice/asr")
async def ws_voice_asr(ws: WebSocket):
    token = ws.query_params.get("token", "")
    payload = decode_token(token)
    if not payload or payload.get("purpose", "auth") != "auth":
        await ws.close(code=4401)
        return
    user_id = payload.get("sub")
    if not user_id:
        await ws.close(code=4401)
        return

    api_key = _api_key()
    if not api_key:
        await ws.accept()
        await _send_json(ws, {
            "type": "asr.error",
            "code": "not_configured",
            "message": "语音识别服务未配置，请联系管理员",
        })
        await ws.close()
        return

    if user_id in _active_users:
        await ws.accept()
        await _send_json(ws, {
            "type": "asr.error",
            "code": "busy",
            "message": "当前已有语音识别在进行中，请先结束",
        })
        await ws.close(code=4409)
        return

    try:
        upstream = await _connect_upstream(api_key)
    except Exception as ex:
        log.warning("voice upstream connect failed: %s", ex)
        await ws.accept()
        await _send_json(ws, {
            "type": "asr.error",
            "code": "upstream_unavailable",
            "message": "语音识别服务连接失败，请稍后重试",
        })
        await ws.close()
        return

    await ws.accept()
    _active_users.add(user_id)
    log.info("voice session start: user=%s", user_id)

    done = asyncio.Event()
    stop_timer: asyncio.Task | None = None
    timeout_sec = _stop_timeout()

    async def finish_timeout() -> None:
        await asyncio.sleep(timeout_sec)
        if not done.is_set():
            await _send_json(ws, {
                "type": "asr.error",
                "code": "timeout",
                "message": "语音识别超时，请重试",
            })
            done.set()

    try:
        await upstream.send(json.dumps(_session_update()))
        await _send_json(ws, {"type": "asr.ready"})

        async def client_to_upstream() -> None:
            nonlocal stop_timer
            started = time.monotonic()
            bytes_sent = 0
            max_bytes = int(_max_seconds() * BYTES_PER_SECOND)
            try:
                while not done.is_set():
                    try:
                        msg = await ws.receive()
                    except WebSocketDisconnect:
                        return
                    except Exception:
                        return
                    if msg.get("type") == "websocket.disconnect":
                        return
                    data = msg.get("bytes")
                    if data is not None:
                        bytes_sent += len(data)
                        elapsed = time.monotonic() - started
                        if bytes_sent > max_bytes or elapsed > _max_seconds():
                            await upstream.send(json.dumps({
                                "event_id": _event_id(),
                                "type": "session.finish",
                            }))
                            if stop_timer is None:
                                stop_timer = asyncio.create_task(finish_timeout())
                            continue
                        await upstream.send(json.dumps({
                            "event_id": _event_id(),
                            "type": "input_audio_buffer.append",
                            "audio": base64.b64encode(data).decode("ascii"),
                        }))
                        continue
                    text = msg.get("text")
                    if text is None:
                        continue
                    try:
                        m = json.loads(text)
                    except json.JSONDecodeError:
                        continue
                    t = m.get("type")
                    if t in ("voice.stop", "stop"):
                        await upstream.send(json.dumps({
                            "event_id": _event_id(),
                            "type": "session.finish",
                        }))
                        if stop_timer is None:
                            stop_timer = asyncio.create_task(finish_timeout())
                    elif t in ("voice.cancel", "cancel"):
                        done.set()
                        return
                    elif t == "ping":
                        await _send_json(ws, {"type": "pong"})
            finally:
                done.set()

        async def upstream_to_client() -> None:
            try:
                async for raw in upstream:
                    try:
                        ev = json.loads(raw)
                    except (TypeError, json.JSONDecodeError):
                        continue
                    t = ev.get("type")
                    if t == "conversation.item.input_audio_transcription.text":
                        partial = _extract_partial(ev)
                        if partial:
                            await _send_json(ws, {
                                "type": "asr.partial",
                                "text": partial,
                                "itemId": ev.get("item_id"),
                            })
                    elif t == "conversation.item.input_audio_transcription.delta":
                        partial = _extract_partial(ev)
                        if partial:
                            await _send_json(ws, {
                                "type": "asr.partial",
                                "text": partial,
                                "itemId": ev.get("item_id"),
                            })
                    elif t == "conversation.item.input_audio_transcription.completed":
                        await _send_json(ws, {
                            "type": "asr.final",
                            "text": ev.get("transcript") or "",
                            "itemId": ev.get("item_id"),
                        })
                    elif t == "error":
                        err = ev.get("error")
                        message = (
                            err.get("message") if isinstance(err, dict) else str(err)
                        ) or "语音识别服务出错"
                        log.warning("voice upstream error: %s", message)
                        await _send_json(ws, {
                            "type": "asr.error",
                            "code": "upstream_error",
                            "message": message,
                        })
                        done.set()
                    elif t == "session.finished":
                        await _send_json(ws, {"type": "asr.done"})
                        done.set()
            except Exception as ex:
                if not done.is_set():
                    log.warning("voice upstream closed: %s", ex)
                    await _send_json(ws, {
                        "type": "asr.error",
                        "code": "upstream_closed",
                        "message": "语音识别连接中断，请重试",
                    })
                done.set()

        tasks = [
            asyncio.create_task(client_to_upstream()),
            asyncio.create_task(upstream_to_client()),
        ]
        await done.wait()
        for t in tasks:
            t.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
    except Exception:
        log.exception("voice session error: user=%s", user_id)
    finally:
        if stop_timer is not None:
            stop_timer.cancel()
        _active_users.discard(user_id)
        try:
            await upstream.close()
        except Exception:
            pass
        try:
            await ws.close()
        except Exception:
            pass
        log.info("voice session end: user=%s", user_id)
