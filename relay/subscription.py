"""订阅业务：虎皮椒下单、回调验签发货、订单状态、订阅状态。

定价规则：
- 从未购买过（users.paid_once=0）→ 首月特惠 ¥4.9
- 已购买过 → 续费 ¥19.9/月
- 每笔订单授予 30 天，从中部到期时间（或当前时间）上累加

回调端点保持幂等：重复/迟到的回调只能发货一次；签名不合法一律回 "fail"
让网关重试，且不产生任何状态变更。
"""

from __future__ import annotations

import logging
import os
import secrets
import time

from fastapi import APIRouter, Header, HTTPException, Request, Response
from pydantic import BaseModel

import db
from auth import decode_token
from pay import HupijiaoPaymentError, create_payment, verify_notify

router = APIRouter()
log = logging.getLogger("relay.pay")

# ---------- 资费 ----------
# 测试/促销可通过环境变量覆盖（如 RELAY_SUB_FIRST_FEE=0.1 RELAY_SUB_RENEW_FEE=0.1）
SUB_FIRST_FEE = float(os.environ.get("RELAY_SUB_FIRST_FEE", "4.9"))   # 首月特惠
SUB_RENEW_FEE = float(os.environ.get("RELAY_SUB_RENEW_FEE", "19.9"))  # 续费
SUB_DAYS = 30                # 每笔订阅时长
PAY_QR_TTL_SECONDS = 30 * 60  # 二维码有效期（超时未支付视为过期）
STATUS_PAID = "OD"           # 虎皮椒回调：已支付
STATUS_REFUNDED = "CD"       # 虎皮椒回调：已退款

# ---------- 配置（环境变量，生产由 docker 注入） ----------
_HUPIJIAO_APPID = os.environ.get("RELAY_HUPIJIAO_APPID", "").strip()
_HUPIJIAO_APPSECRET = os.environ.get("RELAY_HUPIJIAO_APPSECRET", "").strip()
_HUPIJIAO_API_URL = os.environ.get(
    "RELAY_HUPIJIAO_API_URL", "https://api.xunhupay.com/payment/do.html"
).strip()
_HUPIJIAO_NOTIFY_URL = os.environ.get("RELAY_HUPIJIAO_NOTIFY_URL", "").strip()
_HUPIJIAO_RETURN_URL = os.environ.get("RELAY_HUPIJIAO_RETURN_URL", "").strip()
_HUPIJIAO_TIMEOUT_SECONDS = int(os.environ.get("RELAY_HUPIJIAO_TIMEOUT_SECONDS", "10"))


class SubOrderIn(BaseModel):
    channel: str = "wechat"


def _require_user(authorization: str | None) -> dict:
    """与 main._require_user 等价的鉴权（避免循环导入，独立实现）。"""
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(401, "Not logged in")
    payload = decode_token(authorization[7:])
    if not payload or payload.get("purpose", "auth") != "auth":
        raise HTTPException(401, "Session expired")
    user_id = payload.get("sub")
    if not user_id:
        raise HTTPException(401, "Session expired")
    user = db.get_user(user_id)
    if not user:
        raise HTTPException(401, "User not found")
    if payload.get("ver", 0) != user["session_version"]:
        raise HTTPException(401, "Session revoked, please log in again")
    return user


def _is_paid(user: dict) -> bool:
    """订阅有效 = 订单授予的到期时间晚于当前时间。"""
    return user["plan_expires"] > int(time.time() * 1000)


def _next_fee(user: dict) -> float:
    return SUB_RENEW_FEE if user.get("paid_once") else SUB_FIRST_FEE


def _new_order_id() -> str:
    return f"{int(time.time() * 1000)}{secrets.token_hex(4)}"


# ---------- 订单创建 ----------

@router.post("/api/pay/order")
def create_sub_order(
    body: SubOrderIn,
    authorization: str | None = Header(default=None),
) -> dict:
    """创建一笔订阅订单并请求虎皮椒返回支付二维码。

    channel 仅支持 wechat（个人收款，未接入支付宝）。
    """
    user = _require_user(authorization)
    if not _HUPIJIAO_APPID or not _HUPIJIAO_APPSECRET:
        raise HTTPException(503, "支付通道尚未配置。")
    if not _HUPIJIAO_NOTIFY_URL:
        raise HTTPException(503, "支付回调地址尚未配置。")
    channel = body.channel if body.channel in {"wechat", "alipay"} else "wechat"
    if channel != "wechat":
        raise HTTPException(400, "暂只支持微信支付。")

    fee = _next_fee(user)
    is_first = 1 if not user.get("paid_once") else 0
    order_id = _new_order_id()
    db.insert_pay_order(order_id, user["id"], fee, bool(is_first), channel)

    title = "灵雀 Lingque · 首月订阅" if is_first else "灵雀 Lingque · 月度订阅"
    try:
        gateway = create_payment(
            _HUPIJIAO_APPID,
            _HUPIJIAO_APPSECRET,
            _HUPIJIAO_API_URL,
            trade_order_id=order_id,
            total_fee=f"{fee:g}",
            title=title,
            notify_url=_HUPIJIAO_NOTIFY_URL,
            return_url=_HUPIJIAO_RETURN_URL,
            channel=channel,
            timeout_seconds=_HUPIJIAO_TIMEOUT_SECONDS,
        )
    except HupijiaoPaymentError as exc:
        db.mark_pay_order_status(order_id, "closed")
        raise HTTPException(502, str(exc)) from exc

    url_qrcode = gateway.get("url_qrcode", "")
    if not url_qrcode:
        db.mark_pay_order_status(order_id, "closed")
        raise HTTPException(502, "虎皮椒未返回支付二维码。")
    log.info("pay order created: %s user=%s fee=%s first=%s", order_id, user["id"], fee, is_first)
    return {"ok": True, "orderId": order_id, "fee": fee, "urlQrcode": url_qrcode, "isFirst": bool(is_first)}


# ---------- 回调（虎皮椒 POST 表单） ----------

@router.post("/api/pay/notify")
async def pay_notify(request: Request) -> str:
    form = await request.form()
    params = {key: str(value) for key, value in form.items()}
    ok, fields = verify_notify(params, _HUPIJIAO_APPSECRET)
    if not ok:
        return Response(content="fail", media_type="text/plain")

    order_id = fields.get("trade_order_id", "")
    status = fields.get("status", "")
    total_fee = fields.get("total_fee", "")
    row = db.get_pay_order(order_id)
    if row is None:
        log.warning("hupijiao notify for unknown order: %s", order_id)
        return Response(content="success", media_type="text/plain")
    if row["status"] == "paid":
        return Response(content="success", media_type="text/plain")

    if status == STATUS_PAID:
        try:
            _apply_paid(row, fields, total_fee)
        except RuntimeError:
            log.exception("pay notify rejected: %s", order_id)
            return Response(content="fail", media_type="text/plain")
        return Response(content="success", media_type="text/plain")

    if status == STATUS_REFUNDED:
        if row["status"] == "paid":
            db.mark_pay_order_status(order_id, "refunded")
            log.warning("order refunded after grant: %s", order_id)
        return Response(content="success", media_type="text/plain")

    # 未知状态：等待网关重试
    return Response(content="fail", media_type="text/plain")


def _apply_paid(row: dict, fields: dict[str, str], total_fee: str) -> None:
    """事务性发货：订单标记 paid + 用户订阅延长 30 天 + paid_once=1（同一连接同一 commit）。"""
    order_id = row["id"]
    expected = f"{float(row['fee']):g}"
    try:
        actual = f"{float(total_fee or 0):g}"
    except (ValueError, TypeError):
        raise RuntimeError(f"订单金额格式无效: {order_id}")
    if actual != expected:
        log.error("order amount mismatch: %s expected=%s got=%s", order_id, expected, actual)
        raise RuntimeError(f"订单金额不匹配: {order_id}")

    now_ms = int(time.time() * 1000)
    with db._conn() as conn:
        user = conn.execute("SELECT plan_expires FROM users WHERE id=?", (row["user_id"],)).fetchone()
        if user is None:
            raise RuntimeError("订单用户不存在。")
        base = user["plan_expires"] if user["plan_expires"] > now_ms else now_ms
        conn.execute(
            "UPDATE users SET plan='pro', plan_expires=?, paid_once=1 WHERE id=?",
            (base + SUB_DAYS * 24 * 3600 * 1000, row["user_id"]),
        )
        conn.execute(
            "UPDATE pay_orders SET status='paid', paid_at=?, transaction_id=?, open_order_id=?, notify_times=? WHERE id=?",
            (
                now_ms,
                fields.get("transaction_id", ""),
                fields.get("open_order_id", ""),
                row["notify_times"] + 1,
                order_id,
            ),
        )
        conn.commit()
    log.info("subscription granted: user=%s days=%d order=%s first=%s",
             row["user_id"], SUB_DAYS, order_id, row["is_first"])


# ---------- 订单状态轮询 ----------

@router.get("/api/pay/status")
def order_status(
    orderId: str,
    authorization: str | None = Header(default=None),
) -> dict:
    user = _require_user(authorization)
    row = db.get_pay_order(orderId, user["id"])
    if row is None:
        raise HTTPException(404, "订单不存在。")
    status = row["status"]
    if (
        status in ("pending",)
        and row["created_at"] + PAY_QR_TTL_SECONDS * 1000 < int(time.time() * 1000)
    ):
        db.mark_pay_order_status(orderId, "expired")
        status = "expired"
    return {"ok": True, "orderId": orderId, "status": status}


# ---------- 订阅状态（桌面端读取） ----------

@router.get("/api/subscription")
def subscription_status(authorization: str | None = Header(default=None)) -> dict:
    user = _require_user(authorization)
    return {
        "subscribed": _is_paid(user),
        "plan": user["plan"],
        "planExpires": user["plan_expires"],
        "isFirst": not user.get("paid_once"),
        "nextFee": _next_fee(user),
        "renewFee": SUB_RENEW_FEE,
    }
