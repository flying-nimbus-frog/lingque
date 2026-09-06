#!/usr/bin/env node
// 构建时获取 opencode 官方二进制（跨平台），缓存到 src-tauri/resources/opencode/opencode.exe。
// 该目录已 gitignore，仓库不存储此大文件；缺失时自动下载，失败则报错退出。
//
// 复刻 opencode-ai 官方 postinstall 逻辑：从 npm 拉取平台对应的可选依赖包
// （如 opencode-darwin-arm64），取其 bin/opencode 作为引擎二进制。

import { spawnSync } from "node:child_process"
import os from "node:os"
import path from "node:path"
import fs from "node:fs"
import { fileURLToPath } from "node:url"

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const TARGET = path.join(
  __dirname,
  "..",
  "src-tauri",
  "resources",
  "opencode",
  "opencode.exe",
)
const LICENSE_SRC_TARGET = path.join(
  __dirname,
  "..",
  "src-tauri",
  "resources",
  "opencode",
  "LICENSE",
)

const platformMap = { darwin: "darwin", linux: "linux", win32: "windows" }
const archMap = { x64: "x64", arm64: "arm64", arm: "arm" }
const platform = platformMap[os.platform()] ?? os.platform()
// OPENCODE_TARGET_ARCH=x64/arm64 可覆盖目标架构（交叉打包 macOS 时用）
const arch = archMap[process.env.OPENCODE_TARGET_ARCH] ?? archMap[os.arch()] ?? os.arch()
const cross = process.env.OPENCODE_TARGET_ARCH !== undefined && arch !== archMap[os.arch()]
const sourceBinary = platform === "windows" ? "opencode.exe" : "opencode"
const base = `opencode-${platform}-${arch}`

function supportsAvx2() {
  if (arch !== "x64") return false
  if (platform === "linux") {
    try {
      return /(^|\s)avx2(\s|$)/i.test(fs.readFileSync("/proc/cpuinfo", "utf8"))
    } catch {
      return false
    }
  }
  if (platform === "darwin") {
    try {
      const r = spawnSync("sysctl", ["-n", "hw.optional.avx2_0"], {
        encoding: "utf8",
        timeout: 1500,
      })
      return r.status === 0 && (r.stdout || "").trim() === "1"
    } catch {
      return false
    }
  }
  return false
}

function candidatePackageNames() {
  // 交叉构建时目标机不可探测（本机 sysctl 无效），macOS x64 均按 AVX2 处理
  const baseline = !cross && arch === "x64" && !supportsAvx2()
  if (arch === "x64") return baseline ? [`${base}-baseline`, base] : [base, `${base}-baseline`]
  return [base]
}

function run(cmd, args, opts = {}) {
  const r = spawnSync(cmd, args, { encoding: "utf8", windowsHide: true, ...opts })
  return r
}

function fetchMeta() {
  const r = run("npm", ["view", "opencode-ai", "optionalDependencies", "--json"])
  if (r.status !== 0) throw new Error(`npm view opencode-ai 失败: ${r.stderr || r.stdout}`)
  const deps = JSON.parse(r.stdout)
  for (const name of candidatePackageNames()) {
    if (deps[name]) return { name, version: deps[name] }
  }
  // 无精确平台包时，查看 opencode-ai 最新版本并以其为版本号
  const v = run("npm", ["view", "opencode-ai", "version", "--json"])
  if (v.status !== 0) throw new Error("无法解析 opencode-ai 版本")
  return { name: candidatePackageNames()[0], version: JSON.parse(v.stdout) }
}

function tryInstall(name, version) {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "opencode-fetch-"))
  try {
    // npm pack 直取 tarball 解包：不受 npm 本机 cpu/os 过滤限制（交叉打包必需）
    let r = run("npm", [
      "pack",
      "--ignore-scripts",
      "--loglevel=error",
      "--pack-destination",
      tmp,
      `${name}@${version}`,
    ])
    if (r.status !== 0) {
      r = run("npm", [
        "pack",
        "--ignore-scripts",
        "--loglevel=error",
        "--pack-destination",
        tmp,
        "--registry=https://registry.npmmirror.com",
        `${name}@${version}`,
      ])
    }
    if (r.status !== 0) return null
    const tgz = fs.readdirSync(tmp).find((f) => f.endsWith(".tgz"))
    if (!tgz) return null
    const pkgDir = path.join(tmp, "pkg")
    fs.mkdirSync(pkgDir, { recursive: true })
    const t = run("tar", ["-xzf", path.join(tmp, tgz), "-C", pkgDir])
    if (t.status !== 0) return null
    const bin = path.join(pkgDir, "package", "bin", sourceBinary)
    if (!fs.existsSync(bin)) return null
    const data = fs.readFileSync(bin)
    return { data, bin }
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true })
  }
}

function verify(bin) {
  const r = spawnSync(bin, ["--version"], { encoding: "utf8", stdio: "ignore" })
  return r.status === 0
}

// 交叉校验：Mach-O 小端头 + 期望架构（arm64 / x86_64）
function verifyCross(bin) {
  const b = fs.readFileSync(bin)
  if (b.length < 12 || b.toString("latin1", 0, 4) !== "\xcf\xfa\xed\xfe") return false
  const cpu = b.readUInt32LE(4) // 小端 Mach-O：cputype 直接读
  const want = arch === "x64" ? 0x01000007 : 0x0100000c // CPU_TYPE_X86_64 / ARM64
  return cpu === want
}

function main() {
  // 交叉模式下目标二进制与本机架构不同，无法在本机执行校验；改用文件类型头判断
  if (fs.existsSync(TARGET) && (cross ? verifyCross(TARGET) : verify(TARGET))) {
    console.log("[opencode] 已存在可用的 opencode 二进制，跳过下载:", TARGET)
    return
  }

  const { name, version } = fetchMeta()
  console.log(`[opencode] 下载 opencode 二进制: ${name}@${version}`)

  let source = null
  for (const candidate of candidatePackageNames()) {
    // 优先精确平台包；npm 返回的 name 已在 fetchMeta 里确定
    if (candidate !== name) continue
    source = tryInstall(candidate, version)
    if (source) break
  }
  if (!source) {
    // 兜底：安装 opencode-ai 主包（其 postinstall 自行拉取）
    const r = run("npm", ["view", "opencode-ai", "dist.tarball"], { encoding: "utf8" })
    throw new Error(
      `无法下载 ${name}@${version}。请确认已安装 npm；或先执行 "bun install -g opencode-ai" 后重试。`,
    )
  }

  fs.mkdirSync(path.dirname(TARGET), { recursive: true })
  fs.writeFileSync(TARGET, source.data, { mode: 0o755 })
  fs.chmodSync(TARGET, 0o755)
  console.log("[opencode] 已写入:", TARGET)

  if (!fs.existsSync(LICENSE_SRC_TARGET)) {
    const lic = run("npm", ["view", "opencode-ai", "license"])
    fs.writeFileSync(
      LICENSE_SRC_TARGET,
      "opencode-ai is MIT licensed. See https://github.com/anomalyco/opencode/blob/main/LICENSE\n",
    )
  }
}

try {
  main()
} catch (e) {
  console.error("[opencode] 获取失败:", e.message)
  process.exit(1)
}
