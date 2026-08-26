import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow, LogicalSize, PhysicalPosition, primaryMonitor } from "@tauri-apps/api/window";

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;
const win = getCurrentWindow();

const DEFAULT_RELAY = "https://relay.zhileai.net";
const SIZE_DROP = { w: 48, h: 48 };
const SIZE_FULL = { w: 360, h: 50 }; // 头部条：尺寸固定；浮层卡片悬在其下，窗口高度随浮层加高
const MARGIN = 12;

// ---------- 状态 ----------
let st: Record<string, boolean | string | number> = {
  paired: false,
  pending: false,
  loggedIn: false,
  online: false,
  agentRunning: false,
  agentModel: "",
  email: "",
  collapsed: true, // true=水滴 / false=展开面板
  page: "device", // 展开态当前页：device / agent
};

// ---------- 窗口控制 ----------
async function applySnap() {
  const mon = await primaryMonitor();
  if (!mon) return;
  const outer = await win.outerSize();
  await win.setPosition(
    new PhysicalPosition(mon.size.width - outer.width - MARGIN, MARGIN)
  );
}

// 窗口高度 = 头部条(50) + 浮层卡片高度（有卡片时）；卡片浮动在头部条下方，不遮挡、不裁剪
async function fitWindow() {
  if (!!st.collapsed) return;
  await new Promise((r) => requestAnimationFrame(() => r(null)));
  const ov = $("overlay");
  const extra = ov.classList.contains("hidden") ? 0 : ov.offsetHeight + 16;
  await win.setSize(new LogicalSize(SIZE_FULL.w, SIZE_FULL.h + extra));
  await applySnap();
}

async function setMode(mode: "drop" | "panel", save: boolean) {
  if (mode === "panel") closeSettings();
  st.collapsed = mode === "drop";
  $("view-drop").classList.toggle("hidden", mode !== "drop");
  $("view-full").classList.toggle("hidden", mode !== "panel");
  if (mode === "panel") {
    await fitWindow();
  } else {
    await win.setSize(new LogicalSize(SIZE_DROP.w, SIZE_DROP.h));
    await applySnap();
  }
  if (save) {
    await invoke("window_prefs_save", { collapsed: st.collapsed });
  }
  updatePills();
  if (mode === "panel") void win.setFocus();
}

// ---------- 浮层卡片调度 ----------
// 设备 / Agent / 账号 三张浮层卡互斥；p=null 时收起浮层（仅留头部条）
function showPage(p: "device" | "agent" | "account" | null) {
  $("page-device").classList.toggle("hidden", p !== "device");
  $("page-agent").classList.toggle("hidden", p !== "agent");
  $("page-account").classList.toggle("hidden", p !== "account");
  $("overlay").classList.toggle("hidden", p === null);
  $("head-device").classList.toggle("active", p === "device");
  $("head-agent").classList.toggle("active", p === "agent");
  if (p !== null && p !== "account") st.page = p;
  void fitWindow();
}

// ---------- 账号卡 ----------
async function openSettings() {
  // 确保在展开态下显示，避免迷你窗口裁剪卡片
  if (!!st.collapsed) {
    await setMode("panel", true);
    void win.setFocus();
  }
  showPage("account");
}
function closeSettings() {
  showPage(null);
}

// ---------- 状态刷新 ----------
function refreshStatus() {
  const loggedIn = !!st.loggedIn;

  // 水滴 + 头部胶囊
  updatePills();

  // 引导卡：未登录 / 待配对 / 已配对
  $("stage-login").classList.toggle("hidden", loggedIn);
  $("stage-pair").classList.toggle("hidden", !loggedIn || !!st.paired);
  $("stage-ready").classList.toggle("hidden", !loggedIn || !st.paired);

  // 待配对卡
  const pairBtn = $("btn-stage-pair") as HTMLButtonElement;
  pairBtn.disabled = !!st.pending;
  pairBtn.textContent = st.pending ? "等待手机确认…" : "出配对码";
  $("pairing-box").classList.toggle("hidden", !st.pending);
  $("btn-stage-unpair").classList.toggle("hidden", !st.pending && !st.paired);
  if (st.pending && !st.paired) {
    $("pair-hint").textContent = "等待手机确认配对";
  } else {
    $("pair-hint").textContent = "出配对码，手机确认";
  }

  // 已配对卡
  if (st.paired) {
    const online = !!st.online;
    $("ready-title").textContent = online ? "已配对 · 在线" : "已配对 · 离线";
    $("ready-sub").textContent = online
      ? "手机 App 打开即可连接，本机 opencode 正在为您服务。"
      : "电脑未连接中继，手机暂时无法访问；稍候将自动重连。";
  }

  // 账号区块（设置弹窗内）
  $("login-box").classList.toggle("hidden", loggedIn);
  $("account-info").classList.toggle("hidden", !loggedIn);
  if (loggedIn) $("account-email").textContent = String(st.email || "已登录");
  updateAccountLabel();

  // Agent 页
  const running = !!st.agentRunning;
  $("agent-page-title").textContent = running ? "Agent · 运行中" : "Agent · 已停止";
  const toggle = $("btn-agent-toggle") as HTMLButtonElement;
  toggle.textContent = running ? "停止 Agent" : "启动 Agent";
  toggle.className = running ? "ghost danger" : "primary";

  void fitWindow();
}

function setChip(el: HTMLElement, text: string, cls = "") {
  el.textContent = text;
  el.classList.remove("green", "amber", "red");
  if (cls) el.classList.add(cls);
}

let statusTimer: ReturnType<typeof setTimeout> | undefined;
function showStatus(text: string) {
  $("status-msg").textContent = text;
  clearTimeout(statusTimer);
  statusTimer = setTimeout(() => {
    $("status-msg").textContent = "";
  }, 6000);
}

function truncate(s: string, n: number) {
  const c = [...s];
  return c.length > n ? c.slice(0, n).join("") + "…" : s;
}

// 账号状态按钮：未登录显示「未登录」，已登录显示用户名（限长、绿色）
function updateAccountLabel() {
  const loggedIn = !!st.loggedIn;
  const label = loggedIn ? truncate(String(st.email || "已登录"), 12) : "未登录";
  $("head-acc-label").textContent = label;
  $("btn-head-settings").classList.toggle("ok", loggedIn);
}

function updatePills() {
  const loggedIn = !!st.loggedIn;
  const online = !!st.online;

  // 设备状态胶囊
  let devText = "设备 · 未登录";
  let devCls = "";
  if (loggedIn && !st.paired) {
    devText = st.pending ? "设备 · 待配对" : "设备 · 未绑定";
    devCls = !!st.pending ? "amber" : "";
  } else if (loggedIn) {
    devText = online ? "设备 · 已配对" : "设备 · 离线";
    devCls = online ? "green" : "red";
  }
  setChip($("head-device"), devText, devCls);

  // Agent 状态胶囊
  const agentText = st.agentRunning ? "Agent · 运行中" : "Agent · 已停止";
  const agentCls = !!st.agentRunning ? "green" : "";
  setChip($("head-agent"), agentText, agentCls);

  // 水滴状态色（未登录灰 / 待配对琥珀 / 已配对绿）
  const drop = $("drop-btn");
  drop.className = "drop-btn";
  if (loggedIn && st.paired) {
    drop.classList.add(online ? "ok" : "warn");
  } else if (loggedIn && st.pending) {
    drop.classList.add("warn");
  }
}

// ---------- 账号 ----------
async function loginHandler() {
  try {
    const user = await invoke("account_login", {
      relayUrl: DEFAULT_RELAY,
      email: ($("in-email") as HTMLInputElement).value,
      password: ($("in-pass") as HTMLInputElement).value,
    });
    st.loggedIn = true;
    st.email = (user as any).email || "";
    $("account-msg").textContent = `✅ 已登录 ${st.email}`;
    refreshStatus();
  } catch (e) {
    $("account-msg").textContent = `❌ ${e}`;
    refreshStatus();
  }
}

async function registerHandler() {
  try {
    const user = await invoke("account_register", {
      relayUrl: DEFAULT_RELAY,
      email: ($("in-email") as HTMLInputElement).value,
      password: ($("in-pass") as HTMLInputElement).value,
    });
    st.loggedIn = true;
    st.email = (user as any).email || "";
    $("account-msg").textContent = `✅ 已注册并登录 ${st.email}`;
    refreshStatus();
  } catch (e) {
    $("account-msg").textContent = `❌ ${e}`;
    refreshStatus();
  }
}

async function logoutHandler() {
  await invoke("device_unbind");
  st = { ...st, loggedIn: false, paired: false, pending: false, email: "" };
  $("account-msg").textContent = "已退出登录";
  refreshStatus();
}

// ---------- 设备 ----------
async function pairHandler() {
  try {
    const r = (await invoke("device_register")) as { pairingCode: string; expiresIn: number };
    st.pending = true;
    $("pairing-code").textContent = r.pairingCode.split("").join(" ");
    refreshStatus();
  } catch (e) {
    showStatus(`❌ ${e}`);
  }
}

async function agentToggleHandler() {
  if (st.agentRunning) {
    try {
      await invoke("agent_stop");
      st.agentRunning = false;
      showStatus("🛑 opencode 已停止");
    } catch (e) {
      showStatus(`❌ ${e}`);
    }
  } else {
    try {
      showStatus("⏳ 正在启动 opencode…");
      await invoke("agent_start");
      st.agentRunning = true;
      showStatus("✅ opencode 已启动");
    } catch (e) {
      showStatus(`❌ 启动失败: ${e}`);
    }
  }
  refreshStatus();
}

async function agentModelSaveHandler() {
  const model = ($("in-agent-model") as HTMLInputElement).value.trim();
  const variant = ($("in-agent-variant") as HTMLSelectElement).value;
  try {
    await invoke("agent_model_save", { model, variant });
    showStatus(`✅ 已保存: ${model || "跟随默认"} · 思考${variant === "off" ? "关闭" : variant === "high" ? "高" : variant === "max" ? "最高" : "低"}`);
  } catch (e) {
    showStatus(`❌ 保存失败: ${e}`);
  }
}

// ---------- 浮层切换（头部胶囊） ----------
// 点击目标：未显示则弹出对应浮层；已显示则收起浮层
function togglePage(p: "device" | "agent") {
  const shown = !$(p === "device" ? "page-device" : "page-agent").classList.contains("hidden");
  if (shown) {
    showPage(null);
  } else {
    showPage(p);
  }
}

function deviceChipHandler() {
  if (!!st.collapsed) void setMode("panel", true);
  const wasShown = !$("page-device").classList.contains("hidden");
  if (wasShown) {
    showPage(null);
    return;
  }
  if (!st.loggedIn) {
    showPage("account");
    return;
  }
  showPage("device");
  if (!st.paired && !st.pending) {
    void pairHandler();
  }
}

function agentChipHandler() {
  if (!!st.collapsed) void setMode("panel", true);
  togglePage("agent");
}

// 账号按钮：点一下弹出账号卡片，再点一下收起
function settingsToggle() {
  if ($("page-account").classList.contains("hidden")) {
    openSettings();
  } else {
    closeSettings();
  }
}

async function unbindHandler() {
  await invoke("device_unbind");
  st = { ...st, paired: false, pending: false };
  refreshStatus();
}

// ---------- 初始化 ----------
async function init() {
  // 透明窗口：关掉 macOS 窗口阴影与窗口背景，避免边缘出现一圈黑线
  void win.setShadow(false);
  void win.setBackgroundColor([0, 0, 0, 0]);
  // 绑定事件
  // 水滴：点击展开为面板（轻点展开，按住拖动为拖拽窗口）
  $("drop-btn").onclick = () => void setMode("panel", true);
  // 面板头部 logo：收起为水滴
  $("head-logo").onclick = (e) => {
    e.stopPropagation();
    void setMode("drop", true);
  };
  $("btn-head-settings").onclick = settingsToggle;
  // 按 Esc 关闭账号卡片
  window.addEventListener("keydown", (e) => {
    if (e.key === "Escape") closeSettings();
  });
  $("btn-stage-login").onclick = openSettings;
  $("btn-stage-pair").onclick = pairHandler;
  $("btn-stage-unpair").onclick = unbindHandler;
  $("btn-stage-unpair2").onclick = unbindHandler;
  $("head-device").onclick = deviceChipHandler;
  $("head-agent").onclick = agentChipHandler;
  $("btn-agent-toggle").onclick = agentToggleHandler;
  $("btn-agent-save").onclick = agentModelSaveHandler;
  $("btn-login").onclick = loginHandler;
  $("btn-register").onclick = registerHandler;
  $("btn-logout").onclick = logoutHandler;
  $("btn-logout-cancel").onclick = closeSettings;

  // 引擎状态推送
  listen("engine-status", (e) => {
    st = { ...st, ...(e.payload as Record<string, boolean | string>) };
    refreshStatus();
  });

  // 默认只显示头部条，浮层卡片由用户点击弹出
  showPage(null);

  // 加载配置
  try {
    const settings = (await invoke("settings_get")) as any;
    if (settings.email) {
      ($("in-email") as HTMLInputElement).value = settings.email;
      st.email = settings.email;
    }
    if (typeof settings.window_collapsed === "boolean") st.collapsed = settings.window_collapsed;

    const s = (await invoke("engine_status")) as typeof st;
    st = { ...st, ...s };
    refreshStatus();

    // 模型 / 思考力度
    try {
      const ag = (await invoke("agent_detect")) as { model: string; variant: string };
      if (ag.model && ag.model !== "opencode默认(未指定)") {
        ($("in-agent-model") as HTMLInputElement).value = ag.model;
      }
      const vi = ($("in-agent-variant") as HTMLSelectElement);
      if (["off", "low", "high", "max"].includes(ag.variant)) vi.value = ag.variant;
    } catch (e) {
      console.warn(`加载模型配置失败: ${e}`);
    }

    // 恢复窗口形态：水滴 / 面板
    const collapsed = !!st.collapsed;
    $("view-drop").classList.toggle("hidden", !collapsed);
    $("view-full").classList.toggle("hidden", collapsed);
    if (collapsed) {
      await win.setSize(new LogicalSize(SIZE_DROP.w, SIZE_DROP.h));
      await applySnap();
    } else {
      await fitWindow();
    }
    if (!collapsed) await win.setFocus();
  } catch (e) {
    console.error(`初始化失败: ${e}`);
  }
}

init();
