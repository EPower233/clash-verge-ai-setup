# ───────────── Linux 网络、进程与系统设置 ─────────────
current_timezone() { timedatectl show -p Timezone --value 2>/dev/null || readlink /etc/localtime 2>/dev/null | sed 's#.*/zoneinfo/##'; }
route_metric() { ip -4 route show default dev "$1" 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "metric") { print $(i + 1); exit }}'; }
detect_dns() {
    local d=''
    if command -v nmcli >/dev/null 2>&1; then d=$(nmcli -g IP4.DNS device show "$1" 2>/dev/null | head -1); d=${d%% *}; fi
    if [[ -z $d ]] && command -v resolvectl >/dev/null 2>&1; then d=$(resolvectl dns "$1" 2>/dev/null | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -1); fi
    [[ -n $d ]] || d=$(ip -4 route show default dev "$1" 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "via") { print $(i + 1); exit }}')
    printf '%s' "$d"
}
dns_a() {
    if command -v dig >/dev/null 2>&1; then dig +short +time=3 +tries=1 @223.5.5.5 "$1" A 2>/dev/null | grep -E '^[0-9.]+$' | head -1
    elif command -v nslookup >/dev/null 2>&1; then nslookup "$1" 223.5.5.5 2>/dev/null | awk '/^Address: /{print $2}' | grep -E '^[0-9.]+$' | head -1
    else getent ahostsv4 "$1" 2>/dev/null | awk '{print $1; exit}'; fi
}

CLASH_BIN=''
CLASH_ENV=()
clash_running() { pgrep -u "$(id -u)" -x clash-verge >/dev/null 2>&1; }
find_clash_bin() {
    local pid exe env_line k v
    pid=$(pgrep -u "$(id -u)" -x clash-verge 2>/dev/null | head -1)
    if [[ -n $pid && -r /proc/$pid/environ ]]; then
        CLASH_ENV=()
        while IFS= read -r env_line; do
            k=${env_line%%=*}; v=${env_line#*=}
            case $k in
                APPIMAGE) [[ -x $v ]] && { printf '%s' "$v"; return 0; } ;;
                DISPLAY|WAYLAND_DISPLAY|XDG_RUNTIME_DIR|DBUS_SESSION_BUS_ADDRESS|XAUTHORITY|XDG_CURRENT_DESKTOP|XDG_SESSION_TYPE)
                    eval "[[ -z \${$k:-} ]]" && CLASH_ENV+=("$k=$v") ;;
            esac
        done < <(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null)
    fi
    if [[ -n $pid ]]; then
        exe=$(readlink -f "/proc/$pid/exe" 2>/dev/null || true)
        [[ -n $exe && $exe != /tmp/.mount_* && -x $exe ]] && { printf '%s' "$exe"; return 0; }
    fi
    for exe in "$(command -v clash-verge 2>/dev/null)" /usr/bin/clash-verge /usr/local/bin/clash-verge /opt/clash-verge/clash-verge; do
        [[ -n $exe && -x $exe ]] && { printf '%s' "$exe"; return 0; }
    done
}
quit_clash() {
    local n
    CLASH_BIN=$(find_clash_bin)
    pkill -TERM -u "$(id -u)" -x clash-verge >/dev/null 2>&1 || true
    for (( n = 0; n < 15; n++ )); do clash_running || return 0; sleep 1; done
    pkill -KILL -u "$(id -u)" -x clash-verge >/dev/null 2>&1 || true
    for (( n = 0; n < 5; n++ )); do clash_running || return 0; sleep 1; done
    return 1
}
REOPEN=0
reopen_clash() {
    local rc=$? bin
    if (( REOPEN )); then
        REOPEN=0
        bin=${CLASH_BIN:-$(find_clash_bin)}
        if [[ -n $bin ]]; then
            nohup env "${CLASH_ENV[@]}" "$bin" >/dev/null 2>&1 </dev/null &
            sleep 1
            if clash_running; then say '已重新打开 Clash Verge。' "$GREEN"
            else say '已尝试启动 Clash Verge；若窗口未出现（如纯 SSH 会话无桌面环境），请在桌面手动打开它。' "$YELLOW"; fi
        else
            say '没能自动找到 Clash Verge 可执行文件，请手动打开它。' "$YELLOW"
        fi
    fi
    return "$rc"
}
trap reopen_clash EXIT

find_mihomo() {
    local k
    if [[ -n $MIHOMO ]]; then
        [[ -x $MIHOMO ]] || die "--mihomo 指定的「$MIHOMO」不能执行。"
        printf '%s' "$MIHOMO"
        return 0
    fi
    for k in "$(command -v verge-mihomo 2>/dev/null)" /usr/bin/verge-mihomo /usr/lib/clash-verge/verge-mihomo /opt/clash-verge/verge-mihomo; do
        [[ -n $k && -x $k ]] && { printf '%s' "$k"; return 0; }
    done
}

# split 双出口：分别下载 1 MB，看是哪块网卡在收（会经 Clash 出口用掉约 1 MB 流量）
test_split_exit() {
    local kind url range want other what w0 o0 got w o detail probe
    for kind in proxy direct; do
        if [[ $kind == proxy ]]; then url='https://speed.cloudflare.com/__down?bytes=1048576' range='' want=$1 other=$2 what="代理流量走 Clash 出口（$1）"
        else url='https://mirrors.aliyun.com/ubuntu/ls-lR.gz' range='0-1048575' want=$2 other=$1 what="直连流量走默认出口（$2）"; fi
        w0=$(cat "/sys/class/net/$want/statistics/rx_bytes" 2>/dev/null || echo 0)
        o0=$(cat "/sys/class/net/$other/statistics/rx_bytes" 2>/dev/null || echo 0)
        got=$(curl -s -o /dev/null -m 30 ${range:+-r "$range"} -w '%{size_download}' "$url" 2>/dev/null); got=${got%%.*}; got=${got:-0}
        w=$(( $(cat "/sys/class/net/$want/statistics/rx_bytes" 2>/dev/null || echo 0) - w0 ))
        o=$(( $(cat "/sys/class/net/$other/statistics/rx_bytes" 2>/dev/null || echo 0) - o0 ))
        detail="$want 收到 $(( w / 1024 )) KB，$other 收到 $(( o / 1024 )) KB"
        if (( got < 524288 )); then mark 跳过 "$what" "下载没成功（只下到 $(( got / 1024 )) KB）"
        elif (( w * 10 >= got * 9 && o * 2 < got )); then mark 通过 "$what" "$detail"
        elif [[ $kind == direct ]] && (( o * 10 >= got * 9 )); then
            if [[ $(cat "/sys/class/net/$want/operstate" 2>/dev/null) != up ]]; then
                mark 通过 "默认出口（$want）未连接已自动切备用" "$detail（已正常改走 $other）"
            else
                probe=$(curl --interface "$want" -s -o /dev/null -m 4 -w '%{http_code}' 'https://223.5.5.5/resolve?name=qq.com&type=A' 2>/dev/null)
                if [[ $probe != 200 ]]; then mark 通过 "默认出口（$want）断外网已自动切备用" "$detail（当前不通外网，已正常改走 $other）"
                else mark 失败 "$what" "$detail"; fi
            fi
        else mark 失败 "$what" "$detail"; fi
    done
}

verify() {
    VERIFY_OK=0 VERIFY_BAD=0
    local c a='' d n tun_if mode='' clash_if='' def_if='' before=0 dev listen sent w gl v6 v6rt dual_text=否
    tun_if=$(ip -o -4 addr show 2>/dev/null | awk '{split($4, a, "/"); if (a[1] == "198.18.0.1") { print $2; exit }}')
    read_dual_exit_merge
    mode=$DE_MODE clash_if=$DE_CLASH def_if=$DE_DEF
    if [[ -n $mode && -z $def_if ]]; then
        for d in /sys/class/net/*; do
            n=${d##*/}
            [[ -e $d/device && $n != "$clash_if" && $(cat "$d/operstate" 2>/dev/null) == up ]] && { def_if=$n; break; }
        done
    fi
    [[ $mode == all ]] && dual_text="all（开 TUN 时一切走 $clash_if，关 TUN 走 $def_if）"
    [[ $mode == split ]] && dual_text="split（代理走 $clash_if，直连走 $def_if）"
    read_active_profile_state
    say ''
    say "TUN：$([[ -n $tun_if ]] && echo "开（$tun_if）" || echo 关)；当前配置：${CUR_NAME:-未知}；双出口：$dual_text" "$CYAN"
    if (( ! COMBINED_ACTIVE && ! SAFE_ACTIVE )); then
        mark 失败 '当前启用的配置' "当前是「${CUR_NAME:-$CUR_UID}」，不是「组合配置」或「安全直连」，分流与防泄露规则未生效：请到订阅页启用「组合配置」"
    fi
    check_active_groups
    if [[ -n $tun_if ]]; then
        if (( SAFE_ACTIVE )); then
            if [[ -z $(trace https://claude.ai/cdn-cgi/trace) ]]; then mark 通过 '安全直连已拦截 AI（claude.ai）' '连接已拒绝，未用真实 IP 发出'
            else mark 失败 '安全直连未拦住 AI' '拿到响应：请确认首页处于「规则」模式，不要切到「直连」模式'; fi
            if [[ -z $(curl -sI -m 8 https://withpersona.com/ 2>/dev/null) ]]; then mark 通过 '安全直连已拦截 KYC（withpersona.com）' '连接已拒绝，未用真实 IP 发出'
            else mark 失败 '安全直连未拦住 KYC' '拿到响应：请确认首页处于「规则」模式，不要切到「直连」模式'; fi
            if [[ -z $(curl -sI -m 8 https://www.google.com/generate_204 2>/dev/null) ]]; then mark 通过 '安全直连已拦截 Google' '连接已拒绝，未用真实 IP 发出'
            else mark 失败 '安全直连未拦住 Google' '拿到响应：请确认首页处于「规则」模式，不要切到「直连」模式'; fi
            c=$(curl -s -m 12 https://myip.ipip.net 2>/dev/null)
            if [[ -n $c ]]; then mark 通过 '其余网站与国内必应正常直连' "$(trim "$c")"; else mark 失败 '其余网站正常直连' '没有响应'; fi
        else
            [[ $mode == all && -n $def_if ]] && before=$(cat "/sys/class/net/$def_if/statistics/tx_bytes" 2>/dev/null || echo 0)
            c=$(trace https://claude.ai/cdn-cgi/trace)
            if [[ -z $c ]]; then mark 失败 'Claude 走 AI 节点' '没有响应：AI 组是不是还停在「拒绝」？'
            elif [[ $(kv loc "$c") =~ ^(CN|HK|MO|RU|IR|KP)$ ]]; then mark 失败 'Claude 走 AI 节点' "出口 $(kv ip "$c") 在 $(kv loc "$c")，这个地区不支持 AI"
            else mark 通过 'Claude 走 AI 节点' "出口 $(kv ip "$c")，地区 $(kv loc "$c")"; fi
            c=$(trace https://challenges.cloudflare.com/cdn-cgi/trace)
            if [[ -z $c ]]; then mark 失败 'Cloudflare 验证码走 AI 节点' '没有响应：AI 组是不是还停在「拒绝」？'
            elif [[ $(kv loc "$c") =~ ^(CN|HK|MO|RU|IR|KP)$ ]]; then mark 失败 'Cloudflare 验证码走 AI 节点' "出口 $(kv ip "$c") 在 $(kv loc "$c")，未走支持 AI 的节点"
            else mark 通过 'Cloudflare 验证码走 AI 节点' "出口 $(kv ip "$c")，地区 $(kv loc "$c")"; fi
            gl=$(curl -s -m 15 -A "$VERIFY_UA" -H 'Accept-Language: en-US' https://www.youtube.com/ 2>/dev/null | grep -oE '"GL":"[A-Z]{2}"' | head -1 | cut -d'"' -f4)
            if [[ -z $gl ]]; then mark 跳过 'Google 认定的地区' '没取到（YouTube 没有响应）'
            elif [[ $gl =~ ^(CN|HK|MO)$ ]]; then mark 失败 'Google 认定的地区' "Google 认为你在 $gl，Gemini 等 Google AI 可能用不了：给 AI 组换一个未被 Google 送中的节点"
            else mark 通过 'Google 认定的地区' "$gl（Google 全系均走 AI 层）"; fi
            c=$(trace https://www.cloudflare.com/cdn-cgi/trace)
            if [[ -n $c ]]; then mark 信息 '其他网站的出口' "$(kv ip "$c")，地区 $(kv loc "$c")（应是「其他」层所选节点）"; check_clock_skew "$(kv ts "$c")"; else mark 失败 '其他网站的出口' '没有响应'; fi
            c=$(curl -s -m 12 https://myip.ipip.net 2>/dev/null)
            if [[ -n $c ]]; then mark 信息 '国内网站直连' "$(trim "$c")"; else mark 失败 '国内网站直连' '没有响应'; fi
            a=$(dns_a claude.ai)
            if [[ $a == 198.18.* ]]; then mark 通过 'DNS 被 Clash 接管' "查询拿到假 IP $a"; else mark 失败 'DNS 被 Clash 接管' "拿到的是 ${a:-（没有结果）}"; fi
            if command -v dig >/dev/null 2>&1; then
                w=$(dig +short TXT whoami.ds.akahelp.net 2>/dev/null | tr -d '"' | grep '^ecs' | tr '\n' ' ')
                if [[ -n $w ]]; then mark 信息 'Clash 自己的境外查询出口' "$w"; else mark 跳过 'Clash 自己的境外查询出口' '查询没有返回'; fi
            else
                mark 跳过 'Clash 自己的境外查询出口' '没装 dig（dnsutils / bind-utils）'
            fi
            if [[ $mode == all && -n $def_if ]]; then
                sent=$(( $(cat "/sys/class/net/$def_if/statistics/tx_bytes" 2>/dev/null || echo 0) - before ))
                if (( sent < 65536 )); then mark 通过 "默认出口（$def_if）基本不发数据" "测试期间只发出 $(( sent / 1024 )) KB"
                else mark 失败 "默认出口（$def_if）基本不发数据" "测试期间发出 $(( sent / 1024 )) KB"; fi
            fi
            if [[ $mode == split && -n $def_if ]]; then test_split_exit "$clash_if" "$def_if"; fi
        fi
    else
        mark 跳过 'Claude / DNS 相关检查' 'TUN 关着时这些请求会直连出去，所以不测；打开 TUN 后再运行一次 --verify'
        c=$(trace https://www.cloudflare.com/cdn-cgi/trace)
        if [[ -n $c ]]; then mark 信息 'TUN 关时的出口' "$(kv ip "$c")，地区 $(kv loc "$c")（应是本地网络）"; check_clock_skew "$(kv ts "$c")"; fi
        if [[ -n $mode ]]; then
            dev=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit }}')
            if [[ -n $dev ]] && { [[ -n $def_if && $dev == "$def_if" ]] || [[ -z $def_if && $dev != "$clash_if" ]]; }; then
                mark 通过 "TUN 关时走默认出口（$def_if）" "系统选 $dev"
            else
                mark 失败 "TUN 关时走默认出口（$def_if）" "系统选 ${dev:-（没有路由）}"
            fi
        fi
    fi
    # 组合配置只走 IPv4：物理网卡上有公网 IPv6 或 IPv6 默认路由时，流量和 WebRTC 可能绕过 Clash
    v6='' v6rt=''
    for d in /sys/class/net/*; do
        n=${d##*/}
        [[ -e $d/device ]] && ip -6 -o addr show dev "$n" scope global 2>/dev/null | grep -q . && { v6=$n; break; }
    done
    v6rt=$(ip -6 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit }}')
    [[ -n $tun_if && $v6rt == "$tun_if" ]] && v6rt=''
    if [[ -n $v6 ]]; then mark 失败 '没有绕过 Clash 的 IPv6' "$v6 有公网 IPv6，IPv6 流量可能绕过 Clash。关掉它（NetworkManager：nmcli connection modify 连接名 ipv6.method disabled）"
    elif [[ -n $v6rt ]]; then mark 失败 '没有绕过 Clash 的 IPv6' "存在经 $v6rt 出去的 IPv6 默认路由，可能绕过 Clash。请关掉 $v6rt 的 IPv6"
    else mark 通过 '没有绕过 Clash 的 IPv6' '物理网卡上都没有公网 IPv6，且无 IPv6 默认路由'; fi
    local rp_all rp_def fw_hint=''
    rp_all=$(cat /proc/sys/net/ipv4/conf/all/rp_filter 2>/dev/null)
    rp_def=$(cat /proc/sys/net/ipv4/conf/default/rp_filter 2>/dev/null)
    if [[ $rp_all == 2 || ( $rp_all == 0 && $rp_def != 1 ) ]]; then
        mark 通过 '反向路径校验兼容 TUN（rp_filter）' "all=${rp_all:-?}，default=${rp_def:-?}（非严格模式）"
    else
        mark 失败 '反向路径校验兼容 TUN（rp_filter）' "当前 all=${rp_all:-?}、default=${rp_def:-?}（严格模式 1 会丢弃 TUN 与双出口回包，重新运行脚本或设 net.ipv4.conf.all.rp_filter=2）"
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
        [[ -n $tun_if && $a != 198.18.* && $SAFE_ACTIVE -eq 0 ]] && fw_hint='（检测到 firewalld 运行中：若未放行 Mihomo 接口，运行 sudo firewall-cmd --zone=trusted --add-interface=Mihomo --permanent && sudo firewall-cmd --zone=trusted --add-interface=Mihomo）'
        [[ -n $fw_hint ]] && mark 提醒 'firewalld 检查提示' "$fw_hint"
    fi
    listen=$(ss -H -lun 2>/dev/null | awk '{print $4}' | grep -E ':1053$')
    if [[ -z $listen ]]; then mark 跳过 'DNS 只监听本机' 'Clash 没在运行'
    elif ! grep -vqE '^127\.0\.0\.1:1053$' <<< "$listen"; then mark 通过 'DNS 只监听本机' '只有 127.0.0.1:1053'
    else mark 失败 'DNS 只监听本机' "$(tr '\n' ' ' <<< "$listen")"; fi
    verify_common_configs_and_env "$mode"
    if [[ -n $mode && -n $def_if && -n $clash_if ]]; then
        local mw mf
        mw=$(route_metric "$def_if"); mf=$(route_metric "$clash_if")
        if [[ -n $mw && -n $mf ]] && (( mw >= mf )); then
            mark 提醒 '双出口网卡跃点数顺序' "${def_if}（${mw}）不小于 ${clash_if}（${mf}），关 TUN 时可能走错出口，重新运行脚本可修复"
        fi
    fi
    if command -v gsettings >/dev/null 2>&1; then
        local gmode
        gmode=$(gsettings get org.gnome.system.proxy mode 2>/dev/null | tr -d "'")
        if [[ $gmode == manual || $gmode == auto ]]; then
            mark 提醒 '桌面系统代理残留' "GNOME 系统代理模式为 ${gmode}，纯 TUN 模式下建议设为 none，防残留旧端口断网"
        fi
    fi
    check_chromium_browser Chrome "${XDG_CONFIG_HOME:-$HOME/.config}/google-chrome/Local State" chrome
    check_chromium_browser Chromium "${XDG_CONFIG_HOME:-$HOME/.config}/chromium/Local State" chrome
    check_chromium_browser Edge "${XDG_CONFIG_HOME:-$HOME/.config}/microsoft-edge/Local State" edge
    check_chromium_browser Brave "${XDG_CONFIG_HOME:-$HOME/.config}/BraveSoftware/Brave-Browser/Local State" brave
    check_gecko_browser Firefox "$HOME/.mozilla/firefox" "$HOME/.var/app/org.mozilla.firefox/.mozilla/firefox"
    check_gecko_browser 'Zen Browser' "${XDG_CONFIG_HOME:-$HOME/.config}/zen" "$HOME/.zen" "$HOME/.var/app/app.zen_browser.zen/.zen" "$HOME/.var/app/io.github.zen_browser.zen/.zen"
    say ''
    say "通过 $VERIFY_OK 项，失败 $VERIFY_BAD 项。失效保护需要手动测：AI 组临时选「拒绝」，claude.ai 应该打不开。" "$( (( VERIFY_BAD )) && echo "$RED" || echo "$GREEN")"
    (( VERIFY_BAD == 0 ))
}

NTP_DROPIN=/etc/systemd/timesyncd.conf.d/50-clash-ai.conf
RPFILTER_CONF=/etc/sysctl.d/99-clash-ai-rpfilter.conf
NM_IPV6_DISPATCHER=/etc/NetworkManager/dispatcher.d/99-clash-ai-no-ipv6
NTP_SET=0
RPFILTER_SET=0
FIREWALLD_SET=0
NM_IPV6_HOOK_SET=0

set_timezone() {
    [[ $TIMEZONE == skip ]] && return 0
    if [[ -d /run/systemd/system ]] && command -v timedatectl >/dev/null 2>&1; then
        "${SUDO[@]}" timedatectl set-timezone "$TIMEZONE"
    else
        "${SUDO[@]}" ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime &&
            { [[ ! -f /etc/timezone ]] || printf '%s\n' "$TIMEZONE" | "${SUDO[@]}" tee /etc/timezone >/dev/null; }
    fi && say "时区已设为 $TIMEZONE" || say "时区没设好，可以之后手动运行 sudo timedatectl set-timezone $TIMEZONE" "$YELLOW"
}
set_ntp() {
    if systemctl cat systemd-timesyncd.service >/dev/null 2>&1; then
        if "${SUDO[@]}" mkdir -p "${NTP_DROPIN%/*}" &&
            printf '# 由 setup-clash-ai.sh 生成：直连国内 NTP；对时只返回 UTC 时间，不会暴露时区\n[Time]\nNTP=ntp.aliyun.com time.windows.com\n' | "${SUDO[@]}" tee "$NTP_DROPIN" >/dev/null; then
            NTP_SET=1
            "${SUDO[@]}" timedatectl set-ntp true >/dev/null 2>&1
            "${SUDO[@]}" systemctl restart systemd-timesyncd >/dev/null 2>&1
            if systemctl is-active --quiet systemd-timesyncd; then
                say '已开启自动对时（systemd-timesyncd：阿里云、微软 NTP）'
            else
                say '对时服务 systemd-timesyncd 没有跑起来：WSL、容器里由宿主机对时，可以不管；其他情况运行 systemctl status systemd-timesyncd 查原因。' "$YELLOW"
            fi
        else
            say '自动对时没设好，可以之后手动运行 sudo timedatectl set-ntp true' "$YELLOW"
        fi
    elif systemctl is-active --quiet chronyd 2>/dev/null || systemctl is-active --quiet chrony 2>/dev/null; then
        "${SUDO[@]}" timedatectl set-ntp true >/dev/null 2>&1
        say '检测到 chrony，自动对时已开着；想换成阿里云 NTP，在 chrony 的配置里加一行 server ntp.aliyun.com iburst。' "$YELLOW"
    else
        say '没找到 systemd-timesyncd 或 chrony，跳过自动对时。' "$YELLOW"
    fi
}
set_rpfilter() {
    if "${SUDO[@]}" mkdir -p /etc/sysctl.d &&
        printf '# 由 setup-clash-ai.sh 生成：TUN 与双出口需要宽松反向路径校验（rp_filter=2），否则 Fedora 等发行版会丢弃 TUN / 副网卡回包\nnet.ipv4.conf.all.rp_filter = 2\nnet.ipv4.conf.default.rp_filter = 2\n' | "${SUDO[@]}" tee "$RPFILTER_CONF" >/dev/null &&
        "${SUDO[@]}" sysctl -w net.ipv4.conf.all.rp_filter=2 net.ipv4.conf.default.rp_filter=2 >/dev/null 2>&1; then
        RPFILTER_SET=1
        say '已开启宽松反向路径校验（rp_filter = 2，兼容 Fedora 等发行版 TUN 与双出口）'
    else
        say '没能设置 rp_filter=2，若开 TUN 后断网请手动运行 sudo sysctl -w net.ipv4.conf.all.rp_filter=2' "$YELLOW"
    fi
}
set_firewalld_tun() {
    command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null || return 0
    local changed=0 tun_dev
    for tun_dev in Mihomo Meta; do
        if ! "${SUDO[@]}" firewall-cmd --zone=trusted --query-interface="$tun_dev" >/dev/null 2>&1; then
            "${SUDO[@]}" firewall-cmd --zone=trusted --add-interface="$tun_dev" >/dev/null 2>&1 || true
            "${SUDO[@]}" firewall-cmd --permanent --zone=trusted --add-interface="$tun_dev" >/dev/null 2>&1 && changed=1
        fi
    done
    if (( changed )); then
        FIREWALLD_SET=1
        say '已将 TUN 虚拟网卡（Mihomo / Meta）加入 firewalld trusted 区域'
    else
        say 'firewalld 已放行 TUN 虚拟网卡（Mihomo / Meta）'
    fi
}
disable_ipv6_network() {
    local d n uuid ctype cdev cname method changed=0 left=''
    if command -v nmcli >/dev/null 2>&1; then
        while IFS=':' read -r uuid ctype cdev cname; do
            [[ $ctype == 802-11-wireless || $ctype == 802-3-ethernet ]] || continue
            method=$(nmcli -g ipv6.method connection show uuid "$uuid" 2>/dev/null)
            [[ $method == disabled || $method == ignore ]] && continue
            if "${SUDO[@]}" nmcli connection modify uuid "$uuid" ipv6.method disabled 2>/dev/null || "${SUDO[@]}" nmcli connection modify uuid "$uuid" ipv6.method ignore; then
                [[ -n $cdev && $cdev != -- ]] && { "${SUDO[@]}" nmcli device reapply "$cdev" >/dev/null 2>&1 || true; }
                say "已关闭连接档案「${cname//\\:/:}」的 IPv6"
                changed=1
            fi
        done < <(nmcli -t -f UUID,TYPE,DEVICE,NAME connection show 2>/dev/null)
        for d in /sys/class/net/*; do
            [[ -e $d/device ]] || continue
            "${SUDO[@]}" sysctl -qw "net.ipv6.conf.${d##*/}.disable_ipv6=1" >/dev/null 2>&1 || true
        done
        if "${SUDO[@]}" mkdir -p "${NM_IPV6_DISPATCHER%/*}" &&
            cat <<'HOOK' | "${SUDO[@]}" tee "$NM_IPV6_DISPATCHER" >/dev/null &&
#!/bin/sh
# 由 setup-clash-ai.sh 生成：新连 Wi-Fi / 热点 / USB 物理网卡时自动关闭其 IPv6（不影响 lo ::1 与容器虚拟网桥）
iface=$1 action=$2
[ -n "$iface" ] && [ -e "/sys/class/net/$iface/device" ] || exit 0
case "$action" in
    pre-up|up|dhcp4-change|dhcp6-change)
        sysctl -qw "net.ipv6.conf.$iface.disable_ipv6=1" 2>/dev/null || true
        if [ -n "${CONNECTION_UUID:-}" ] && command -v nmcli >/dev/null 2>&1; then
            m=$(nmcli -g ipv6.method connection show uuid "$CONNECTION_UUID" 2>/dev/null)
            if [ "$m" != "disabled" ] && [ "$m" != "ignore" ]; then
                nmcli connection modify uuid "$CONNECTION_UUID" ipv6.method disabled >/dev/null 2>&1 || true
            fi
        fi
        ;;
esac
exit 0
HOOK
            "${SUDO[@]}" chown root:root "$NM_IPV6_DISPATCHER" &&
            "${SUDO[@]}" chmod 0755 "$NM_IPV6_DISPATCHER"; then
            command -v restorecon >/dev/null 2>&1 && "${SUDO[@]}" restorecon -F "$NM_IPV6_DISPATCHER" >/dev/null 2>&1 || true
            NM_IPV6_HOOK_SET=1
            say '已安装 NetworkManager 物理网卡 IPv6 自动防护钩子（日后连新 Wi-Fi / 热点也会自动关 IPv6，不影响本地 ::1 与容器）'
        fi
        (( changed )) || say '所有有线/无线连接档案的 IPv6 均已关闭'
    else
        say '没有 NetworkManager（nmcli），仅对当前物理网卡临时关闭 IPv6。' "$YELLOW"
        for d in /sys/class/net/*; do
            [[ -e $d/device ]] || continue
            "${SUDO[@]}" sysctl -qw "net.ipv6.conf.${d##*/}.disable_ipv6=1" >/dev/null 2>&1 || true
        done
    fi
    for d in /sys/class/net/*; do
        [[ -e $d/device ]] || continue
        n=${d##*/}
        if ip -6 -o addr show dev "$n" scope global 2>/dev/null | grep -q .; then
            left="${left}${left:+、}${n}"
        fi
    done
    if [[ -n $left ]]; then
        say "注意：$left 上仍有公网 IPv6，请手动关闭它的 IPv6 以防绕过 Clash。" "$YELLOW"
    fi
}
set_dual_exit_network() {
    local conn def_conn mw mf
    if ! command -v nmcli >/dev/null 2>&1; then
        say "没有 NetworkManager（nmcli），双出口的网络设置要手动做：关掉「$CLASH_IF」的 IPv6，并让「$DEFAULT_IF」默认路由的跃点数比它小。" "$YELLOW"
        return 0
    fi
    conn=$(nmcli -g GENERAL.CONNECTION device show "$CLASH_IF" 2>/dev/null)
    if [[ -z $conn || $conn == -- ]]; then
        say "「$CLASH_IF」现在没有连接：连上之后再运行一次脚本，才能改它的 IPv6 和跃点数。" "$YELLOW"
        return 0
    fi
    if { "${SUDO[@]}" nmcli connection modify "$conn" ipv6.method disabled 2>/dev/null || "${SUDO[@]}" nmcli connection modify "$conn" ipv6.method ignore; } &&
        "${SUDO[@]}" nmcli connection modify "$conn" ipv4.route-metric 600; then
        "${SUDO[@]}" nmcli device reapply "$CLASH_IF" >/dev/null 2>&1 || say "  改动要等「$CLASH_IF」重新连接后生效" "$YELLOW"
        say "双出口：Clash 出口的连接「$conn」已关闭 IPv6，默认路由跃点数设为 600"
    else
        say "没改成「$conn」的设置，请在网络设置里手动关掉它的 IPv6" "$YELLOW"
    fi
    mw=$(route_metric "$DEFAULT_IF")
    if [[ -n $mw ]] && (( mw >= 600 )); then
        def_conn=$(nmcli -g GENERAL.CONNECTION device show "$DEFAULT_IF" 2>/dev/null)
        if [[ -n $def_conn && $def_conn != -- ]] && "${SUDO[@]}" nmcli connection modify "$def_conn" ipv4.route-metric 100 2>/dev/null; then
            "${SUDO[@]}" nmcli device reapply "$DEFAULT_IF" >/dev/null 2>&1 || true
            say "双出口：默认出口的连接「$def_conn」（$DEFAULT_IF）原跃点数为 $mw，已调低为 100"
        fi
    fi
    mw=$(route_metric "$DEFAULT_IF"); mf=$(route_metric "$CLASH_IF")
    if [[ -n $mw && -n $mf ]] && (( mw >= mf )); then
        say "注意：「$DEFAULT_IF」默认路由的跃点数（$mw）不比「$CLASH_IF」（$mf）小，TUN 关时可能走「$CLASH_IF」。" "$YELLOW"
    fi
}

main() {
    local i k d dual_text=否
    local -a names=() nics=()
    if (( EUID == 0 )) && [[ -z $CLASH_DIR ]]; then
        die '请用普通用户运行，不要加 sudo：配置在你自己的用户目录里，需要 root 的步骤脚本会自己调用 sudo。'
    fi
    [[ -f $VERGE_DIR/profiles.yaml ]] || die "找不到 Clash Verge 的配置目录 $VERGE_DIR。请先安装 Clash Verge Rev 并至少打开一次。"
    if (( VERIFY )); then verify; exit $?; fi
    if (( UPDATE_NODES )); then update_nodes; exit $?; fi

    say '=== Clash Verge 分流配置：安全连接 AI、合理分流、安全连接代理 ===' "$CYAN"
    (( DRY_RUN )) && say '（演练模式：只生成并检查配置，不改任何东西）' "$YELLOW"

    # 1–2. 选订阅与筛 AI 节点
    select_subscriptions_and_ai

    # 3. 时区
    if [[ -z $TIMEZONE ]]; then
        say ''
        say '时区要和 AI 节点所在地一致（网站会看到系统时区）：'
        for i in "${!TZ_IDS[@]}"; do say "  $(( i + 1 )). ${TZ_LABELS[i]}"; done
        ask_index '选哪个？' "${#TZ_IDS[@]}" 1; TIMEZONE=${TZ_IDS[REPLY_VAL]}
    fi
    if [[ $TIMEZONE != skip && ( $TIMEZONE == *..* || ! -f /usr/share/zoneinfo/$TIMEZONE ) ]]; then
        die "没有这个时区：$TIMEZONE（用 timedatectl list-timezones 查，或填 skip）"
    fi

    # 4. 广告拦截默认开不开
    [[ -n $ADBLOCK ]] || { ask_choice '广告拦截默认开吗？on / off' off on off; ADBLOCK=$REPLY_VAL; }

    # 5. 双出口
    if [[ -z $DUAL_EXIT ]]; then
        say ''
        say '双出口：电脑同时连着两个网络（比如网线和手机热点）时，可以让流量分开走。只有一个网络就选 no。'
        say '  split  直连流量走「默认出口」，代理流量（所有节点）走「Clash 出口」，默认出口断网自动切备用（校园网+手机热点省流量首选）'
        say '  all    开 TUN 时一切经 Clash 从「Clash 出口」出去，关 TUN 时一切走「默认出口」（严格隔离内网首选）'
        ask_choice '用哪种？no / all / split' no no all split yes; DUAL_EXIT=$REPLY_VAL
        [[ $DUAL_EXIT == yes ]] && DUAL_EXIT=all
    fi
    if [[ $DUAL_EXIT != no ]]; then
        local def_wired=0 def_wifi=0 kind def_role clash_role lan_if found
        for d in /sys/class/net/*; do [[ -e $d/device ]] && nics+=("${d##*/}"); done
        if [[ -z $DEFAULT_IF || -z $CLASH_IF ]]; then
            (( ${#nics[@]} >= 2 )) || die "双出口需要两块物理网卡，这台电脑只找到 ${#nics[@]} 块。"
            say '物理网卡：'
            for i in "${!nics[@]}"; do
                if [[ -d /sys/class/net/${nics[i]}/wireless || -e /sys/class/net/${nics[i]}/phy80211 ]]; then
                    kind=无线; (( def_wifi )) || def_wifi=$(( i + 1 ))
                else
                    kind=有线; (( def_wired )) || def_wired=$(( i + 1 ))
                fi
                say "  $(( i + 1 )). ${nics[i]}（$kind，$(cat "/sys/class/net/${nics[i]}/operstate" 2>/dev/null)）"
            done
            (( def_wired )) || def_wired=1; (( def_wifi )) || def_wifi=2
            (( def_wifi != def_wired )) || def_wifi=$(( def_wired == 1 ? 2 : 1 ))
            if [[ $DUAL_EXIT == all ]]; then def_role='关 TUN 时一切走它' clash_role='开 TUN 时一切走它'
            else def_role='直连流量和关 TUN 时都走它' clash_role='代理流量（所有节点）走它'; fi
            [[ -n $DEFAULT_IF ]] || { ask_index "哪块网卡做「默认出口」（$def_role）？" "${#nics[@]}" "$def_wired"; DEFAULT_IF=${nics[REPLY_VAL]}; }
            [[ -n $CLASH_IF ]] || { ask_index "哪块网卡做「Clash 出口」（$clash_role）？" "${#nics[@]}" "$def_wifi"; CLASH_IF=${nics[REPLY_VAL]}; }
        fi
        [[ -e /sys/class/net/$DEFAULT_IF && -e /sys/class/net/$CLASH_IF ]] || die "找不到网卡「$DEFAULT_IF」或「$CLASH_IF」。"
        [[ $DEFAULT_IF != "$CLASH_IF" ]] || die '默认出口和 Clash 出口不能是同一块网卡。'
        if [[ $DUAL_EXIT == all ]]; then lan_if=$CLASH_IF; else lan_if=$DEFAULT_IF; fi
        if [[ -z $LAN_DNS ]]; then
            found=$(detect_dns "$lan_if")
            if [[ -n $found ]]; then ask "局域网域名用的 DNS（从「$lan_if」读到的，回车确认）" "$found"
            else ask "没读到「$lan_if」的 DNS。运行 resolvectl dns 或 nmcli device show，把「$lan_if」的 DNS 填在这里" ''; fi
            LAN_DNS=$REPLY_VAL
        fi
        local re_ip='^([0-9]{1,3}\.){3}[0-9]{1,3}$'
        [[ $LAN_DNS =~ $re_ip ]] || die "局域网 DNS「$LAN_DNS」不是 IPv4 地址。"
    fi

    # 汇总
    for i in "${CHOSEN[@]}"; do names+=("${SUB_NAME[i]}"); done
    say ''
    say '=== 将要做的事 ===' "$CYAN"
    say "  订阅：$(join_by '、' "${names[@]}")"
    [[ $DUAL_EXIT == all ]] && dual_text="all（开 TUN 时一切走 $CLASH_IF，关 TUN 走 $DEFAULT_IF；局域网 DNS $LAN_DNS）"
    [[ $DUAL_EXIT == split ]] && dual_text="split（直连走 $DEFAULT_IF，代理走 $CLASH_IF；局域网 DNS $LAN_DNS）"
    say "  时区：$TIMEZONE；广告拦截默认：$ADBLOCK；双出口：$dual_text"
    if (( SKIP_SYSTEM )); then say '  系统设置：按 --skip-system 不动'
    else say '  系统设置：设时区与对时、rp_filter=2、放行 firewalld TUN 接口，关闭所有有线/无线连接的 IPv6 并安装新网络自动防护钩子'; fi
    if (( ! DRY_RUN && ! YES )); then
        say '  执行时需要先退出 Clash Verge；退出期间 TUN 会断开，所有流量（包括 AI）都会直连。' "$YELLOW"
        ask_choice '确认开始？y / n' y yes no
        [[ $REPLY_VAL == yes ]] || { say '已取消，什么都没改。'; exit 0; }
    fi

    # 生成两份配置并用内核检查（--dry-run 在此结束退出）
    build_and_validate_profiles

    # 退出 Clash Verge 前先确认 config.yaml 格式与 sudo 权限，免得输密码或报错时一直断着代理
    if grep -Eq '^tun:[[:space:]]*[{][[:space:]]*[^}[:space:]]' "$VERGE_DIR/config.yaml" 2>/dev/null; then
        die 'config.yaml 里的 tun 是单行写法，脚本没法安全修改：先在 Clash Verge 的 TUN 设置里改一项再改回来（让它重新保存），然后重新运行。什么都没改。'
    fi
    SUDO=()
    if (( ! SKIP_SYSTEM && EUID != 0 )); then
        command -v sudo >/dev/null 2>&1 || die '改时区、对时和网络设置需要 sudo；只想改 Clash 就加 --skip-system。什么都没改。'
        say '改时区、对时、rp_filter、防火墙与关闭物理网卡 IPv6（或双出口网络设置）需要 root 权限，下面可能要你输入密码。'
        sudo -v || die '没拿到 sudo 权限，什么都没改。只想改 Clash 就加 --skip-system。'
        SUDO=(sudo)
    fi

    # 趁 Clash Verge 还开着预放规则集，然后退出（或等待退出）Clash Verge
    download_missing_rulesets
    wait_or_quit_clash

    # 备份
    local backup; backup="$VERGE_DIR/setup-backup-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$backup/profiles" || die "建不了备份目录 $backup，什么都没改。"
    for k in config.yaml verge.yaml profiles.yaml; do
        [[ -f $VERGE_DIR/$k ]] && { cp -p "$VERGE_DIR/$k" "$backup/" || die "备份 $k 失败，什么都没改。"; }
    done
    [[ -f $VERGE_DIR/profiles/Merge.yaml ]] && { cp -p "$VERGE_DIR/profiles/Merge.yaml" "$backup/profiles/" || die '备份 Merge.yaml 失败，什么都没改。'; }
    {
        echo "# 时区"; current_timezone
        echo "# rp_filter"; grep -H . /proc/sys/net/ipv4/conf/{all,default}/rp_filter 2>/dev/null
        echo "# 网卡地址"; ip -o addr show 2>/dev/null
        echo "# 路由"; ip route show 2>/dev/null; ip -6 route show 2>/dev/null
        if command -v nmcli >/dev/null 2>&1; then
            echo "# NetworkManager 正在用的连接"; nmcli -t -f NAME,DEVICE,TYPE connection show --active 2>/dev/null
            for d in /sys/class/net/*; do
                [[ -e $d/device ]] || continue
                k=$(nmcli -g GENERAL.CONNECTION device show "${d##*/}" 2>/dev/null)
                [[ -n $k && $k != -- ]] && nmcli -g ipv6.method,ipv4.route-metric connection show "$k" 2>/dev/null | sed "s/^/$k (${d##*/}): /"
            done
        fi
    } > "$backup/system-state.txt" 2>&1
    say "已备份到 $backup" "$GREEN"

    # 系统设置
    if (( SKIP_SYSTEM )); then
        say '按 --skip-system 跳过时区、对时和网络设置' "$YELLOW"
    else
        set_timezone
        set_ntp
        set_rpfilter
        set_firewalld_tun
        disable_ipv6_network
        if [[ $DUAL_EXIT != no ]]; then set_dual_exit_network; fi
    fi

    # Clash Verge 基础设置：config.yaml
    load_lines "$VERGE_DIR/config.yaml"
    set_top_key mode rule
    set_top_key ipv6 false
    set_tun_key device Mihomo
    set_tun_key stack mixed
    set_tun_key auto-route true
    set_tun_key strict-route true
    set_tun_list dns-hijack any:53 'tcp://any:53'
    if [[ $DUAL_EXIT == all ]]; then set_tun_key auto-detect-interface false; else set_tun_key auto-detect-interface true; fi
    save_lines "$VERGE_DIR/config.yaml" || die '写 config.yaml 失败。'

    # 写入 verge.yaml、Merge.yaml、组合配置、安全直连并按需重开 Clash Verge
    write_verge_and_profiles "$backup"

    say ''
    say '=== 配置完成，接下来请手动做三件事 ===' "$GREEN"
    if [[ -n $(group_now AI) ]]; then say '  1. Clash Verge 已经在用「组合配置」。'
    elif clash_running; then say '  1. Clash Verge 在运行：到「订阅」页确认「组合配置」是当前配置（没有的话点一下它）。'
    else say '  1. 打开 Clash Verge（会自动启用「组合配置」）。'; fi
    say '  2. 马上到「代理」页，在 AI 组里选一个节点（AI 组默认是「拒绝」，不选的话 AI 与 Google 全系都连不上）。'
    say '     「其他」组选日常代理节点即可（Google / Gemini 与 Cloudflare 验证码已归入 AI 组，「其他」组选低倍率或香港节点也不影响 AI）。'
    if ip -o -4 addr show 2>/dev/null | grep -q ' 198\.18\.0\.1/'; then say '  3. 确认首页的「虚拟网卡模式」（TUN）开着（现在是开的）。'
    else say '  3. 回首页打开「虚拟网卡模式」（TUN；第一次会要求安装服务）。'; fi
    say '     不使用代理时，在「订阅」页点一下「安全直连」（保持「规则」模式与 TUN 开启，勿切首页的「直连」模式），即可直连上网并封死 AI / KYC / Google 防泄露。'
    say '     日后在 Clash Verge 更新了机场订阅时，运行  bash setup-clash-ai.sh --update-nodes  即可同步新节点。'
    say '  然后运行  bash setup-clash-ai.sh --verify  检查。'
    say '  浏览器也要关掉 HTTP/3（chrome://flags/#enable-quic → Disabled）和安全 DNS，不然会出现切任何节点都卡或绕过分流。' "$YELLOW"
    say "  恢复原样：退出 Clash Verge，把 $backup 里的文件拷回 $VERGE_DIR（原来的时区、rp_filter、IPv6 和网络状态记在同目录的 system-state.txt 里；恢复 IPv6 用 nmcli connection modify '连接名' ipv6.method auto）。"
    (( NTP_SET )) && say "  对时设置在 $NTP_DROPIN，删掉它再运行 sudo systemctl restart systemd-timesyncd 就恢复。"
    (( RPFILTER_SET )) && say "  rp_filter 设置在 $RPFILTER_CONF，删掉它再运行 sudo sysctl --system 就恢复默认。"
    (( NM_IPV6_HOOK_SET )) && say "  新网络自动关 IPv6 钩子在 $NM_IPV6_DISPATCHER，删掉它并用 sudo sysctl -w net.ipv6.conf.网卡名.disable_ipv6=0 即可恢复。"
    (( FIREWALLD_SET )) && say '  firewalld 放行规则恢复：sudo firewall-cmd --permanent --zone=trusted --remove-interface=Mihomo --remove-interface=Meta && sudo firewall-cmd --reload'
    return 0
}

main
