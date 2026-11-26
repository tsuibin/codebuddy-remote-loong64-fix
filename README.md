# CodeBuddy Code 远程工作区在 loongarch64 上无法连接：三层独立根因

针对 CodeBuddy Code 2.187.0 在 **loongarch64 / AOSC OS** 远程主机上「连接远程工作区」连续失败的问题报告。排查结果是三个互相独立、依次暴露的缺陷，而不是一个故障。本文只做脱敏描述与通用化修复，不含任何真实主机地址、账号、密钥或凭据。

## 摘要

| 阶段 | 用户侧报错 | 真正原因 |
| --- | --- | --- |
| SSH 准备 / 自动安装 | `HOST_PREPARATION_CBC_INSTALL_FAILED (502, CBC_NPM_INSTALL_RUNTIME_RESOLVER_UNAVAILABLE)` | 控制端安装目录 group-writable，资产安全校验拒绝加载 `runtime-resolve.sh`；错误被 catch 统一改名 |
| 自动安装（若过了上一层） | 进程退出码 70 | 内置 Node bootstrap 只支持 x86_64/arm64/darwin，无 loongarch64 产物 |
| 连接远程工作区 | `serveFailed (unsupportedPlatform)` | `archFromNode()` 白名单只有 `x64`/`arm64`，而 Node 报 `process.arch === "loong64"` |
| 再次连接 | `SSH_CONNECTION_FAILED (502, HOST_PREPARATION_NOT_FOUND)` | 上一次 serve 失败后 preparation 被回收，直接连接没有重新做 host prep；是连带现象 |

修好前两层只能让 host preparation 报 `CBC compatible`；第三层不打补丁，`serve` 一定失败。三层都处理后连接恢复。

## 环境

- 控制端：loongarch64 Linux（AOSC OS），用户级 `npm install -g @tencent-ai/codebuddy-code` 到 `~/.npm-global`，版本 2.187.0（npm `latest`）。
- 远程端：另一台 loongarch64 Linux（AOSC OS 14.0.2），`ssh -p <PORT> <USER>@<REMOTE_HOST>`，root 或具备 sudo 的账户。
- 远程 Node：系统包 `nodejs-22` → v22.23.5 / npm 10.9.9。
- CodeBuddy Code：两端均为 2.187.0。`process.platform === "linux"`，**`process.arch === "loong64"`**。

> 注：`loong64` 是 Node.js 在本架构上的 `process.arch` 值；内核 `uname -m` 则是 `loongarch64`。两处字符串不同，补丁要同时认。

## 根因 1：控制端安装目录权限过宽，被误报为「缺少运行时解析脚本」

### 现象

```text
02:56:51 准备完成：CBC missing，版本 unknown，路径 not reported
02:56:51 开始安装 CodeBuddy Code 2.187.0 ...
请求失败：HOST_PREPARATION_CBC_INSTALL_FAILED（HTTP 502，
原因：CBC_NPM_INSTALL_RUNTIME_RESOLVER_UNAVAILABLE）
当前安装包缺少运行时解析脚本，无法确认目标端的 Node.js。
请升级或重新安装 CodeBuddy Code 后重试。
```

### 排查

报错文案说「脚本缺失 / 请升级」，但 2.187.0 已是 npm `latest`，且 `builtin/remote-host/runtime-resolve.sh` 实际存在。反查 2.187.0 的打包代码可见安装器在加载资产前做安全校验：

```js
// 资产校验：所有者可信 + 非 group/other writable
function trustedOwner(uid) { return uid === 0 || uid === process.getuid(); }
function isPrivateAssetMode(mode) {
  return process.platform === "win32" || (0o022 & mode) === 0;
}

async function readFixedScript(packageRoot, rel) { ... }

async function loadAssetsFromPackageRoot(packageRoot) {
  return {
    posix:           await readFixedScript(packageRoot, "builtin/remote-host/cbc-discovery-posix.sh"),
    windows:         await readFixedScript(packageRoot, "builtin/remote-host/cbc-discovery-windows.ps1"),
    runtimeResolver: await readFixedScript(packageRoot, "builtin/remote-host/runtime-resolve.sh"),
  };
}

async function runCbcNpmInstallOverSsh(opts) {
  if (opts.shell === "posix") {
    const load = opts.loadRuntimeResolver ??
      (async root => (await loadAssetsFromPackageRoot(root)).runtimeResolver.toString("utf8"));
    try { script = await load(opts.packageRoot); }
    catch { throw new CbcNpmInstallSshError("CBC_NPM_INSTALL_RUNTIME_RESOLVER_UNAVAILABLE"); }
  }
  ...
}
```

`readFixedScript` 会对 `packageRoot`、资产父目录、资产文件本身分别检查 owner 与 mode；任一失败会抛 `ASSET_UNSAFE_PATH` / `ASSET_NOT_REGULAR_FILE`，但外层 `catch` 把它统一包装成 `CBC_NPM_INSTALL_RUNTIME_RESOLVER_UNAVAILABLE`，这就是文案误导的来源。

控制端用户 umask 为 `002`，全局安装出来的目录/文件是 `drwxrwxr-x` / `-rw-rw-r--`：

```text
775 → (0o022 & 0o775) = 0o020 ≠ 0  →  拒绝
664 → (0o022 & 0o664) = 0o020 ≠ 0  →  拒绝
755 → (0o022 & 0o755) = 0          →  通过
644 → (0o022 & 0o644) = 0          →  通过
```

### 修复

```sh
P="$(npm root -g)/@tencent-ai/codebuddy-code"
chmod go-w "$P" "$P/builtin" "$P/builtin/remote-host" "$P/builtin/remote-host"/*
```

必要时也对 npm prefix 及其父目录去掉 group-write（例如 `~/.npm-global`、`~/.npm-global/lib`、`~/.npm-global/lib/node_modules`、`.../node_modules/@tencent-ai`），避免上层目录成为新的拒绝点。

本次把 `~/.npm-global` 及其下 `@tencent-ai` 链路上所有 group-write 位一并去掉，资产校验全部 PASS。

长期规避：`umask 022` 后再 `npm install -g`，或装完执行 `chmod -R go-w "$(npm root -g)/@tencent-ai/codebuddy-code"`。注意每次升级/重装都会按当前 umask 重建权限，需要重做。

## 根因 2：自动安装器的 Node bootstrap 不支持 loongarch64

过了根因 1 之后，自动安装仍会失败。安装器内置脚本按 `uname -s:$(uname -m)` 选 Node 产物：

```sh
case "$os:$cpu" in
  Linux:x86_64)              target=linux-x64;   suffix=tar.xz; ...;;
  Linux:aarch64|Linux:arm64) target=linux-arm64; suffix=tar.xz; ...;;
  Darwin:x86_64)             ...;;
  Darwin:arm64)              ...;;
  *) exit 70;;
esac
```

`Linux:loongarch64` 命中 `*)` → `exit 70`，不会下载任何 Node。这是上游打包的架构覆盖缺口，与控制端权限无关。

### 修复（远程端，有 root 时）

用发行版包管理器装 Node 22，再手工按网关约定 layout 安装：

```sh
# AOSC / Debian 系
apt-get install -y nodejs-22          # node v22.23.5 / npm 10.9.9

PREFIX="$HOME/.local/share/codebuddy/remote/releases/2.187.0"
mkdir -p "$PREFIX"
npm install -g --no-audit --no-fund --prefix "$PREFIX" \
  @tencent-ai/codebuddy-code@2.187.0
ln -sfn "$PREFIX" "$HOME/.local/share/codebuddy/remote/current"

"$PREFIX/bin/codebuddy" --version
"$PREFIX/bin/codebuddy" remote-host discovery --json
```

期望输出：

```json
{"schemaVersion":1,"product":"codebuddy","version":"2.187.0","protocolMin":1,"protocolMax":1}
```

网关的自动安装目标路径就是 `releases/<version>/` 加 `current` 软链；手工按这个 layout 安装后，host preparation 能识别为 `CBC compatible`。

## 根因 3：serve 阶段的 arch 白名单不认 `loong64`

host preparation 已经报 `CBC compatible`，但「开始连接远程工作区」后：

```text
远程服务阶段失败：serveFailed（unsupportedPlatform）
```

### 排查

2.187.0 的 `dist/codebuddy.js` 与 `dist/codebuddy-headless.js` 内：

```js
function platformFromNode(p) {
  switch (p) {
    case "darwin": return "macos";
    case "linux":  return "linux";
    case "win32":  return "windows";
    default: return;
  }
}
function archFromNode(a) {
  if (a === "x64" || a === "arm64") return a;
  return;                       // loong64 → undefined
}

resolveHostInfo(env) {
  const platform = platformFromNode(env.platform ?? process.platform);
  const arch     = archFromNode(env.arch ?? process.arch);
  if (!platform || !arch) return { ok: false, code: "unsupportedPlatform" };
  ...
}
```

`remote-host serve` 和 `remote-host ensure` 各有一份同样的函数（ensure 版带 `remote_host_ensure_command_strategy_` 前缀）。本机 Node 实测：

```sh
$ node -p 'JSON.stringify({platform:process.platform,arch:process.arch})'
{"platform":"linux","arch":"loong64"}
```

所以 `archFromNode("loong64")` 返回 `undefined`，serve 在报告 host info 之前就拒绝启动。

### 修复

把两处函数改为接受 `loong64`（并兼容 `loongarch64`），映射成 `x64` 仅作为协议标签，不影响实际 loong64 进程运行：

```js
function archFromNode(a) {
  if (a === "x64" || a === "arm64") return a;
  if (a === "loong64" || a === "loongarch64") return "x64";
  return;
}
```

**远端通常有两份 CodeBuddy 安装，都要打**（网关可能 exec 其中任一份）：

1. 手工安装的网关 prefix：`$HOME/.local/share/codebuddy/remote/releases/<version>/lib/node_modules/@tencent-ai/codebuddy-code/dist/`
2. 发行版 node 版本目录下的安装：`/usr/lib/node-<ver>/lib/node_modules/@tencent-ai/codebuddy-code/dist/`

每份的 `codebuddy.js` 与 `codebuddy-headless.js` 共 4 个文件。仓库脚本 `scripts/patch-arch.sh` 会自动发现并打补丁，原文件备份为 `.arch-backup`，可重复执行。

> 注意：网关 wrapper 里还有一个「复用已有 gateway」的内联探测脚本，同样只认 x64/arm64。在 loong64 上它会以 42/127 退出并 fallback 到完整 serve —— 这是设计好的回退路径，不是故障，无需修改。

## 连带现象：HOST_PREPARATION_NOT_FOUND

serve 失败后 preparation lease 被回收，紧接着再次点「连接远程工作区」会得到：

```text
SSH_CONNECTION_FAILED（HTTP 502，原因：HOST_PREPARATION_NOT_FOUND）
```

不需要单独修：先重新做一次 SSH 准备（host preparation），再连接即可。三层根因都修好后，准备阶段会报 `CBC compatible`，随后 serve 正常启动。

## 验证

按下面顺序验证：

```sh
# 1) 控制端资产权限
node -e 'const fs=require("fs"),p=process.env.HOME+"/.npm-global/lib/node_modules/@tencent-ai/codebuddy-code";
for (const f of [p,p+"/builtin/remote-host",p+"/builtin/remote-host/runtime-resolve.sh"])
  console.log(((fs.statSync(f).mode & 0o022)===0?"PASS":"FAIL"),f);'

# 2) 远程 Node 与 CBC
ssh -p <PORT> <USER>@<REMOTE_HOST> 'node -v; npm -v;
  ~/.local/share/codebuddy/remote/current/bin/codebuddy --version'

# 3) arch 补丁已生效（应输出 loong64 映射后的实现）
ssh -p <PORT> <USER>@<REMOTE_HOST> \
  'grep -o "function archFromNode(eA){[^}]*}" ~/.local/share/codebuddy/remote/releases/2.187.0/lib/node_modules/@tencent-ai/codebuddy-code/dist/codebuddy.js'

# 4) 服务探针：应返回 badRequest 而不是 unsupportedPlatform
ssh -p <PORT> <USER>@<REMOTE_HOST> \
  'printf "{}\n" | ~/.local/share/codebuddy/remote/current/bin/codebuddy remote-host serve --json --request-stdin'
```

最终连接成功后，远程可见 `CodeBuddy RemoteServe` 与 `CodeBuddy TargetDaemon` 进程；gateway 监听 `127.0.0.1:<random-port>`，带 `x-codebuddy-request: 1` 访问 `/api/v1/health` 返回 `AUTH_REQUIRED` 属正常（需要客户端凭据）。

## 适用范围与注意事项

- 实测版本：CodeBuddy Code 2.187.0、Node 22.23.5、AOSC OS 14.0.2 / loongarch64。其他版本代码结构可能变化，补丁需按实际 bundle 调整。
- 升级、重装 CodeBuddy 会覆盖 arch 补丁，也会按当前 umask 重建控制端权限；升级后需要重新执行对应修复。
- 映射 `loong64 → x64` 仅为协议标签兼容；远程实际运行的仍是原生 loongarch64 Node 与 JS bundle，不涉及指令翻译。
- 若远程发行版已有合适 Node，根因 2 可跳过直接手工装 CBC；若没有 root，可用用户级 Node 解压 + `--prefix` 安装到用户目录。

## 脱敏说明

本报告中的主机名、IP、SSH 端口、用户名、HOME 路径均已替换为 `<REMOTE_HOST>` / `<PORT>` / `<USER>` / `~` 等占位符；不含任何密钥、token、邀请码或业务数据。日志时间戳保留相对顺序但未对应真实账户。
