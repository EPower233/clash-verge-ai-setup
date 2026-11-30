#!/usr/bin/env bash
# setup-clash-ai.sh —— Linux 版一键配置（Windows 版是 Setup-ClashAI.ps1，macOS 版是 setup-clash-ai-macos.sh）：安全连接 AI、合理分流、安全连接代理。
#
# 前提：已安装 Clash Verge Rev（deb / rpm / AppImage），至少打开过一次，并在「订阅」页导入了至少一个订阅。
# 用法（用普通用户运行，不要加 sudo；需要 root 的步骤脚本会自己调用 sudo）：
#   bash setup-clash-ai.sh                交互式配置：启动时逐项选择
#   bash setup-clash-ai.sh --update-nodes Clash Verge 更新订阅后，原地刷新「组合配置」里的内联节点（不需要 sudo）
#   bash setup-clash-ai.sh --dry-run      只生成并检查配置、预览各层节点，不改任何东西
#   bash setup-clash-ai.sh --verify       配好之后跑一遍验证清单
# 每个选项也可以用参数直接给出，给了就不再问，例如：
#   bash setup-clash-ai.sh --subscriptions all --ai-keywords ';GPT' --timezone Asia/Singapore --adblock off --dual-exit no --yes
# 其他参数：
#   --dual-exit no|all|split  双出口（见下），配合 --default-if 网卡 --clash-if 网卡 --lan-dns 地址
#   --restart-clash           由脚本退出 Clash Verge，改完再自动重新打开（不加就要你自己从托盘图标退出）
#   --clash-dir 目录          Clash Verge 配置目录不在默认位置时
#   --mihomo 路径             内核不在 /usr/bin/verge-mihomo 时
#   --skip-system             只改 Clash，不动时区、对时和网络设置
#
# 双出口：all = 开 TUN 时一切经 Clash 从「Clash 出口」出去，关 TUN 时一切走「默认出口」；
#   split = 直连流量走「默认出口」，代理流量（所有节点）走「Clash 出口」。两个出口各是哪块网卡由你选。
#
# 会改什么：Clash Verge 的 config.yaml / verge.yaml / profiles.yaml / 全局扩展覆写配置，新增「组合配置」与「安全直连」；
# 系统时区与自动对时，开启宽松反向路径校验（rp_filter=2，防 Fedora 等发行版丢弃 TUN 与双出口回包），
# 若开着 firewalld 则将 TUN 接口（Mihomo / Meta）加入 trusted 区域，并用 NetworkManager 关闭所有有线/无线连接档案的 IPv6 及安装新网络自动防护钩子；
# 选了双出口时再调高 Clash 出口的跃点数。
# 改之前全部备份到 Clash Verge 配置目录下的 setup-backup-时间 目录。
# 不会做：禁用任何网卡、改订阅链接、替你选 AI 节点。

if [ -z "${BASH_VERSION:-}" ]; then echo "请用 bash 运行：bash $0" >&2; exit 1; fi
# bash 5.2 起替换文本里的 & 会被换成匹配到的内容，正则里可能有 &，关掉
shopt -u patsub_replacement 2>/dev/null || true
set -o pipefail

OS_KIND=linux
SCRIPT_NAME=setup-clash-ai.sh
TRAY_NAME=托盘图标
VERIFY_UA='Mozilla/5.0 (X11; Linux x86_64) Chrome/130 Safari/537.36'
DEFAULT_VERGE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/io.github.clash-verge-rev.clash-verge-rev"
