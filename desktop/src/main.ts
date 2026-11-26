import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";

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
  agentUrl?: string;
  agentMode?: string;
};

function modeLabel(mode?: string): string {
  if (mode === "v2") return "新版 v2";
  if (mode === "legacy") return "旧版";
  return "";
}

type Sub = {
  subscribed: boolean;
  plan: string;
  planExpires: number;
  isFirst: boolean;
  nextFee: number;
  renewFee?: number;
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
  setChip(
    $("chip-agent"),
    agentRunning ? "opencode 已连接" : "opencode 未连接",
    agentRunning ? "green" : "gray"
  );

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
    statusText.textContent = online ? "已配对 · 中继在线" : "已配对 · 中继离线";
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
  const note = $("sub-price-note");
  const info = $("sub-info");
  const isSubscribed = sub?.subscribed ?? false;

  card.classList.toggle("hidden", !st.loggedIn);
  if (!st.loggedIn) return;

  if (!sub) {
    statusText.textContent = "无法查询订阅状态，稍后重试";
    statusEl.className = "status-line warn";
    btn.textContent = "微信支付";
    btn.disabled = true;
    info.classList.add("hidden");
    return;
  }

  if (isSubscribed) {
    statusText.textContent = `已订阅 · 有效至 ${fmtDate(sub.planExpires)}`;
    statusEl.className = "status-line ok";
    const renew = sub.renewFee ?? 19.9;
    price.textContent = `¥${sub.nextFee ?? renew}`;
    note.textContent = "每月续费 · 到期前自动恢复";
    btn.textContent = `微信续费 ¥${renew}`;
    btn.disabled = false;
    info.classList.remove("hidden");
  } else {
    const isFirst = (sub as any).isFirst !== false;
    statusText.textContent = st.paired
      ? "订阅已到期 · 续费后设备自动上线"
      : "未订阅 · 订阅后即可配对手机";
    statusEl.className = "status-line warn";
    const renew = sub.renewFee ?? 19.9;
    price.textContent = `¥${sub.nextFee}`;
    note.textContent = isFirst ? `首月 · 之后每月 ¥${renew}` : "每月续费";
    btn.textContent = `微信支付 ¥${sub.nextFee}`;
    btn.disabled = false;
    info.classList.remove("hidden");
  }
}

// ---------- opencode 连接（外部服务，灵雀不代启） ----------

/** 把发现的地址回填到输入框并同步状态 */
function applyDiscoveredUrl(url: string, mode?: string) {
  ($("in-oc-url") as HTMLInputElement).value = url;
  const label = modeLabel(mode);
  $("oc-msg").textContent = `✅ 已发现并连接 ${url}${label ? `（${label}）` : ""}`;
  st = { ...st, agentRunning: true, agentUrl: url, agentMode: mode };
  refreshStatus();
}

$("btn-oc-discover").onclick = async () => {
  const btn = $("btn-oc-discover") as HTMLButtonElement;
  btn.disabled = true;
  $("oc-msg").textContent = "正在扫描本机 opencode…";
  try {
    const r = (await invoke("opencode_discover")) as { url: string; mode?: string };
    applyDiscoveredUrl(r.url, r.mode);
  } catch (e) {
    $("oc-msg").textContent = `❌ ${e}`;
    st = { ...st, agentRunning: false };
    refreshStatus();
  } finally {
    btn.disabled = false;
  }
};

$("btn-oc-connect").onclick = async () => {
  const url = ($("in-oc-url") as HTMLInputElement).value;
  const password = ($("in-oc-pass") as HTMLInputElement).value;
  const btn = $("btn-oc-connect") as HTMLButtonElement;
  btn.disabled = true;
  $("oc-msg").textContent = "连接中…";
  try {
    const r = (await invoke("opencode_connect", { url, password })) as {
      url: string;
      mode?: string;
    };
    const label = modeLabel(r.mode);
    $("oc-msg").textContent = `✅ 已连接 ${r.url}${label ? `（${label}）` : ""}`;
    st = { ...st, agentRunning: true, agentUrl: r.url, agentMode: r.mode };
    refreshStatus();
  } catch (e) {
    $("oc-msg").textContent = `❌ ${e}`;
    st = { ...st, agentRunning: false };
    refreshStatus();
  } finally {
    btn.disabled = false;
  }
};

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
// ---------- 订阅（支付在独立窗口 sub 中完成） ----------
$("btn-subscribe").onclick = async () => {
  try {
    await invoke("open_sub");
  } catch (e) {
    $("sub-msg").textContent = `❌ ${e}`;
  }
};

// ---------- 初始化 ----------
async function init() {
  listen("engine-status", (e) => {
    const p = e.payload as Partial<St>;
    st = { ...st, ...p };
    // 后台自动发现/重连后同步地址输入框（用户正在编辑时不打断）
    if (p.agentUrl) {
      const input = $("in-oc-url") as HTMLInputElement;
      if (document.activeElement !== input) input.value = p.agentUrl;
    }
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
    if (settings.opencode_url) {
      ($("in-oc-url") as HTMLInputElement).value = settings.opencode_url;
      st.agentUrl = settings.opencode_url;
    }
    if (settings.opencode_password) {
      ($("in-oc-pass") as HTMLInputElement).value = settings.opencode_password;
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
