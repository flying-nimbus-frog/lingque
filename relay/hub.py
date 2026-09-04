import asyncio
import json
import logging

import db

log = logging.getLogger("relay.hub")


class Hub:
    """内存中的连接注册表：账号 → 手机连接；设备ID → 设备连接。"""

    def __init__(self) -> None:
        self._lock = asyncio.Lock()
        self._phones: dict[str, set] = {}  # user_id -> {WebSocket}
        self._devices: dict[str, dict] = {}  # device_id -> {ws, user_id, name}

    # ---------- 连接管理 ----------

    async def phone_connect(self, user_id: str, ws) -> None:
        async with self._lock:
            self._phones.setdefault(user_id, set()).add(ws)

    async def phone_disconnect(self, user_id: str, ws) -> None:
        async with self._lock:
            s = self._phones.get(user_id)
            if s:
                s.discard(ws)
                if not s:
                    self._phones.pop(user_id, None)

    async def device_connect(self, device_id: str, user_id: str, name: str, ws) -> None:
        async with self._lock:
            self._devices[device_id] = {"ws": ws, "user_id": user_id, "name": name}
        await self.broadcast(
            user_id,
            {"type": "device.online", "deviceID": device_id, "online": True},
        )
        # 设备集合变化时推送全量列表，手机端据此重选设备（避免配对后 deviceID 变化仍用旧 ID）
        await self.broadcast_devices(user_id)

    async def device_disconnect(self, device_id: str, ws=None) -> None:
        """断开时只移除"自己"的注册，避免旧连接清理误伤新连接。"""
        async with self._lock:
            entry = self._devices.get(device_id)
            if entry and (ws is None or entry["ws"] is ws):
                self._devices.pop(device_id, None)
            else:
                entry = None
        if entry:
            await self.broadcast(
                entry["user_id"],
                {"type": "device.online", "deviceID": device_id, "online": False},
            )
            await self.broadcast_devices(entry["user_id"])

    # ---------- 路由 ----------

    def is_device_online(self, device_id: str) -> bool:
        return device_id in self._devices

    def online_device_entries(self) -> list[dict]:
        """当前所有在线设备条目（订阅到期下线扫描用）。"""
        return list(self._devices.values())

    def get_device(self, device_id: str) -> dict | None:
        return self._devices.get(device_id)

    async def send_to_device(self, device_id: str, msg: dict) -> bool:
        entry = self._devices.get(device_id)
        if not entry:
            return False
        try:
            await entry["ws"].send_text(json.dumps(msg))
            return True
        except Exception:
            return False

    async def broadcast(self, user_id: str, msg: dict) -> None:
        payload = json.dumps(msg)
        async with self._lock:
            conns = list(self._phones.get(user_id, set()))
        for ws in conns:
            try:
                await ws.send_text(payload)
            except Exception:
                pass

    async def broadcast_devices(self, user_id: str) -> None:
        """向该用户所有手机连接推送最新设备列表（设备集合变化后调用）。"""
        payload = json.dumps({"type": "device.list", "devices": await self.device_list_for_phone(user_id)})
        async with self._lock:
            conns = list(self._phones.get(user_id, set()))
        for ws in conns:
            try:
                await ws.send_text(payload)
            except Exception:
                pass

    # ---------- 手机端下发设备列表 ----------

    async def device_list_for_phone(self, user_id: str) -> list[dict]:
        out = []
        for d in db.list_devices(user_id):
            entry = self._devices.get(d["id"])
            out.append(
                {
                    "id": d["id"],
                    "name": d["name"],
                    "online": entry is not None,
                    "status": d.get("status", "active"),
                    "version": d.get("version"),
                    "lastSeen": d["last_seen"],
                }
            )
        return out


hub = Hub()
