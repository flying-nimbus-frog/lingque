// 灵雀悬浮按钮 + 深色面板注入（运行于 opencode 官方 WebView，origin=127.0.0.1:4097）
// 精简版：悬浮球（纯色圆点，可拖动、记忆位置）点击展开深色面板，只含 账号 + 设备。
(function () {
  var LOGO_B64 = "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";
  function esc(s) {
    return String(s == null ? "" : s)
      .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
  }
  var DEFAULT_RELAY = "https://relay.zhileai.net";

  function init() {
    if (document.getElementById("lq-panel")) return;
    var api = window.__TAURI__;
    var invoke = api && api.core.invoke;
    var listen = api && api.event.listen;

    var st = document.createElement("style");
    st.id = "lq-style";
    st.textContent =
      "#lq-ball{position:fixed;z-index:2147483000;width:38px;height:38px;border-radius:50%;display:flex;align-items:center;justify-content:center;cursor:grab;border:1px solid rgba(255,255,255,.22);background:linear-gradient(135deg,#2f6bff,#22d3ee);color:#fff;font-size:15px;font-weight:700;padding:0;box-shadow:0 4px 16px rgba(0,0,0,.5);touch-action:none;user-select:none}" +
      "#lq-ball:active{cursor:grabbing}" +
      "#lq-ball img{width:30px;height:30px;border-radius:50%;pointer-events:none}" +
      "#lq-panel{position:fixed;z-index:2147483001;width:296px;max-height:calc(100vh - 32px);overflow-y:auto;background:#1a1a1a;border:1px solid rgba(255,255,255,.12);border-radius:12px;padding:14px;box-shadow:0 16px 44px rgba(0,0,0,.6);display:none;font-family:inherit;color:#e5e7eb}" +
      "#lq-panel.show{display:block}" +
      "#lq-panel *{box-sizing:border-box}" +
      "#lq-panel .row{display:flex;align-items:center;justify-content:space-between;gap:8px}" +
      "#lq-panel .email{font-size:12px;font-weight:600;color:#e5e7eb;word-break:break-all;flex:1}" +
      "#lq-panel .sec{font-size:11px;font-weight:600;color:#9ca3af;text-transform:uppercase;letter-spacing:.4px;margin:14px 0 8px}" +
      "#lq-panel .field{font-size:12px;width:100%;background:#202020;border:1px solid rgba(255,255,255,.1);border-radius:8px;color:#e5e7eb;padding:8px 10px;margin-bottom:8px;outline:none}" +
      "#lq-panel .field:focus{border-color:#3b82f6}" +
      "#lq-panel .field.opt{margin-bottom:0}" +
      "#lq-panel .grid{display:grid;grid-template-columns:1fr 1fr;gap:8px}" +
      "#lq-panel .grid2{display:grid;grid-template-columns:1fr 1fr;gap:8px;margin-top:10px}" +
      "#lq-panel .keyRow{display:flex;align-items:center;gap:8px;padding:7px 0;border-top:1px solid rgba(255,255,255,.07)}" +
      "#lq-panel .keyName{font-size:12px;color:#d1d5db;flex:0 0 90px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}" +
      "#lq-panel .keyVal{font-size:11px;font-family:monospace;color:#9ca3af;flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}" +
      "#lq-panel .mini{border:0;background:transparent;color:#60a5fa;cursor:pointer;font-size:11px;padding:2px 4px}" +
      "#lq-panel .mini.del{color:#f87171}" +
      "#lq-panel .btn{border:0;border-radius:8px;padding:9px;font-size:12px;font-weight:600;cursor:pointer;color:#fff;font-family:inherit}" +
      "#lq-panel .btn.pri{background:#2563eb;width:100%}" +
      "#lq-panel .btn.pri:hover{background:#1d4ed8}" +
      "#lq-panel .btn.gho{background:transparent;color:#d1d5db;border:1px solid rgba(255,255,255,.15);width:100%}" +
      "#lq-panel .btn.dng{background:transparent;color:#f87171;border:1px solid rgba(248,113,113,.4)}" +
      "#lq-panel .btn.dng:hover{background:rgba(248,113,113,.12)}" +
      "#lq-panel .stat{font-size:12px;color:#d1d5db;padding:4px 0}" +
      "#lq-panel .dot{display:inline-block;width:8px;height:8px;border-radius:50%;margin-right:6px;vertical-align:middle}" +
      "#lq-panel .code{font-family:monospace;letter-spacing:4px;font-size:22px;font-weight:700;color:#60a5fa;text-align:center;padding:10px;background:#161b26;border-radius:10px;margin:6px 0 2px}" +
      "#lq-panel .hint{font-size:11px;color:#9ca3af;margin-bottom:8px}" +
      "#lq-panel .err{font-size:11px;color:#f87171;margin-top:8px;min-height:14px}";
    document.head.appendChild(st);

    // 悬浮球（纯色圆点）
    var ball = document.createElement("button");
    ball.id = "lq-ball";
    ball.title = "灵雀 · 账户与设备";
    ball.innerHTML = '<img src="data:image/png;base64,' + LOGO_B64 + '" alt="灵雀">';
    document.body.appendChild(ball);

    var panel = document.createElement("div");
    panel.id = "lq-panel";
    panel.innerHTML =
      '<div id="lq-login">' +
      '<input class="field" id="lq-email" placeholder="邮箱" spellcheck="false">' +
      '<input class="field opt" id="lq-pass" type="password" placeholder="密码">' +
      '<div class="grid2"><button class="btn pri" id="lq-btn-login">登录</button><button class="btn gho" id="lq-btn-reg">注册</button></div>' +
      "</div>" +
      '<div id="lq-account" style="display:none"><div class="row"><span class="email" id="lq-emailview">已登录</span><button class="btn dng" id="lq-btn-logout" style="padding:6px 12px">退出登录</button></div></div>' +
      '<div id="lq-dev" style="margin-top:14px"></div>' +
      '<div class="sec">API 密钥</div>' +
      '<div id="lq-keys" style="margin-bottom:8px"></div>' +
      '<div id="lq-keyadd"></div>' +
      '<div class="err" id="lq-err"></div>';
    document.body.appendChild(panel);

    // ---------- 品牌化：弱化 opencode 印记 → 灵雀 ----------
    function brandOnce() {
      try { document.title = "灵雀 Lingque"; } catch (_) {}
      // 替换 opencode 品牌的 logo 图（favicon / alt、src 含 opencode 的图）
      try {
        document.querySelectorAll('img[src*="favicon"],img[src*="opencode"],img[alt*="opencode"],img[alt*="OpenCode"]')
          .forEach(function (img) { img.src = "data:image/png;base64," + LOGO_B64; });
      } catch (_) {}
      // 替换可见文本中的 OpenCode/opencode → 灵雀 Lingque
      try {
        var w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
          acceptNode: function (n) {
            if (!n.nodeValue || !n.nodeValue.trim()) return NodeFilter.FILTER_REJECT;
            var t = n.parentNode && n.parentNode.nodeName;
            if (t === "SCRIPT" || t === "STYLE" || t === "TEXTAREA" || t === "INPUT" || t === "OPTION") return NodeFilter.FILTER_REJECT;
            // 排除灵雀面板/悬浮球内部（provider 名等应保持原样，不被品牌化替换）
            var el = n.parentElement;
            while (el) {
              if (el.id === "lq-panel" || el.id === "lq-ball") return NodeFilter.FILTER_REJECT;
              el = el.parentElement;
            }
            return NodeFilter.FILTER_ACCEPT;
          }
        });
        var arr = [], x; while ((x = w.nextNode())) arr.push(x);
        arr.forEach(function (n) {
          var t = n.nodeValue, r = t.replace(/\bOpenCode\b/g, "灵雀 Lingque").replace(/\bopencode\b/g, "灵雀 Lingque");
          if (r !== t) n.nodeValue = r;
        });
      } catch (_) {}
    }
    brandOnce();
    if (window.MutationObserver) {
      new MutationObserver(function () { brandOnce(); }).observe(document.body, { childList: true, subtree: true });
    }

    // 位置持久化
    var KEY = "lq-btn-pos", BW = 38, PW = 296;
    var pos = null; try { pos = JSON.parse(localStorage.getItem(KEY)); } catch (_) {}
    var L = (pos && pos.l != null) ? pos.l : 14;
    var T = (pos && pos.t != null) ? pos.t : (window.innerHeight - 14 - BW);
    function setPos() {
      var margin = 8, W = window.innerWidth, H = window.innerHeight;
      // 球也 clamp 进当前视口：窗口缩小后把上次越界坐标拉回可视范围
      L = Math.max(margin, Math.min(W - BW - margin, L));
      T = Math.max(margin, Math.min(H - BW - margin, T));
      ball.style.left = L + "px"; ball.style.top = T + "px";
      // 左右：球右侧放不下则放左侧，且都 clamp 进视口
      var pl = L + BW + 10;
      if (pl + PW > W - margin) pl = L - PW - 10;
      pl = Math.max(margin, Math.min(W - margin - PW, pl));
      // 上下：按面板实际高度 clamp，避免被窗口底部/顶部裁剪
      var PH = panel.offsetHeight || 300;
      var pt = Math.max(margin, Math.min(H - margin - PH, T));
      panel.style.left = pl + "px"; panel.style.top = pt + "px";
    }
    function savePos() { try { localStorage.setItem(KEY, JSON.stringify({ l: L, t: T })); } catch (_) {} }
    setPos();
    // 窗口尺寸变化：把球/面板拉回可视范围并记忆修正后的位置
    window.addEventListener("resize", function () { setPos(); savePos(); });

    // 拖拽
    var dragging = false, moved = false, sx = 0, sy = 0, sl = 0, stTop = 0;
    ball.addEventListener("pointerdown", function (e) { dragging = true; moved = false; sx = e.clientX; sy = e.clientY; sl = L; stTop = T; try { ball.setPointerCapture(e.pointerId); } catch (_) {} e.preventDefault(); });
    ball.addEventListener("pointermove", function (e) { if (!dragging) return; var dx = e.clientX - sx, dy = e.clientY - sy; if (!moved && (Math.abs(dx) > 3 || Math.abs(dy) > 3)) moved = true; if (moved) { L = Math.max(0, Math.min(window.innerWidth - BW, sl + dx)); T = Math.max(0, Math.min(window.innerHeight - BW, stTop + dy)); setPos(); } });
    ball.addEventListener("pointerup", function (e) { if (!dragging) return; dragging = false; try { ball.releasePointerCapture(e.pointerId); } catch (_) {} if (moved) savePos(); else togglePanel(); });
    ball.addEventListener("pointercancel", function () { dragging = false; });

    function setErr(m) { var e = document.getElementById("lq-err"); if (e) e.textContent = m || ""; }
    function show(id, on) { var el = document.getElementById(id); if (el) el.style.display = on ? "" : "none"; }

    function renderDev(d) {
      var box = document.getElementById("lq-dev");
      var html = "";
      if (!d.loggedIn) { html = '<div class="stat">请先登录账号后配对设备。</div>'; }
      else if (!subState || !subState.subscribed) {
        // 未订阅：提示 + 跳转小窗口订阅（所有支付动作都在电脑端完成）
        html = '<div class="stat" style="color:#f59e0b">手机远控需要订阅' +
          (subState && subState.isFirst ? '（首月特惠 ¥4.9）' : '（每月 ¥19.9）') +
          '</div><button class="btn pri" id="lq-btn-sub" style="margin-top:4px">去订阅</button>';
      }
      else if (d.pending) {
        html = '<div class="stat">在手机 App 输入配对码：</div><div class="code">' + esc(d.pairingCode || "------") + '</div><div class="hint">' + esc(d.expiresIn ? d.expiresIn + " 秒内有效" : "") + '</div><div class="grid2"><button class="btn gho" id="lq-btn-pair2">重出码</button><button class="btn dng" id="lq-btn-unbind">解绑</button></div>';
      }
      else if (d.paired) {
        html = '<div class="stat"><span class="dot" style="background:' + (d.online ? "#4ade80" : "#fbbf24") + '"></span>' + (d.online ? "设备在线 · 已配对" : "已配对 · 离线") + '</div><div class="grid"><button class="btn pri" id="lq-btn-pair">出配对码</button><button class="btn dng" id="lq-btn-unbind">解绑</button></div>';
      }
      else { html = '<div class="stat"><span class="dot" style="background:#6b7280"></span>尚未绑定设备</div><button class="btn pri" id="lq-btn-pair" style="margin-top:4px">出配对码</button>'; }
      box.innerHTML = html;
      var p1 = document.getElementById("lq-btn-pair"); if (p1) p1.onclick = pairNow;
      var p2 = document.getElementById("lq-btn-pair2"); if (p2) p2.onclick = pairNow;
      var u = document.getElementById("lq-btn-unbind"); if (u) u.onclick = unbindNow;
      var sb = document.getElementById("lq-btn-sub"); if (sb) sb.onclick = gotoSub;
    }

    function render(p) {
      p = p || {};
      var loggedIn = !!p.loggedIn, email = p.email || "已登录";
      show("lq-login", !loggedIn);
      show("lq-account", loggedIn);
      if (loggedIn) document.getElementById("lq-emailview").textContent = email;
      renderDev(p);
      setPos(); // 面板内容高度变化后重定位，避免溢出
    }
    function refresh() {
      if (!invoke) return;
      Promise.all([
        invoke("engine_status"),
        invoke("subscription_status").catch(function () { return null; })
      ])
        .then(function (rs) { subState = rs[1] || null; render(rs[0]); })
        .catch(function (e) { subState = null; setErr("状态获取失败:" + (e && e.message ? e.message : e)); });
    }

    function togglePanel() {
      if (panel.classList.contains("show")) { panel.classList.remove("show"); return; }
      refresh(); panel.classList.add("show");
    }

    function doAccount(kind) {
      setErr(""); var email = document.getElementById("lq-email").value.trim();
      var pass = document.getElementById("lq-pass").value;
      if (!email || !pass) { setErr("请输入邮箱和密码"); return; }
      invoke(kind, { relayUrl: DEFAULT_RELAY, email: email, password: pass })
        .then(function () { refresh(); })
        .catch(function (e) { setErr(e && e.message ? e.message : String(e)); });
    }
    document.getElementById("lq-btn-login").onclick = function () { doAccount("account_login"); };
    document.getElementById("lq-btn-reg").onclick = function () { doAccount("account_register"); };
    document.getElementById("lq-btn-logout").onclick = function () {
      setErr("");
      if (invoke) invoke("account_logout").catch(function (e) { setErr("退出失败:" + (e && e.message ? e.message : e)); });
      statePending = null; refresh();
    };

    // ---------- API 密钥管理 ----------
    var keys = [];
    var revealMap = {};
    function maskKey(k) {
      if (!k) return "(未设置)";
      if (k.length <= 8) return "••••••••";
      return k.slice(0, 4) + "••••••••" + k.slice(-4);
    }
    function renderKeys() {
      var box = document.getElementById("lq-keys");
      if (!keys.length) { box.innerHTML = '<div class="keyRow" style="border-top:none"><span class="keyName" style="color:#9ca3af">无</span><span class="keyVal">可添加 provider 的 API Key</span></div>'; }
      else {
        box.innerHTML = keys.map(function (pr) {
          var name = esc(pr.name), typ = esc(pr.type || "api");
          var seen = revealMap[pr.name];
          var shown = seen ? esc(pr.key) : esc(maskKey(pr.key));
          var title = seen ? (pr.key ? "···" : "未设置") : "••••";
          return '<div class="keyRow"><span class="keyName" title="' + typ + '">' + name + '</span>' +
            '<span class="keyVal">' + shown + '</span>' +
            '<button class="mini" data-eye="' + name + '">' + (seen ? "隐藏" : "显示") + '</button>' +
            '<button class="mini del" data-del="' + name + '" title="删除">删</button></div>';
        }).join("");
      }
      box.querySelectorAll("[data-eye]").forEach(function (b) {
        b.onclick = function () {
          var n = b.getAttribute("data-eye");
          revealMap[n] = !revealMap[n];
          renderKeys();
        };
      });
      box.querySelectorAll("[data-del]").forEach(function (b) {
        b.onclick = function () {
          var n = b.getAttribute("data-del");
          if (!invoke) return;
          invoke("config_set", { provider: n, key: "", ocType: "api" })
            .then(loadKeys)
            .catch(function (e) { setErr("删除失败:" + (e && e.message ? e.message : e)); });
        };
      });
    }
    function loadKeys() {
      if (!invoke) { renderKeys(); return; }
      invoke("config_get").then(function (r) { keys = (r && r.providers) || []; renderKeys(); })
        .catch(function () { keys = []; renderKeys(); });
    }
    function renderKeyAdd() {
      var box = document.getElementById("lq-keyadd");
      box.innerHTML = '<div class="keyRow" style="border-top:none">' +
        '<input class="field opt" id="lq-kn" placeholder="提供商标识" style="flex:1">' +
        '<input class="field opt" id="lq-kv" type="password" placeholder="API Key" style="flex:1.6">' +
        '<button class="btn pri" id="lq-kadd" style="width:auto;padding:8px 12px">设置</button></div>';
      document.getElementById("lq-kadd").onclick = function () {
        var n = document.getElementById("lq-kn").value.trim();
        var v = document.getElementById("lq-kv").value.trim();
        if (!n || !v) { setErr("请填写提供商标识和 API Key"); return; }
        if (!invoke) return;
        invoke("config_set", { provider: n, key: v, ocType: "api" })
          .then(function () { document.getElementById("lq-kv").value = ""; setErr("已保存"); loadKeys(); revealMap = {}; })
          .catch(function (e) { setErr("保存失败:" + (e && e.message ? e.message : e)); });
      };
    }
    renderKeyAdd();
    loadKeys();

    function pairNow() {
      setErr(""); if (!invoke) return;
      // 出码前校验订阅：未订阅直接引导付费（订阅信息只在电脑端展示）
      invoke("subscription_status")
        .then(function (sub) {
          if (!sub || !sub.subscribed) { setErr("手机远控需要订阅（首月 ¥4.9），请在灵雀小窗口完成订阅"); gotoSub(); return; }
          doPair();
        })
        .catch(function () { setErr("无法确认订阅状态，请先在小窗口登录后重试"); gotoSub(); });
    }
    function doPair() {
      invoke("device_register").then(function (r) { statePending = { code: r && r.pairingCode, exp: r && r.expiresIn }; refresh(); }).catch(function (e) { setErr("出码失败:" + (e && e.message ? e.message : e)); });
    }
    function gotoSub() { if (invoke) invoke("focus_device").catch(function () {}); }
    function unbindNow() {
      setErr(""); if (!invoke) return;
      invoke("device_unbind").then(function () { refresh(); }).catch(function (e) { setErr("解绑失败:" + (e && e.message ? e.message : e)); });
    }
    var statePending = null;
    var subState = null;

    var origRender = render;
    render = function (p) { p = p || {}; if (statePending && p.pending) { p.pairingCode = statePending.code; p.expiresIn = statePending.exp; } origRender(p); };

    document.addEventListener("click", function (e) {
      if (panel.classList.contains("show") && !panel.contains(e.target) && !ball.contains(e.target)) panel.classList.remove("show");
    });
    if (listen) listen("engine-status", function (e) { render(e.payload || {}); });
    refresh();
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", init);
  else init();
})();
