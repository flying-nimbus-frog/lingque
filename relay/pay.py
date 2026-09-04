"""Hupijiao (虎皮椒) payment client: signed order creation and callback verification.

与 license_server 的支付实现同源（生产已跑通）。商户签名规则：
参数按 ASCII 键排序 → 跳过空值与 hash 字段 → 拼接 key=value&... → 末尾追加
APPSECRET → MD5。验签 / 下单共用同一规则，伪造成交回调必然失败。
"""

from __future__ import annotations

import hashlib
import logging
import secrets
import time

import httpx

logger = logging.getLogger("relay.pay")


def sign_params(params: dict[str, str], appsecret: str) -> str:
    """按虎皮椒 MD5 规则签名（hash 字段不参与）。"""
    ordered = {
        key: value
        for key, value in sorted(params.items())
        if key != "hash" and value != "" and value is not None
    }
    string_a = "&".join(f"{key}={value}" for key, value in ordered.items())
    return hashlib.md5((string_a + appsecret).encode("utf-8")).hexdigest()


def _verify_hash(params: dict[str, str], appsecret: str, expected: str) -> bool:
    return secrets.compare_digest(sign_params(params, appsecret), expected or "")


class HupijiaoPaymentError(Exception):
    """虎皮椒网关拒绝了下单请求。"""


def create_payment(
    appid: str,
    appsecret: str,
    api_url: str,
    *,
    trade_order_id: str,
    total_fee: str,
    title: str,
    notify_url: str,
    return_url: str = "",
    channel: str = "wechat",
    timeout_seconds: int = 10,
) -> dict:
    """向虎皮椒网关创建支付订单，返回网关响应（errcode==0 时含 url_qrcode）。"""
    nonce = secrets.token_hex(8)
    payload: dict[str, str] = {
        "version": "1.1",
        "appid": appid,
        "trade_order_id": trade_order_id,
        "total_fee": total_fee,
        "title": title,
        "time": str(int(time.time())),
        "notify_url": notify_url,
        "nonce_str": nonce,
        "type": channel if channel in {"wechat", "alipay"} else "wechat",
    }
    if return_url:
        payload["return_url"] = return_url
    payload["hash"] = sign_params(payload, appsecret)

    try:
        response = httpx.post(api_url, data=payload, timeout=timeout_seconds)
        response.raise_for_status()
        body = response.json()
    except (httpx.HTTPError, ValueError) as exc:
        raise HupijiaoPaymentError(f"虎皮椒网关请求失败: {exc}") from exc

    if not isinstance(body, dict):
        raise HupijiaoPaymentError("虎皮椒网关返回了非 JSON 对象。")
    errcode = body.get("errcode")
    if errcode != 0:
        raise HupijiaoPaymentError(
            f"虎皮椒下单失败: {body.get('errmsg', errcode)}"
        )
    return body


def verify_notify(
    params: dict[str, str], appsecret: str
) -> tuple[bool, dict[str, str]]:
    """验证虎皮椒支付回调签名，返回 (ok, 剔除 hash 的安全字段)。"""
    expected = params.get("hash", "")
    if not _verify_hash(params, appsecret, expected):
        logger.warning(
            "hupijiao notify rejected: bad signature for %s",
            params.get("trade_order_id", ""),
        )
        return False, {}
    safe = {key: value for key, value in params.items() if key != "hash"}
    return True, safe
