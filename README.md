# Lingque 🐦

**Protect your spine. Control your AI coding agent from the couch.**

Lingque lets you leave your chair and keep coding via your phone — dispatch tasks, watch progress, approve permissions, all from the couch. Free your back and neck.

- 🛋️ Send tasks from your phone, see the AI think and use tools in real time
- ☁️ Official relay works out of the box — no public IP / Tailscale / ngrok needed
- 🔒 6-digit pairing code binds devices; session data stays on your machine

**[⬇️ Download macOS dmg](https://github.com/flying-nimbus-frog/lingque/releases/latest)**

> 中文版: [README_zh.md](README_zh.md)

## 🎬 Demo

Watch Lingque in action — pairing a device from the phone, then dispatching tasks:

<video src="https://github.com/flying-nimbus-frog/lingque/raw/main/assets/demo.mp4" controls width="100%"></video>

> 如果视频无法播放，也可以直接查看：[assets/demo.mp4](assets/demo.mp4)。

## 🛋️ Why Lingque

> You bought an ergonomic chair, a standing desk, a lumbar pillow... then realized the best way to protect your spine is to **leave the chair**.

Lingque lets you control the AI coding agent on your computer from your phone. Sit on the couch, lie in bed, walk around — your code keeps running, and you keep watching.

## ✨ Features

- 🛋️ **Lie Down and Code**: Step away from your desk without losing control — check progress, modify prompts, approve permissions, all from your phone
- 📱 **Mobile app (Flutter)**: Login → device list → sessions → real-time chat; commands go straight from your phone to your computer
- 🖥️ **Desktop app (Tauri widget)**: Account & pairing-code management, opencode engine start/stop
- 🤖 **Embedded opencode**: The desktop app bridges the relay to a local `opencode serve`; all session data lives in your local opencode
- 🔐 **Security**: Device-level pairing (6-digit code), per-account isolation, TLS end-to-end, rate limiting
- 🧠 **Visible thinking process**: Model reasoning is shown collapsed; tool execution details expand on demand
- 🌐 **Any network**: Works over 4G/5G/WiFi — no LAN requirement

## ⚖️ Why Not Just Use Tailscale?

| | Lingque | Tailscale + opencode serve | OpenCode Mobile |
|---|---------|---------------------------|-----------------|
| Setup | Account + pairing code | Install Tailscale on both devices | Install app + configure tunnel |
| Network | Works anywhere (4G/5G) | Same Tailscale network | Same LAN or manual tunnel |
| Account system | Built-in, multi-device | None (Tailscale handles auth) | None |
| Relay | Official, zero-config | Self-hosted | Self-hosted (Cloudflare/ngrok) |
| Platforms | Desktop (Tauri) + Mobile (Flutter) | Any browser | Android only |
| Open to | Non-technical users | Tailscale-savvy users | Technical users |

> **Lingque is for people who want to lie down and code, not set up a VPN.**

## 🚀 Quick Start

### Option 1: Use the hosted relay (no deployment, recommended)

The project provides an official relay service — you only need the **clients**:

```
1. Computer: Install the desktop app → create an account → log in
2. Computer: Agent tab → start (opencode engine); working dir & model follow your local opencode config
3. Computer: Device tab → "Issue pairing code" → note the 6-digit code
4. Phone: Install the app → log in with the same account → tap the pending device → enter the pairing code
5. Done: Dispatch tasks from your phone; permissions are approved on your phone
```

> Sessions, code, and agent data all stay on your computer locally. The relay only routes messages — it never stores your business content.

### Option 2: Self-host the relay (Docker, one command)

```bash
git clone https://github.com/flying-nimbus-frog/lingque.git && cd lingque/relay \
  && echo "RELAY_JWT_SECRET=$(openssl rand -hex 32)" > .env \
  && docker compose up -d --build
```

See `relay/README.md` for nginx reverse proxy, HTTPS, and systemd deployment.

## 🏗️ Architecture

```
Mobile app ──HTTPS/WSS──▶ Cloud relay ◀──WSS── Desktop app (embedded opencode serve)
  Flutter                 Python/FastAPI        Tauri + opencode
                              │
              Accounts · device pairing · command routing · event broadcast · heartbeats
```

| Component | Directory | Tech | Responsibility |
|-----------|-----------|------|----------------|
| Relay | `relay/` | Python + FastAPI + WebSocket | Accounts, device pairing, routing, presence |
| Desktop | `desktop/` | Tauri (Rust + Web) | Pairing codes, relay↔opencode bridge, logs |
| Mobile | `mobile/` | Flutter | Remote control UI, approvals |
| Protocol | `PROTOCOL.md` | WebSocket JSON | Contract between the three parties |

## 🔐 Security Design

- **Device-level pairing**: The computer generates a 6-digit code; the phone enters it to bind — devices on the same account can't see each other
- **Account isolation**: All data is isolated by `user_id`
- **Rate limiting**: Register / login / pairing all rate-limited
- **Transport**: TLS everywhere (HTTPS/WSS)

## 🧱 Tech Stack

- Relay: Python 3.12 · FastAPI · WebSocket · SQLite
- Desktop: Rust · Tauri 2 · tokio · reqwest
- Mobile: Flutter 3 · http · web_socket_channel
- Deployment: Docker Compose · nginx · Caddy

## 📂 Repository Layout

```
lingque/
├── relay/       # Cloud relay server (incl. Docker deployment)
├── desktop/     # Desktop app (Tauri)
├── mobile/      # Mobile app (Flutter)
├── docs/        # Architecture design docs
├── PROTOCOL.md  # Communication protocol
└── v1-expo/     # Early prototype (archived)
```

## 🤝 Acknowledgements

- [opencode](https://github.com/anomalyco/opencode) — the agent engine embedded by the desktop app (process-level embedding; its source is untouched)

## 📄 License

MIT License — see [LICENSE](LICENSE).
