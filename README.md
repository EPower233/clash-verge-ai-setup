# Clash Verge AI 分流配置

给 Windows / macOS / Linux 上的 Clash Verge Rev 用的一键配置：**AI 服务固定走你选的节点，国内直连，其余走代理**。订阅只当节点来源，改不了你的规则和 DNS。

## 快速开始

**需要**：Clash Verge Rev（装好后至少打开过一次），和至少一个订阅链接。

1. **导入订阅**：Clash Verge 订阅页 → New → Remote，粘贴链接。导入后不要启用，也别删。
2. **运行脚本**：打开脚本文件（[Windows](Setup-ClashAI.ps1) / [macOS](setup-clash-ai-macos.sh) / [Linux](setup-clash-ai.sh)），点「Download raw file」下载，不要复制粘贴。运行前先通读一遍。运行时按提示选，不确定就直接回车。
   - Windows：在脚本所在文件夹打开**管理员** PowerShell，运行（加 `-RestartClash` 可让脚本自动退出并重开 Clash Verge）

     ```powershell
     powershell -ExecutionPolicy Bypass -File .\Setup-ClashAI.ps1
     ```

   - macOS：打开「终端」，cd 到脚本所在文件夹，用普通用户运行（系统自带的 bash 就行），需要管理员的步骤脚本会自己调用 sudo（加 `--restart-clash` 可让脚本自动退出并重开 Clash Verge）

     ```bash
     bash setup-clash-ai-macos.sh
     ```

   - Linux：用普通用户运行，需要 root 的步骤脚本会自己调用 sudo（加 `--restart-clash` 可让脚本自动退出并重开 Clash Verge）

     ```bash
     bash setup-clash-ai.sh
     ```

3. **选节点、开 TUN**：打开 Clash Verge，在代理页**给 AI 组选一个节点**（AI 组默认是「拒绝」，不选的话 AI 与 Google 全系都打不开）；「其他」组选日常代理节点即可（Google / Gemini 与 Cloudflare 验证码已归入 AI 组，「其他」组选香港等低倍率节点也不影响 AI）。再回首页打开 TUN（虚拟网卡模式）。

**怎么算配好**：再运行一次脚本，Windows 加 `-Verify`，macOS / Linux 加 `--verify`，结果里没有「失败」就算配好。要用浏览器访问 AI 的，再按[浏览器防泄露](#浏览器防泄露)设置一下。

日后在 Clash Verge「订阅」页更新了机场订阅，运行脚本加 `-UpdateNodes`（Windows）或 `--update-nodes`（macOS / Linux，不需要管理员或 `sudo`）即可把最新节点同步进「组合配置」。

只想先看看会生成什么、不改任何东西：Windows 加 `-DryRun`，macOS / Linux 加 `--dry-run`。

---

以下是详细说明。

## 它做了什么

```mermaid
flowchart LR
    subgraph ON["TUN 开"]
        direction LR
        P1["所有程序"] --> M["Mihomo 虚拟网卡"]
        M --> R{"按规则分流"}
        R -->|"Google 全系、AI 服务<br/>Cloudflare 验证码、KYC 及遥测"| AI["AI 层<br/>选定的支持 AI 的节点"]
        R -->|"国内、局域网"| DIRECT["直连"]
        R -->|"其余境外网站"| OTHER["其他层节点"]
    end
    subgraph OFF["TUN 关"]
        direction LR
        P2["所有程序"] --> SYS["系统默认网卡直连<br/>（AI 也直连）"]
    end
```

| 策略组 | 管什么 |
| --- | --- |
| AI | Google 全系（含 Gemini、AI Studio、Antigravity、YouTube、Google 登录）、其他所有 AI 服务、Cloudflare Turnstile（`challenges.cloudflare.com`）、海外身份核验（KYC），以及配套登录、支付与遥测。第一项是「拒绝」，后面只列支持 AI 的地区的节点；选中的节点不见了就断开，不会悄悄换出口 |
| 其他 | 其余需要代理的日常境外网站（GitHub、HuggingFace、Telegram、必应搜索等），选低倍率或就近节点即可 |
| DNS | Clash 自己查普通境外域名时用哪个节点。默认跟「其他」走，也可以单独选（Google 与 AI 域名的解析固定走 AI 层） |
| GLOBAL | 首页切到「全局」时用。默认跟「其他」走，选 AI 就一切走 AI 节点 |
| 广告拦截 | 开关：PASS = 关（默认），REJECT = 开 |

- **规则**：精准拒绝境外与高风控服务（Cloudflare 验证 / Google 全系 / AI / KYC / 必应 / 代理列表）的 HTTP/3（QUIC），配合内核 `QUIC` SNI 嗅探（连走国内 IP 的 Google QUIC 也一并拦下强制回退普通 HTTPS），同时**放行国内直连应用与局域网的原生 QUIC**（不误伤腾讯会议、微信视频、B 站等）；把 `challenges.cloudflare.com` 与 Google 所有策略（`GEOSITE` 全子分类、核心域名与 `GEOIP,google`）连同 AI 规则一并交给 AI 层——细分为 `ai-core`（Google 核心域名、Claude / Character.AI / Suno / 必应 Copilot 接口，以及 Persona、SheerID、Onfido、Veriff、Jumio 等海外 KYC 身份核验，防认证跳出口）和 `ai-auth`（Turnstile / hCaptcha / Arkose 验证码、Apple ID、Stripe 与前端遥测），配合 MetaCubeX 的 AI 列表、内置 `GEOSITE,category-ai-!cn` 离线兜底以及 Google / Anthropic IP 段兜底；同时用 `ai-exclude` 把 HuggingFace、Ollama、ComfyUI 等动辄数 GB 且不锁账号地区的模型仓库改送到「其他」层（避免跑空高倍率 AI 节点流量，切「安全直连」时也不误杀 Ollama 等直连源）。其余按 Loyalsoldier 的规则：国内和局域网直连（带内置 `private` 离线兜底），其余境外与必应搜索走「其他」。
- **为什么用 `type: inline` 内联订阅节点**：Clash Verge Rev 2.5.10+ 在服务模式下会把运行配置拷进独立沙盒目录（如 Linux `/var/lib/clash-verge-service/users/<uid>/runtime`、Windows `C:\ProgramData\clash-verge-service`）并开启 Mihomo `SAFE_PATHS` 校验，但不会把本地 `./profiles/*.yaml` 一并拷入沙盒，导致传统 `type: file` 引用订阅文件在启动内核时因路径不存在或越界而失败（界面自带语法检查因为跑在用户目录，还会误报通过）。脚本改为提取订阅里的 `proxies:` 节点以 `type: inline` 内联进「组合配置」，仍完整保留前缀、倍率信息过滤与双出口网卡绑定，0ms 离线加载且彻底免疫服务沙盒限制。
- **为什么 Google 全系与 `challenges.cloudflare.com` 全部进 AI 组**：Gemini、AI Studio、Antigravity、第三方 AI 网站的 Google 快捷登录以及 Cloudflare Turnstile 过盾验证都会校验请求出口 IP 的一致性。Google 还按整个账号判断地区，且上游规则把部分国内能连的 Google 域名放进了直连（带着 Cookie 会暴露真实 IP）。把 Google 所有策略（域名、DNS 与 IP 段）和 `challenges.cloudflare.com` 统一锁进 AI 组，既保证所有 AI 服务、过盾验证和 Google 账号始终共用同一个干净出口，也让「其他」组可以自由选香港等低延迟低倍率节点。
- **DNS**：用 fake-ip。走代理的域名由节点在远端解析，所以 AI 域名的解析也是从 AI 节点发出的。Clash 自己要查的部分：国内域名直连阿里 / 腾讯的加密 DNS，其余经 DNS 层节点查 Cloudflare / Google。DNS 只监听本机。
- **时区**：设成和 AI 节点所在地一致，并开启自动对时。
- **「安全直连」配置（不挂代理时防泄露）**：脚本会同时生成一份本地「安全直连」配置。离开校园网、热点关闭或不想消耗代理流量时，**不要切到 Clash Verge 首页的「直连（Direct）」模式**（Mihomo 的 Direct 模式会跳过所有规则，导致浏览器后台请求带着 Cookie 用真实 IP 连上 Google / AI）；保持首页为「规则」模式并开着 TUN，到「订阅」页点一下「安全直连」，即可在 DNS 与连接两层把 AI 本体、海外 KYC（Persona / SheerID 等）、Google 全系和必应 Copilot 接口直接 `REJECT`，同时**放行国内必应搜索（`cn.bing.com`）以及日常网站的验证码 / Apple ID / Stripe**（配过双出口时也会自动在两块网卡间无感切换）。要用代理时再点回「组合配置」。

## 脚本选项

| 启动时问的 | 默认 | 参数（Windows / macOS、Linux） |
| --- | --- | --- |
| 用哪些订阅（序号或名字，逗号分开） | 全部 | `-Subscriptions` / `--subscriptions` |
| 每个订阅的 AI 节点关键词，区分大小写，如 `GPT`、`新加坡\|台湾` | 按支持 AI 的地区 | `-AiKeywords` / `--ai-keywords`，按订阅顺序用分号隔开 |
| 时区 | 新加坡 | `-TimeZone 'Singapore Standard Time'` / `--timezone Asia/Singapore` |
| 广告拦截默认开不开 | off | `-AdBlock` / `--adblock` |
| 双出口 | no | `-DualExit no\|all\|split` / `--dual-exit`，见[双出口](#双出口可选) |

其他参数：
- `-UpdateNodes` / `--update-nodes`：在 Clash Verge 更新机场订阅后，原地刷新「组合配置」里的内联节点（不需要管理员 / `sudo`，也不用重答问题）。
- `-Yes` / `--yes`：执行前不再确认。
- `-SkipSystem` / `--skip-system`：只改 Clash，不动时区和网卡。
- `-ClashDir` / `--clash-dir`：配置目录不在默认位置时用。
- `--mihomo`（macOS、Linux）：检查配置用的内核不在默认位置（Linux 是 `/usr/bin`，macOS 是 Clash Verge.app 里）时用。
- `-RestartClash` / `--restart-clash`：由脚本自动退出 Clash Verge，改完配置后再重新打开（交互运行时也可以直接在提示处输入 `q` 回车）。

**会改什么**：
- Clash Verge 的 `config.yaml`：切到 `rule`（规则）模式，关 IPv6，TUN 开启自动路由、严格路由，DNS 劫持补齐 `any:53` 与 `tcp://any:53`（macOS 与 Linux 同时将 TUN 栈设为 `mixed`，Linux 固定设备名 `Mihomo`，Windows 自动修复非法 `stack` 值）。
- `verge.yaml`：关 DNS 覆写、关系统代理。
- 全局扩展覆写配置（`Merge.yaml`）：重写（仅在 `all` 双出口下写全局 `interface-name`；`split` 模式不在全局覆写里锁死网卡）。
- 「组合配置」与「安全直连」：新建或更新，并将「组合配置」设为当前配置。
- 系统：时区和自动对时，并**关闭物理网卡的 IPv6**（单出口与双出口都会关：Clash 配了 `ipv6: false` 时 TUN 不接管 `::/0`，物理网卡留着 IPv6 会导致流量绕过 Clash，一边撞墙超时卡顿、一边暴露真实地区）；Linux 还会设置宽松反向路径校验 `rp_filter=2` 并在 `firewalld` 中放行 TUN 网卡；选了双出口时，再调整网卡跃点数（或网络服务顺序）。

改之前会全部备份到 Clash Verge 配置目录下的 `setup-backup-时间` 文件夹，把里面的文件拷回去就能恢复。脚本不会禁用网卡，不碰订阅链接，也不替你选 AI 节点。

**Windows**：PowerShell 5.1 只认带 BOM 的 UTF-8 脚本，复制粘贴会让中文变成乱码。实在要粘贴，记事本另存为时编码选「带有 BOM 的 UTF-8」。恢复 IPv6 用 `Enable-NetAdapterBinding -Name '网卡名' -ComponentID ms_tcpip6`。已在 Windows 11 + Clash Verge Rev（含单出口与有线/Wi-Fi 双出口 `split` 模式）真机实测。

**macOS**：
- 配置目录是 `~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev`。
- 时区用 systemsetup 设置，并关掉「根据位置自动设置时区」，不然系统会按所在地把时区改回去；对时服务器改成 ntp.aliyun.com，并开启自动对时；用 networksetup 关掉物理网卡对应网络服务的 IPv6（恢复用 `sudo networksetup -setv6automatic '网络服务名'`）。和现在一样的设置不会去改，都一样时不要管理员密码。
- TUN 栈设为 `mixed`（TCP 走系统栈、UDP 走 gVisor），比纯 `gvisor` 更少出现 macOS 下的高延迟、休眠后断流或 UDP 自环；单出口下私有域名 DNS 在 `system` 后追加了国内加密 DNS 兜底，避开 macOS TUN 接管系统 DNS 后 `system` 解析器空列表报错。
- 双出口：macOS 没有跃点数，改的是「网络服务顺序」（默认出口排第一，Clash 出口排最后）。
- `--verify` 会额外检查：当前启用的配置与运行模式、DNS 覆写与系统/环境变量代理残留、系统时钟误差、各组选的节点、系统 DNS（`dscacheutil`）有没有被 Clash 接管、IPv6 默认路由与 IPv6 DNS 残留、TUN 栈与 `tcp://any:53`、Chrome / Edge / Brave / Firefox / Zen Browser 的 QUIC、DoH 和 WebRTC 设置、以及「根据位置自动设置时区」有没有关（Windows / Linux 的 `-Verify` / `--verify` 同样会检查上述通用项与对应浏览器）。
- macOS 版在 macOS 27 + Clash Verge Rev（服务模式）上实测过；双出口仍建议配完后跑一次 `--verify` 确认。

**Linux**：
- 配置目录是 `~/.local/share/io.github.clash-verge-rev.clash-verge-rev`。
- 时区用 `timedatectl` 设置；对时写入 `/etc/systemd/timesyncd.conf.d/50-clash-ai.conf`（删掉重启 `systemd-timesyncd` 即恢复）。
- 自动写入 `/etc/sysctl.d/99-clash-ai-rpfilter.conf` 将 `rp_filter` 设为 `2`（宽松模式）：Fedora / RHEL 等发行版默认 `rp_filter=1`（严格反向路径校验），会把 TUN fake-ip 回包和双出口副网卡流量当作伪造源地址静默丢弃（删掉该文件运行 `sudo sysctl --system` 即恢复）。
- 若检测到 `firewalld` 正在运行，自动将 `Mihomo` / `Meta` 虚拟网卡加入 `trusted` 区域（不调用 `--reload`，不会打断现有 SSH / 容器连接）。
- 自动关闭所有已保存有线/无线连接档案的 IPv6，并安装 `/etc/NetworkManager/dispatcher.d/99-clash-ai-no-ipv6` 钩子：日后连上任何新 Wi-Fi、新热点或 USB 共享物理网卡时自动关掉其 IPv6，同时**完全不碰 `lo`（`::1`）与容器虚拟网桥**（删掉该钩子文件并执行 `nmcli connection modify '连接名' ipv6.method auto` + `sudo sysctl -w net.ipv6.conf.网卡名.disable_ipv6=0` 即恢复）。
- 已在 **Fedora 45 真机（Clash Verge Rev 2.5.12 服务模式 + 校园网有线/手机热点双出口 `split` + 熄灯断外网自动切备用）** 与 WSL 上实测验证。

## 双出口（可选）

电脑同时连着两个网络时，可以让流量分开走。比如网线接的校园网连不上代理节点，手机热点能连上。两个出口各用哪块网卡由你选：

- **默认出口**：系统默认走的那块，关 TUN 时一切走它。
- **Clash 出口**：Clash 连代理节点用的那块。

| | all | split |
| --- | --- | --- |
| 开 TUN 时 | 一切经 Clash 从 Clash 出口出去 | 直连走默认出口；代理（所有节点）走 Clash 出口 |
| 关 TUN 时 | 一切走默认出口 | 一切走默认出口 |
| Clash 出口断了 | 全部断网，不会退回默认出口 | 只有直连的国内网站能用，代理和 AI 都断 |
| 局限 | 国内网站和局域网也走 Clash 出口，用热点时会耗流量；开着 TUN 时，访问不到默认出口那边的局域网设备 | 默认出口那边的网络能看到你访问了哪些国内网站，以及你在用阿里 / 腾讯的 DoH（看不到代理流量）；默认出口拔线或熄灯断外网时，直连会在 15 秒内自动改走 Clash 出口，恢复后自动切回 |

两种模式下，脚本都会：
- 按模式精确绑定出口网卡：
  - `all` 模式：关掉 TUN 的 `auto-detect-interface`，并在全局 `Merge.yaml` 里把 `interface-name` 绑死在 Clash 出口；
  - `split` 模式：保持 `auto-detect-interface: true` 且**不在全局 `Merge.yaml` 里写 `interface-name`**（避免拔掉网线或切回原生机场订阅时被死网卡锁死），而是在配置内显式绑定——所有代理节点 `override.interface-name` 绑在 Clash 出口，直连走 `直连` `fallback` 策略组（`直连-默认` → `直连-备用`，开启 `lazy: false` 并用纯 IP 地址 `'https://223.5.5.5/resolve?name=qq.com&type=A'` 每 15 秒主动探测，彻底避开默认懒加载与 `#直连` 域名解析循环死锁），同时代理节点域名解析固定走 `#直连-备用`；
- 把默认出口的跃点数调低、Clash 出口调高（Windows 设为 1 / 500，Linux NetworkManager 将 Clash 出口设为 600，macOS 把默认出口排在网络服务顺序第一位、Clash 出口排最后）；
- 关闭物理网卡的 IPv6，避免无论 TUN 开关都有 IPv6 流量绕过 Clash 或走错出口；
- 局域网域名优先用直连那一侧网卡的局域网 DNS 解析，并带国内加密 DoH 兜底。

Clash 出口是 Wi-Fi 时，它断开后可能自动连上别的已保存网络；不想这样，就把其他 Wi-Fi 改成手动连接。

验证时，all 模式检查默认出口基本不发数据；split 模式会分别下载 1 MB，看代理流量和直连流量各从哪块网卡进来，会用掉 Clash 出口约 1 MB 流量。

## 浏览器防泄露

即使 Clash 和 TUN 配好了，浏览器自己仍有几条绕开代理或暴露真实地区的路径，用浏览器访问 AI / Google 前需要按下面设置好。

### 一、各浏览器设置方法

#### 1. Chrome / Edge / Brave（Chromium 内核）

1. **关掉安全 DNS（DoH）**：
   - Chrome：`设置 → 隐私和安全 → 安全 → 使用安全 DNS` 关闭；
   - Edge：`设置 → 隐私、搜索和服务 → 安全性 → 使用安全的 DNS` 关闭。
   - *原因*：浏览器自己发 DoH 会绕过 Clash 的 Fake-IP 分流，并可能开启 ECH 隐藏域名。
2. **关掉 HTTP/3（QUIC）**：
   - 地址栏打开 `chrome://flags/#enable-quic`（Edge 用 `edge://flags/#enable-quic`，Brave 用 `brave://flags/#enable-quic`），设为 **`Disabled`** 并重启浏览器。
   - *原因*：配置在 TUN 里对 UDP 443 做 `REJECT`（不会回 ICMP 拒绝包）；**不关 QUIC 的话，每次打开网页都会死等 QUIC 超时才回退 TCP，表现为无论切什么节点都很卡**。
3. **限制 WebRTC**：
   - 安装 Google 官方扩展 **WebRTC Network Limiter**，在扩展选项里选 **`Disable non-proxied UDP`**（需要网页视频通话时可临时切回默认）。

#### 2. Firefox / Zen Browser（Gecko 内核）

1. **关掉安全 DNS（DoH）**：
   - `设置 → 隐私与安全 → 基于 HTTPS 的 DNS` 选 **`关闭`**（或在 `about:config` 将 `network.trr.mode` 设为 **`5`**）。
2. **关掉 HTTP/3（QUIC）**：
   - 地址栏输入 `about:config` 回车接受风险提示 → 搜索 `network.http.http3.enable` → 双击改为 **`false`**。
3. **关闭或限制 WebRTC（重点避坑）**：
   - **不要使用 `WebRTC Control` 这类只改 `webRTCIPHandlingPolicy` 的扩展**：在 Firefox / Zen 中，`disable_non_proxied_udp` 映射为 `media.peerconnection.ice.proxy_only_if_behind_proxy`。而 Clash TUN 模式关闭了「系统代理」，浏览器认为当前没有配置代理，该策略会自动回退放行 UDP；一旦网页塞入国内 STUN 服务器（走 `loyal-direct` 直连），就会把真实公网 IP 反射出来（脚本注入也存在首屏竞态）。
   - **正确做法（先卸载 `WebRTC Control` 防权限冲突，再二选一）**：
     - **方案 A（推荐，100% 零泄露）**：在 `about:config` 将 `media.peerconnection.enabled` 设为 **`false`**。如果想要工具栏一键开关，可安装直接控制该原生开关的 [Disable WebRTC](https://addons.mozilla.org/firefox/addon/happy-bonobo-disable-webrtc/)（作者 Chris Tomlinson；默认绿盾牌 = 彻底关闭 WebRTC，需要网页语音/视频时点一下变红临时开启，用完再点回）。
     - **方案 B（需常驻网页通话时）**：保持 `media.peerconnection.enabled` 为 `true`，在 `about:config` 把 `media.peerconnection.ice.default_address_only` 和 `media.peerconnection.ice.no_host` 都改为 **`true`**（强制只走默认 TUN 路由、不暴露内网 IP；但分流模式下国内 STUN 仍可能反映射出直连 IP，高风控场景建议用方案 A）。

#### 3. 通用项与 macOS / Safari 特别注意

- **关掉浏览器定位权限（macOS 必看）**：在网页弹窗里拒绝位置请求；**macOS 还要到「系统设置 → 隐私与安全性 → 定位服务」关掉对应浏览器的权限**，否则系统会扫描周边 Wi-Fi 的 BSSID，Google 无需 IP 也能精准定位到所在城市。
- **关掉浏览器自带 VPN / 代理扩展**：否则出口不再受 Clash 控制。Safari 需关闭 iCloud 专用代理和「隐藏 IP 地址」；由于 Safari 默认开启 HTTP/3 且缺少细粒度开关，访问 AI / Google 更推荐按上表配好的 Chrome / Edge / Zen / Firefox。

### 二、配置完测一遍

开着 TUN、保持「规则」模式，用要访问 AI 的浏览器打开下面几个页面自检：

- [ ] **WebRTC**：[browserleaks.com/webrtc](https://browserleaks.com/webrtc) 里不应出现本地网络的公网 IP（按方案 A 彻底关闭时应显示 WebRTC 不可用）
- [ ] **DNS**：[browserleaks.com/dns](https://browserleaks.com/dns) 或 [ipleak.net](https://ipleak.net) 列出的 DNS 服务器里不应有国内的（电信、联通、移动、阿里、腾讯、114 等）；「DNS 和出口 IP 不在同一地区」这类提示可以不管
- [ ] **IPv6**：[test-ipv6.com](https://test-ipv6.com) 显示没有 IPv6 地址
- [ ] **HTTP/3**：[cloudflare-quic.com](https://cloudflare-quic.com) 显示用的是 HTTP/2

以上检测站走的是「其他」层，显示的是「其他」层节点的 IP。AI 层的实际出口可打开 `https://claude.ai/cdn-cgi/trace` 看 `loc=` 字段。

## 手动配置

不用脚本时照下面做，命令以 Windows 为例。

1. **时区和对时**：在管理员 PowerShell 里运行，时区 ID 换成 AI 节点所在地（`Get-TimeZone -ListAvailable` 能查）：

   ```powershell
   Set-TimeZone -Id 'Singapore Standard Time'
   Set-Service w32time -StartupType Automatic; Start-Service w32time
   w32tm /config /manualpeerlist:"ntp.aliyun.com,0x8 time.windows.com,0x8" /syncfromflags:manual /update
   w32tm /resync
   ```

2. **Clash Verge 设置**：
   - TUN 设置里打开 Auto Route 和 Strict Route，DNS 劫持保留 `any:53` 并补上 `tcp://any:53`（macOS / Linux 上建议把 TUN Stack 设为 `mixed`）；仅在双出口 `all` 模式下关掉 Auto Detect Interface（`split` 模式保持开启）。
   - Clash 设置里关掉 IPv6 和 DNS 覆写，并在操作系统里关掉活动物理网卡的 IPv6（Windows：`Disable-NetAdapterBinding -Name '网卡名' -ComponentID ms_tcpip6`；macOS：`sudo networksetup -setv6off 'Wi-Fi'`；Linux Fedora 另需 `sudo sysctl -w net.ipv4.conf.all.rp_filter=2` 并在 `firewalld` 的 `trusted` 区域放行 `Mihomo`）。
   - 首页关掉系统代理。
   - 全局扩展覆写配置（`profiles\Merge.yaml`）改成：

     ```yaml
     profile:
       store-selected: true
       store-fake-ip: true
     ```

3. **组合配置**：把 [`Combined-Profile.template.yaml`](Combined-Profile.template.yaml) 另存为 `Combined-Profile.yaml`，然后：
   - 打开你的订阅文件（订阅页右键订阅 → 打开文件），把 `proxies:` 下面的节点列表复制粘贴到模板 `proxy-providers` 对应项的 `payload:` 下（缩进 6 个空格）；
   - 订阅数量不一样时，增删「订阅B」那一段，以及所有 `use` 里的名字；
   - 机场注明了哪些节点能用 AI 的，把 AI 层的 `filter` 改窄。

   改好后在订阅页 → New → Local 导入它，并点一下启用。需要不挂代理的安全直连模式时，再把 [`Safe-Direct.template.yaml`](Safe-Direct.template.yaml) 另存为 `Safe-Direct.yaml` 一并导入备用。
4. **选节点、开 TUN**：和快速开始第 3 步一样。
5. **双出口**（可选）：
   - all 模式：关掉 TUN 的 Auto Detect Interface，并在全局扩展覆写配置里加一行 `interface-name: Clash 出口的网卡名`。
   - split 模式：保持 Auto Detect Interface 开启，**不要**在全局扩展覆写配置里写 `interface-name`；在组合配置里加 `直连-默认` / `直连-备用` 两个 `type: direct` 节点和「直连」`fallback` 组（加 `lazy: false` 与纯 IP 探测 `url: 'https://223.5.5.5/resolve?name=qq.com&type=A'` + `expected-status: 200`，把规则里的 `DIRECT` 改成 `直连`，国内 DoH 加 `#直连`、`proxy-server-nameserver` 加 `#直连-备用`），并在每个节点来源的 `override` 下面各加一行 `interface-name: Clash 出口的网卡名`。
   - 两种模式都要把 DNS 规则表里的 `'rule-set:loyal-private'` 改成直连那一侧网卡的局域网 DNS（`split` 模式写成 `'局域网DNS#直连'` 并保留国内 DoH 兜底），并设好跃点数、关掉物理网卡的 IPv6：

     ```powershell
     Set-NetIPInterface -InterfaceAlias '默认出口网卡名' -AutomaticMetric Disabled -InterfaceMetric 1
     Set-NetIPInterface -InterfaceAlias 'Clash 出口网卡名' -AutomaticMetric Disabled -InterfaceMetric 500
     Disable-NetAdapterBinding -Name 'Clash 出口网卡名' -ComponentID ms_tcpip6
     ```

## 已知限制

| 情况 | 怎么办 |
| --- | --- |
| TUN 关着时，AI 也会直连 | 用 AI 时一直开着 TUN；不想挂代理时切到「安全直连」配置并保持 TUN 开着 |
| 机场更新了节点列表，「组合配置」里还是旧节点 | 先在 Clash Verge「订阅」页更新订阅，再运行脚本加 `-UpdateNodes`（Windows）或 `--update-nodes`（macOS / Linux）同步；若删除并重新导入过订阅（底层文件名已变），不带该参数完整重跑一次脚本即可 |
| 换连了新的 Wi-Fi / 手机热点，或改用 USB 网络共享 | Linux 已安装 NetworkManager 钩子自动关闭新连物理网卡的 IPv6；Windows / macOS 若新接了从未配置过的物理网卡（如新插 USB 共享网络），跑一次 `-Verify` / `--verify` 确认无公网 IPv6 绕过（双出口若换了网卡设备名，重跑一次脚本更新绑定） |
| 机场给节点改了名，选中的 AI 节点没了 | AI 层会退回「拒绝」，重新选一个；新名字不符合 `filter` 的话，顺手改 filter |
| 换了 AI 节点 | 出口 IP 一变就是风控点，尽量别换；真要换，把时区也换成同一地区 |
| 某个程序在 TUN 下连不上，或者登录、通话异常 | 它可能必须拿到真实 IP，把它的域名加进 `fake-ip-filter` |
| 刚切换完 DNS 层或 AI 层的节点 | DNS 可能还会沿用旧连接一小会儿，重新激活一下配置 |
| 打开广告拦截后个别网页异常 | 切回 PASS |
| Gemini 提示地区不支持，或者打不开 | Gemini 与 Google 全系跟着 AI 层走。先确认 TUN 开着，再跑验证看「Google 认定的地区」。有的机场节点 IP 被 Google 标记了「送中」（地区显示 CN / HK），在 AI 组换一个「Google 认定的地区」正常的支持节点即可。以前在 TUN 关着时访问过 Gemini 的，清掉 google.com 的网站数据再登录 |
| 无论切什么节点都很卡，或 Google 仍显示中国 / 当前城市 | 先跑一次 `--verify` / `-Verify` 重点看五项：① 物理网卡是否还留着公网 IPv6 / IPv6 默认路由 / IPv6 DNS（会绕过 IPv4 TUN 一边撞墙超时一边泄露真实城市）；② 浏览器是否关了 HTTP/3（QUIC）、安全 DNS（DoH）与 WebRTC；③ 系统时间是否准确（双系统切回常歪几小时导致 DoH 与节点握手失败）；④ macOS 的 TUN 栈是否为 `mixed`、系统 DNS 是否真的拿到 `198.18.x.x`；⑤ 看 Google 搜索页底部的来源小字：「根据你的设备」= 在 macOS 定位服务里关掉浏览器权限，「根据你的 IP 地址」= 排查 IPv6 / DNS / WebRTC 泄露，「根据你过去的活动记录」= 账号在手机等设备上留下的历史定位 |
| 开着 TUN 时，有的局域网工具、Docker / Podman 容器网桥或其他 VPN 用不了 | `strict-route` 会拦截不经 Clash TUN 的转发连接，用它们时先关 TUN（或在 TUN 设置里按需加 `route-exclude-address`） |
| Google 的大流量（YouTube、Chrome 和安卓更新）也走 AI 层 | 这是为了让整个 Google 账号与 Gemini / AI Studio 保持同一出口 IP、不暴露真实地区；在意流量的话，给 AI 组选流量充裕或低倍率的干净节点 |

## 维护与构建

根目录下的 [`Setup-ClashAI.ps1`](Setup-ClashAI.ps1)、[`setup-clash-ai.sh`](setup-clash-ai.sh)、[`setup-clash-ai-macos.sh`](setup-clash-ai-macos.sh)、[`Combined-Profile.template.yaml`](Combined-Profile.template.yaml) 与 [`Safe-Direct.template.yaml`](Safe-Direct.template.yaml) 均为开箱即用的零依赖单文件产物，由 [`src/`](src) 下的单一信源规则模板与公共脚本模块组装生成。修改 `src/` 后运行 `bash build.sh` 即可同步全部产物（运行 `bash build.sh --check` 校验同步状态、BOM/LF 编码与语法）。

## 规则来源

- [Loyalsoldier/clash-rules](https://github.com/Loyalsoldier/clash-rules)：通用分流规则
- [MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat)：AI 服务列表 `category-ai-!cn`
- Net.Coffee 的「Claude Code 域名分流规则大全」：内置的 Claude 域名清单
- [Clash Verge Rev](https://github.com/clash-verge-rev/clash-verge-rev)、[Mihomo](https://github.com/MetaCubeX/mihomo)
