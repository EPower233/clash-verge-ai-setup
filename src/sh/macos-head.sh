#!/bin/bash
# setup-clash-ai-macos.sh —— macOS 版一键配置（Windows 版是 Setup-ClashAI.ps1，Linux 版是 setup-clash-ai.sh）：安全连接 AI、合理分流、安全连接代理。
#
# 前提：已安装 Clash Verge Rev，至少打开过一次，并在「订阅」页导入了至少一个订阅。
# 用法（用普通用户运行，不要加 sudo；需要管理员的步骤脚本会自己调用 sudo）。系统自带的 bash 3.2 就能跑：
#   bash setup-clash-ai-macos.sh                交互式配置：启动时逐项选择
#   bash setup-clash-ai-macos.sh --update-nodes Clash Verge 更新订阅后，原地刷新「组合配置」里的内联节点（不需要 sudo）
#   bash setup-clash-ai-macos.sh --dry-run      只生成并检查配置、预览各层节点，不改任何东西
#   bash setup-clash-ai-macos.sh --verify       配好之后跑一遍验证清单
# 每个选项也可以用参数直接给出，给了就不再问，例如：
#   bash setup-clash-ai-macos.sh --subscriptions all --ai-keywords ';GPT' --timezone Asia/Singapore --adblock off --dual-exit no --yes
# 其他参数：
#   --dual-exit no|all|split  双出口（见下），配合 --default-if 网卡 --clash-if 网卡 --lan-dns 地址（网卡写 en0 这样的设备名）
#   --restart-clash           由脚本退出 Clash Verge，改完再打开（不加就要你自己从菜单栏退出）
#   --clash-dir 目录          Clash Verge 配置目录不在默认位置时
#   --mihomo 路径             内核不在 Clash Verge.app 里时
#   --skip-system             只改 Clash，不动时区、对时和网络设置
#
# 双出口：all = 开 TUN 时一切经 Clash 从「Clash 出口」出去，关 TUN 时一切走「默认出口」；
#   split = 直连流量走「默认出口」，代理流量（所有节点）走「Clash 出口」。两个出口各是哪块网卡由你选。
#
# 会改什么：Clash Verge 的 config.yaml / verge.yaml / profiles.yaml / 全局扩展覆写配置，新增「组合配置」与「安全直连」；
# 系统时区（并关掉「根据位置自动设置时区」）、网络对时服务器，并关闭物理网卡对应网络服务的 IPv6（防 IPv6 绕过 Clash 导致卡顿和泄露）；
# 选了双出口时再调整网络服务顺序。
# 只有和现在不一样的系统设置才会去改，都一样就不要管理员密码。
# 改之前全部备份到 Clash Verge 配置目录下的 setup-backup-时间 目录。
# 不会做：停用任何网络服务、改订阅链接、替你选 AI 节点。

if [ -z "${BASH_VERSION:-}" ]; then echo "请用 bash 运行：bash $0" >&2; exit 1; fi
if [ "$(uname -s)" != Darwin ]; then echo '这是 macOS 版：Linux 用 setup-clash-ai.sh，Windows 用 Setup-ClashAI.ps1' >&2; exit 1; fi
shopt -u patsub_replacement 2>/dev/null || true
set -o pipefail
# 节点名和关键词里有中文：终端是 C 语言环境时，[新台] 这类写法会按字节匹配，所以统一按 UTF-8 处理
case ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} in *[Uu][Tt][Ff]-8|*[Uu][Tt][Ff]8) ;; *) export LC_ALL=en_US.UTF-8 ;; esac

OS_KIND=macos
SCRIPT_NAME=setup-clash-ai-macos.sh
TRAY_NAME=菜单栏图标
VERIFY_UA='Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Chrome/130 Safari/537.36'
DEFAULT_VERGE_DIR="$HOME/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev"
NTP_SERVER=ntp.aliyun.com
