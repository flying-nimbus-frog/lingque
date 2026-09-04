import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { openUrl } from "@tauri-apps/plugin-opener";

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;

const DEFAULT_RELAY = "https://relay.zhileai.net";

// ---------- 状态 ----------
type St = {
  paired: boolean;
  pending: boolean;
  loggedIn: boolean;
  online: boolean;
  agentRunning: boolean;
  email: string;
};

type Sub = {
  subscribed: boolean;
  plan: string;
  planExpires: number;
  isFirst: boolean;
  nextFee: number;
};

let st: St = {
  paired: false,
  pending: false,
  loggedIn: false,
  online: false,
  agentRunning: false,
  email: "",
};

let sub: Sub | null = null;
let pollTimer: number | null = null;

function setChip(el: HTMLElement, text: string, kind: "green" | "gray" | "orange" | "red") {
  el.textContent = text;
  el.className = `chip ${kind}`;
}

// ---------- 状态刷新 ----------
function refreshStatus() {
  const { loggedIn, paired, pending, online, agentRunning } = st;

  setChip(
    $("chip-device"),
    paired ? (online ? "设备 在线" : "设备 已配对") : pending ? "设备 待配对" : loggedIn ? "设备 未绑定" : "设备 未登录",
    paired ? (online ? "green" : "orange") : pending ? "orange" : "gray"
  );
  setChip($("chip-agent"), agentRunning ? "Agent 运行中" : "Agent 已停止", agentRunning ? "green" : "gray");

  // 账号区
  $("login-box").classList.toggle("hidden", loggedIn);
  $("logged-box").classList.toggle("hidden", !loggedIn);
  if (loggedIn) $("account-email").textContent = st.email || "已登录";

  // 设备状态行
  const statusEl = $("device-status");
  const statusText = $("device-status-text");
  statusEl.className = "status-line";
  if (!loggedIn) {
    statusText.textContent = "未登录";
  } else if (paired) {
    statusText.textContent = online ? "已配对 · 本机 opencode 在线" : "已配对 · 中继离线";
    statusEl.classList.add(online ? "ok" : "warn");
  } else if (pending) {
    statusText.textContent = "等待手机确认配对…";
    statusEl.classList.add("warn");
  } else {
    statusText.textContent = "已登录，尚未绑定设备";
  }

  // 配对按钮
  // pending 状态下按钮保持可用：允许用户重出码（中继对同机 device_id 复用旧记录，
  // 只刷新配对码、不占额度），避免配对未完成时按钮被锁死
  const pairBtn = $("btn-device-register") as HTMLButtonElement;
  pairBtn.disabled = !loggedIn;
  pairBtn.textContent = pending ? "重新出码" : "出配对码";
  $("btn-device-unbind").classList.toggle("hidden", !paired && !pending);
  $("pairing-box").classList.toggle("hidden", !pending);
  renderSub();
}

// ---------- 订阅 ----------
function fmtDate(ms: number) {
  const d = new Date(ms);
  const mm = String(d.getMonth() + 1).padStart(2, "0");
  const dd = String(d.getDate()).padStart(2, "0");
  return `${d.getFullYear()}-${mm}-${dd}`;
}

async function loadSub(): Promise<Sub | null> {
  if (!st.loggedIn) {
    sub = null;
    return null;
  }
  try {
    sub = (await invoke("subscription_status")) as Sub;
  } catch (e) {
    // 未登录/网络异常：保持上次状态，避免打扰
    sub = null;
  }
  return sub;
}

function renderSub() {
  const card = $("sub-card");
  const statusEl = $("sub-status");
  const statusText = $("sub-status-text");
  const btn = $("btn-subscribe") as HTMLButtonElement;
  const price = $("sub-price-main");
  const info = $("sub-info");

  card.classList.toggle("hidden", !st.loggedIn);
  if (!st.loggedIn) return;

  if (!sub) {
    statusText.textContent = "无法查询订阅状态，稍后重试";
    statusEl.className = "status-line warn";
    btn.disabled = true;
    info.classList.add("hidden");
    return;
  }

  if (sub.subscribed) {
    statusText.textContent = `已订阅 · 有效至 ${fmtDate(sub.planExpires)}`;
    statusEl.className = "status-line ok";
    price.textContent = "续费 ¥19.9/月";
    btn.textContent = "微信续费";
    btn.disabled = false;
    info.classList.remove("hidden");
  } else {
    statusText.textContent = st.paired
      ? "订阅已到期 · 续费后设备自动上线"
      : "未订阅 · 需订阅后才能配对手机";
    statusEl.className = "status-line warn";
    price.textContent = sub.isFirst ? "首月特惠 ¥4.9" : "续费 ¥19.9/月";
    btn.textContent = sub.isFirst ? "微信支付 ¥4.9" : "微信支付 ¥19.9";
    btn.disabled = false;
    info.classList.remove("hidden");
  }
}

// ---------- 页签 ----------
// 「设备」为唯一主面板；「对话」为独立 opencode 窗口入口（见 initDialog）
$("btn-open-dialog").onclick = () => openDialog();

// ---------- 账号 ----------
function applyLogin(user: any) {
  st = { ...st, loggedIn: true, email: (user?.email ?? "") as string };
  $("account-msg").textContent = `✅ 已登录 ${st.email}`;
  refreshStatus();
}

$("btn-login").onclick = async () => {
  try {
    const user = await invoke("account_login", {
      relayUrl: DEFAULT_RELAY,
      email: ($("in-email") as HTMLInputElement).value,
      password: ($("in-pass") as HTMLInputElement).value,
    });
    applyLogin(user);
    await loadSub();
    renderSub();
  } catch (e) {
    $("account-msg").textContent = `❌ ${e}`;
  }
};

$("btn-register").onclick = async () => {
  try {
    const user = await invoke("account_register", {
      relayUrl: DEFAULT_RELAY,
      email: ($("in-email") as HTMLInputElement).value,
      password: ($("in-pass") as HTMLInputElement).value,
    });
    applyLogin(user);
    $("account-msg").textContent = `✅ 已注册并登录 ${st.email}`;
    await loadSub();
    renderSub();
  } catch (e) {
    $("account-msg").textContent = `❌ ${e}`;
  }
};

$("btn-logout").onclick = async () => {
  try {
    await invoke("account_logout");
    st = { ...st, loggedIn: false, paired: false, pending: false };
    sub = null;
    if (pollTimer) {
      clearInterval(pollTimer);
      pollTimer = null;
    }
    $("account-msg").textContent = "已退出登录";
    $("device-msg").textContent = "";
    $("sub-msg").textContent = "";
    refreshStatus();
  } catch (e) {
    $("account-msg").textContent = `❌ ${e}`;
  }
};

// ---------- 设备 ----------
$("btn-device-register").onclick = async () => {
  try {
    // 先核对订阅状态（网络查询为准，防止本地缓存过期后误放行）
    await loadSub();
    if (!sub || !sub.subscribed) {
      $("device-msg").textContent = "手机远控需要订阅，请先完成订阅";
      renderSub();
      return;
    }
    const r = (await invoke("device_register")) as { pairingCode: string; expiresIn: number };
    $("pairing-code").textContent = r.pairingCode.split("").join(" ");
    $("device-msg").textContent = `配对码 ${r.expiresIn} 秒内有效，请在手机 App 中输入`;
    st = { ...st, pending: true };
    refreshStatus();
  } catch (e) {
    $("device-msg").textContent = `❌ ${e}`;
  }
};

$("btn-device-unbind").onclick = async () => {
  try {
    await invoke("device_unbind");
    st = { ...st, paired: false, pending: false };
    $("device-msg").textContent = "已解绑设备";
    refreshStatus();
  } catch (e) {
    $("device-msg").textContent = `❌ ${e}`;
  }
};

// ---------- 订阅 ----------
$("btn-subscribe").onclick = async () => {
  try {
    const r = (await invoke("subscription_order")) as { orderId: string; fee: number; urlQrcode: string };
    $("sub-msg").textContent = `已打开微信支付页面（¥${r.fee}），扫码支付后自动开通…`;
    try {
      await openUrl(r.urlQrcode);
    } catch (e) {
      $("sub-msg").textContent = `❌ 打开支付页面失败: ${e}`;
    }
    if (pollTimer) {
      clearInterval(pollTimer);
      pollTimer = null;
    }
    pollTimer = window.setInterval(async () => {
      try {
        const status = (await invoke("subscription_poll", { orderId: r.orderId })) as string;
        if (status === "paid") {
          if (pollTimer) {
            clearInterval(pollTimer);
            pollTimer = null;
          }
          $("sub-msg").textContent = "✅ 支付成功，订阅已开通，可以配对了";
          await loadSub();
          renderSub();
        } else if (status === "expired" || status === "closed") {
          if (pollTimer) {
            clearInterval(pollTimer);
            pollTimer = null;
          }
          $("sub-msg").textContent = "订单已失效，请重新发起支付";
        }
      } catch (_) {}
    }, 3000);
  } catch (e) {
    $("sub-msg").textContent = `❌ ${e}`;
  }
};

// ---------- 对话（独立原生窗口加载官方 opencode UI，本地直连、不依赖手机） ----------
async function openDialog() {
  try {
    await invoke("open_dialog");
  } catch (e) {
    console.error(e);
  }
}

// ---------- 初始化 ----------
async function init() {
  listen("engine-status", (e) => {
    st = { ...st, ...(e.payload as Partial<St>) };
    if (st.loggedIn && !sub) {
      loadSub().then(() => renderSub());
    }
    refreshStatus();
  });

  // 加载配置
  try {
    const settings = (await invoke("settings_get")) as any;
    if (settings.email) {
      ($("in-email") as HTMLInputElement).value = settings.email;
      st.email = settings.email;
    }
  } catch (_) {}

  try {
    const s = (await invoke("engine_status")) as Partial<St>;
    st = { ...st, ...s };
    if (st.loggedIn) {
      await loadSub();
    }
    refreshStatus();
  } catch (_) {}

  // 订阅状态周期刷新（到期后 30s 内落 UI；数据以中继为准）
  window.setInterval(async () => {
    if (st.loggedIn) {
      await loadSub();
      renderSub();
    }
  }, 30000);
}

init();
