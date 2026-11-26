import { invoke } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;

type Sub = {
  subscribed: boolean;
  plan: string;
  planExpires: number;
  isFirst: boolean;
  nextFee: number;
  renewFee?: number;
};

let sub: Sub | null = null;
let qrPollTimer: number | null = null;
let autoRefreshCount = 0;

function fmtDate(ms: number) {
  const d = new Date(ms);
  const mm = String(d.getMonth() + 1).padStart(2, "0");
  const dd = String(d.getDate()).padStart(2, "0");
  return `${d.getFullYear()}-${mm}-${dd}`;
}

function showPane(id: string) {
  ["sub-done", "sub-pay-pane", "sub-login-pane"].forEach((p) => {
    $(p).classList.toggle("active", p === id);
  });
}

async function refresh() {
  let status: Sub | null = null;
  try {
    status = (await invoke("subscription_status")) as Sub;
  } catch (_) {
    status = null;
  }
  sub = status;
  if (!sub) {
    showPane("sub-login-pane");
    return;
  }
  if (sub.subscribed) {
    $("sub-done-text").textContent = "订阅生效中";
    $("sub-done-expires").textContent = `有效期至 ${fmtDate(sub.planExpires)}`;
    showPane("sub-done");
  } else {
    const isFirst = sub.isFirst !== false;
    const renewFee = sub.renewFee ?? 19.9;
    $("sub-status-text").textContent = isFirst ? "未订阅 · 首月特惠进行中" : "订阅已到期 · 续费后自动恢复";
    $("sub-price-main").textContent = `¥${sub.nextFee}`;
    $("sub-price-note").textContent = isFirst ? `首月 · 之后每月 ¥${renewFee}` : `每月 ¥${renewFee}`;
    const btn = $("sub-pay-btn") as HTMLButtonElement;
    btn.textContent = `微信支付 ¥${sub.nextFee}`;
    showPane("sub-pay-pane");
  }
}

function stopPoll() {
  if (qrPollTimer) {
    clearInterval(qrPollTimer);
    qrPollTimer = null;
  }
}

async function createOrder(auto = false) {
  const btn = $("sub-pay-btn") as HTMLButtonElement;
  const qr = $("sub-qr") as HTMLImageElement;
  const qrMsg = $("qr-msg");
  btn.disabled = true;
  if (!auto) btn.textContent = "正在生成二维码…";
  try {
    const r = (await invoke("subscription_order")) as { orderId: string; fee: number; urlQrcode: string; isFirst?: boolean };
    autoRefreshCount = 0;
    const isFirst = typeof r.isFirst === "boolean" ? r.isFirst : sub ? sub.isFirst !== false : r.fee <= 5;
    $("sub-price-main").textContent = `¥${r.fee}`;
    const renew = sub?.renewFee ?? 19.9;
    $("sub-price-note").textContent = isFirst ? `首月 · 之后每月 ¥${renew}` : `每月 ¥${renew}（30 天有效）`;
    qr.src = r.urlQrcode;
    qr.onload = () => {
      qr.classList.remove("hidden");
      qrMsg.textContent = "请使用微信「扫一扫」扫描二维码";
      qrMsg.classList.remove("hidden");
      btn.disabled = false;
      btn.textContent = "刷新二维码";
    };
    qr.onerror = () => {
      qr.classList.add("hidden");
      qrMsg.textContent = "二维码加载失败，请重新发起";
      btn.disabled = false;
      btn.textContent = "重新生成二维码";
    };
    qrMsg.textContent = "正在获取二维码…";
    stopPoll();
    qrPollTimer = window.setInterval(async () => {
      try {
        let status = "pending";
        try {
          status = (await invoke("subscription_poll", { orderId: r.orderId })) as string;
        } catch (_) {}
        let snap: Sub | null = null;
        try {
          snap = (await invoke("subscription_status")) as Sub;
        } catch (_) {}
        if (status === "paid" || snap?.subscribed) {
          stopPoll();
          $("qr-msg").textContent = "✅ 支付成功，等待开通…";
          await refresh();
        } else if (status === "expired" || status === "closed") {
          stopPoll();
          if (autoRefreshCount < 5) {
            autoRefreshCount++;
            qrMsg.textContent = "二维码已过期，正在自动刷新…";
            await createOrder(true);
          } else {
            qrMsg.textContent = "二维码已过期，请点击下方按钮刷新";
            qr.classList.add("hidden");
            btn.disabled = false;
            btn.textContent = "重新生成二维码";
          }
        }
      } catch (_) {}
    }, 3000);
  } catch (e) {
    btn.disabled = false;
    btn.textContent = auto ? "刷新二维码" : "微信支付";
    $("sub-pay-msg").textContent = `❌ ${e}`;
  }
}

$("sub-close").onclick = () => {
  stopPoll();
  getCurrentWindow().close().catch(() => {});
};

$("sub-pay-btn").onclick = () => createOrder();

$("sub-renew").onclick = () => {
  showPane("sub-pay-pane");
  const renew = sub?.renewFee ?? 19.9;
  $("sub-price-main").textContent = `¥${renew}`;
  $("sub-price-note").textContent = `每月 ¥${renew}`;
  $("sub-pay-msg").textContent = "";
  createOrder();
};

$("sub-goto-login").onclick = () => {
  invoke("focus_device").catch(() => {});
};

refresh();
