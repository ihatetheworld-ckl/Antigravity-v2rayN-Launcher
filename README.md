# Antigravity v2rayN 代理启动器

**[下载 Windows 启动器 ZIP（含中文说明）](https://github.com/ihatetheworld-ckl/Antigravity-v2rayN-Launcher/raw/refs/heads/main/Antigravity-v2rayN-Windows.zip)**

启动自己的 v2rayN，确认本机 HTTP 或混合代理端口为 `10808`。完整解压 ZIP，双击 `Create-Shortcut.cmd`。保存工作并完全退出已打开的 Antigravity，再从桌面的 **Antigravity (v2rayN)** 启动。已运行时，快捷方式只会尝试前置窗口。

支持 WSL 后端。检测到配置的 WSL 发行版后，会使用 Windows 主机的 WSL NAT 网关转发代理地址，需确保 WSL 可以访问该端口。若同一程序的开始菜单快捷方式包含 `--remote-debugging-port=0`，启动器会沿用该参数。

适用于 Windows 10/11，自带 Windows PowerShell 5.1，无需安装依赖或管理员权限。

## 修复与抗干扰更新（2026-11-24）

- 已识别到同路径主进程时，忽略无法读取路径的辅助进程，避免窗口前置被误报阻断；如果只能发现无法识别的进程，则拒绝新启动，防止重复实例。
- 默认快捷方式不再固定安装路径，每次重新定位程序；手动指定的自定义路径仍保留。重新运行 `Create-Shortcut.cmd` 可安全更新已安装脚本和快捷方式，不会启动、关闭或重启 Antigravity。
- 新启动的子进程清除继承的 `NODE_OPTIONS`、`NODE_PATH`、`ELECTRON_RUN_AS_NODE`、`VSCODE_IPC_HOOK_CLI` 和 `VSCODE_CWD`，防止终端或其他程序传入的预加载、CLI 路由等配置影响 GUI 启动。父进程和系统设置不变。
- 除 HTTP/HTTPS/ALL 代理外，明确覆盖 `grpc_proxy` 和 `no_grpc_proxy`，防止残留代理或绕过列表抢先影响支持这些变量的 gRPC 客户端。参考 [gRPC 官方代理变量说明](https://grpc.github.io/grpc/core/md_doc_environment_variables.html)。不代表所有 Antigravity 组件都支持这些变量。
- Electron 的显式代理覆盖系统代理/PAC 选择；但加速器的 TUN、WFP、Winsock 或驱动层接管依然可能影响 Antigravity、v2rayN 核心乃至本机连接。必要时在加速器中排除 `Antigravity.exe`、其语言服务及实际使用的 v2rayN 核心进程，并允许回环连接。本脚本不会改动加速器规则、路由或系统代理，也不能保证绕过驱动层拦截。

可随时运行下列只读诊断，不会启动、停止或前置应用窗口：

```powershell
.\Launch-Antigravity.cmd -Diagnose -NoDialog
```

诊断经 `127.0.0.1:10808` 发起 HTTP CONNECT，并验证到 `www.google.com:443` 的 TLS 证书，失败返回非零退出码。它只证明该测试目标的通路，不代表 Antigravity 登录、模型服务及所有域名都可用。正常启动仍仅做本机 TCP 检查，避免把测试域名不可用误判成应用不可用。抗干扰环境只对下一次新启动生效；已有工作中的应用保持原样。

## 使用

1. 安装 Antigravity，启动 v2rayN 并选择可用节点。确认 **127.0.0.1:10808 是 HTTP 或 mixed（HTTP + SOCKS）代理入口**。只有 SOCKS 的入口不能用于这里的默认 HTTP 代理配置。
2. 双击 `Create-Shortcut.cmd`，桌面将出现 **Antigravity (v2rayN)** 快捷方式，图标来自已安装的 `Antigravity.exe`。
3. 双击桌面快捷方式，通过代理启动 Antigravity。已有窗口时，会恢复最小化窗口并尝试将其前置。

也可以双击 `Launch-Antigravity.cmd` 直接启动。两个 `.cmd` 是方便双击执行的入口，实际功能由两个 `.ps1` 脚本实现。

若 Antigravity 已经通过普通入口启动，请先完全退出一次，再用代理快捷方式启动。**已有进程的代理不会因为前置窗口而改变**。脚本不会强制结束进程，以免丢失编辑内容。

## 两个主要脚本

| 脚本 | 功能 |
| --- | --- |
| `Launch-Antigravity.ps1` | 自动定位程序，检查本机代理端口，设置子进程代理环境和 Electron 代理启动参数，启动或前置现有窗口；通过互斥锁防止快速重复点击导致重复启动。 |
| `Create-Shortcut.ps1` | 自动定位程序，将功能脚本复制到 `%LOCALAPPDATA%\AntigravityProxyLauncher`，在实际桌面目录创建带原程序图标的快捷方式。支持 OneDrive 等重定向桌面。 |

快捷方式创建后可以移动或删除这套源文件，已安装的启动脚本仍可使用。重新运行创建脚本会更新安装副本和同名快捷方式。Antigravity 的安装路径发生变化后，请重新创建快捷方式。

## 自定义安装路径或端口

默认搜索用户安装目录、Program Files、注册表和 PATH。非标准安装位置可在 PowerShell 中执行：

```powershell
.\Create-Shortcut.cmd -AntigravityPath "D:\Apps\Antigravity\Antigravity.exe"
.\Launch-Antigravity.cmd -AntigravityPath "D:\Apps\Antigravity\Antigravity.exe"
```

端口参数也会写入快捷方式：

```powershell
.\Create-Shortcut.cmd -ProxyPort 10808
```

也支持读取环境变量 `ANTIGRAVITY_PATH`。显式传入 `-AntigravityPath` 优先。

如需创建到其他已有目录，创建脚本支持 `-DesktopDirectory "D:\My Shortcuts"`；默认使用系统实际桌面目录。

## 验证

在项目目录执行隔离测试：

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tests\Smoke.Tests.ps1 -Integration
```

测试使用临时模拟程序和本机 TCP 监听端口，验证代理继承、带空格路径、快捷方式图标和参数、重复运行不新增进程、最小化恢复、代理不可用时拒绝启动。不会启动真实 Antigravity 或修改实际桌面；测试结束清理临时目录。省略 `-Integration` 可跳过模拟程序窗口测试。

## 代理范围与排错

- 默认使用 `http://127.0.0.1:10808`，包括 HTTPS 请求通过 HTTP CONNECT 转发。为程序及继承环境的子进程设置 `HTTP_PROXY`、`HTTPS_PROXY`、`ALL_PROXY` 和 `NO_PROXY`，并传入 Electron 的 `--proxy-server` 与本机地址绕过列表。
- 环境仅设置在新启动的进程中，不修改系统代理、用户环境变量或 Antigravity 的 `settings.json`。本机回环连接直连，以保持应用本地服务正常工作。
- 启动检查验证端口是否能建立 TCP 连接，不代表代理协议、节点或 Google 服务一定可用。请结合 v2rayN 连接日志确认实际请求是否走代理。忽略代理环境的组件、扩展或独立打开的外部浏览器可能仍需单独配置；这套脚本不能替代所有流量的 TUN 路由。
- 错误会弹窗，详细日志位于 `%LOCALAPPDATA%\AntigravityProxyLauncher\launcher.log`。日志超过 1 MiB 时保留上一份为 `launcher.log.old`。
- 如果已经存在后台进程但没有窗口，脚本最多等待 30 秒，然后报告错误。可以完全退出 Antigravity 后重试，也可以手动指定 `-WindowTimeoutSeconds 60`。以管理员身份运行的 Antigravity 需要启动器具有相同权限才能可靠操作窗口。
- Windows 的前台窗口规则可能阻止强制激活。脚本会依次尝试恢复窗口、Win32 前置和 `AppActivate`，仍失败时闪烁任务栏按钮并记录日志。
- 删除桌面上的 `Antigravity (v2rayN)` 快捷方式和 `%LOCALAPPDATA%\AntigravityProxyLauncher` 目录即可移除启动器，不影响 Antigravity 本身。

实现参考：[Electron 代理启动参数](https://www.electronjs.org/docs/latest/api/command-line-switches#--proxy-serveraddressport)、[VS Code 网络与代理说明](https://code.visualstudio.com/docs/setup/network)。
