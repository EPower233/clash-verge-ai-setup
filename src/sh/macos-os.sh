# ───────────── macOS 网络服务、进程与系统设置 ─────────────
# 物理网卡：networksetup 列出的硬件端口里系统里真有的那些（不含雷雳网桥），NIC_DEV / NIC_PORT 是同下标的两个数组
list_nics() {
    NIC_DEV=() NIC_PORT=()
    local l d port=''
    while IFS= read -r l; do
        case $l in
            'Hardware Port: '*) port=${l#Hardware Port: } ;;
            'Device: '*)
                d=${l#Device: }
                [[ $d == bridge* ]] && continue
                ifconfig "$d" >/dev/null 2>&1 || continue
                NIC_DEV+=("$d") NIC_PORT+=("$port") ;;
        esac
    done < <(networksetup -listallhardwareports 2>/dev/null)
}
nic_status() { ifconfig "$1" 2>/dev/null | awk '$1 == "status:" { print $2; exit }'; }
# 网卡收发的字节数：第 7 列是收，第 10 列是发（物理网卡那一行有 MAC 地址，列数是齐的）
nic_bytes() { netstat -ibn -I "$1" 2>/dev/null | awk -v c="$2" '$3 ~ /^<Link/ { print $c; exit }'; }
# 网卡对应的网络服务名（「网络」设置里显示的名字，比如 Wi-Fi）
service_of() {
    networksetup -listnetworkserviceorder 2>/dev/null | awk -v d="$1" '
        /^\([0-9*]+\) / { s = $0; sub(/^\([0-9*]+\) /, "", s); sub(/^\*/, "", s) }
        index($0, "Device: " d ")") { print s; exit }'
}
route_if() { route -n get "$1" 2>/dev/null | awk '$1 == "interface:" { print $2; exit }'; }
service_ipv6_mode() { networksetup -getinfo "$1" 2>/dev/null | sed -n 's/^IPv6:[[:space:]]*//p' | head -1; }
# 列出所有物理网卡对应的已启用网络服务（PHYS_SERVICES）和其中还没关 IPv6 的服务（V6_SERVICES）
collect_ipv6_services() {
    PHYS_SERVICES=() V6_SERVICES=()
    local i s dup x m
    list_nics
    for i in "${!NIC_DEV[@]}"; do
        s=$(service_of "${NIC_DEV[i]}")
        [[ -n $s ]] || continue
        [[ $(networksetup -getnetworkserviceenabled "$s" 2>/dev/null) == Enabled ]] || continue
        dup=0; for x in "${PHYS_SERVICES[@]}"; do [[ $x == "$s" ]] && dup=1; done
        (( dup )) && continue
        PHYS_SERVICES+=("$s")
        m=$(service_ipv6_mode "$s")
        if [[ -n $m && $m != Off && $m != Link-local* ]]; then
            V6_SERVICES+=("$s")
        fi
    done
}
detect_dns() {
    local d
    d=$(ipconfig getoption "$1" domain_name_server 2>/dev/null)
    [[ -n $d ]] || d=$(ipconfig getoption "$1" router 2>/dev/null)
    printf '%s' "$d"
}
dns_a() {
    if command -v dig >/dev/null 2>&1; then dig +short +time=3 +tries=1 @223.5.5.5 "$1" A 2>/dev/null | grep -E '^[0-9.]+$' | head -1
    else nslookup "$1" 223.5.5.5 2>/dev/null | awk '/^Address: /{print $2}' | grep -E '^[0-9.]+$' | head -1; fi
}

APP=''
find_app() {
    local p
    for p in "/Applications/Clash Verge.app" "$HOME/Applications/Clash Verge.app"; do [[ -d $p ]] && { printf '%s' "$p"; return 0; }; done
    p=$(ps -axo comm= 2>/dev/null | grep -m1 '/Contents/MacOS/clash-verge$')
    [[ -n $p ]] && printf '%s' "${p%/Contents/MacOS/*}"
}
clash_running() { pgrep -x clash-verge >/dev/null 2>&1; }
quit_clash() {
    local n
    APP=${APP:-$(find_app)}
    osascript -e 'quit app "Clash Verge"' >/dev/null 2>&1
    for (( n = 0; n < 20; n++ )); do clash_running || return 0; sleep 1; done
    pkill -x clash-verge >/dev/null 2>&1
    for (( n = 0; n < 10; n++ )); do clash_running || return 0; sleep 1; done
    return 1
}
REOPEN=0
reopen_clash() {
    local rc=$?
    if (( REOPEN )); then
        REOPEN=0
        APP=${APP:-$(find_app)}
        if [[ -n $APP ]] && open "$APP" >/dev/null 2>&1; then say '已重新打开 Clash Verge。' "$GREEN"
        else say '没能重新打开 Clash Verge，请手动打开它。' "$YELLOW"; fi
    fi
    return "$rc"
}
trap reopen_clash EXIT

find_mihomo() {
    local k app
    if [[ -n $MIHOMO ]]; then
        [[ -x $MIHOMO ]] || die "--mihomo 指定的「${MIHOMO}」不能执行。"
        printf '%s' "$MIHOMO"
        return 0
    fi
    app=${APP:-$(find_app)}
    for k in "$app/Contents/MacOS/verge-mihomo" "$(command -v verge-mihomo 2>/dev/null)"; do
        [[ -n $k && $k != /Contents/* && -x $k ]] && { printf '%s' "$k"; return 0; }
    done
}

# split 双出口：分别下载 1 MB，看是哪块网卡在收（会经 Clash 出口用掉约 1 MB 流量）
test_split_exit() {
    local kind url range want other what w0 o0 got w o detail probe
    for kind in proxy direct; do
        if [[ $kind == proxy ]]; then url='https://speed.cloudflare.com/__down?bytes=1048576' range='' want=$1 other=$2 what="代理流量走 Clash 出口（$1）"
        else url='https://mirrors.aliyun.com/ubuntu/ls-lR.gz' range='0-1048575' want=$2 other=$1 what="直连流量走默认出口（$2）"; fi
        w0=$(nic_bytes "$want" 7); o0=$(nic_bytes "$other" 7)
        got=$(curl -s -o /dev/null -m 30 ${range:+-r "$range"} -w '%{size_download}' "$url" 2>/dev/null); got=${got%%.*}; got=${got:-0}
        w=$(( ${w0:+$(nic_bytes "$want" 7)} - ${w0:-0} )); o=$(( ${o0:+$(nic_bytes "$other" 7)} - ${o0:-0} ))
        detail="$want 收到 $(( w / 1024 )) KB，$other 收到 $(( o / 1024 )) KB"
        if (( got < 524288 )); then mark 跳过 "$what" "下载没成功（只下到 $(( got / 1024 )) KB）"
        elif (( w * 10 >= got * 9 && o * 2 < got )); then mark 通过 "$what" "$detail"
        elif [[ $kind == direct ]] && (( o * 10 >= got * 9 )); then
            if [[ $(nic_status "$want") != active ]]; then
                mark 通过 "默认出口（$want）未连接已自动切备用" "$detail（已正常改走 $other）"
            else
                probe=$(curl --interface "$want" -s -o /dev/null -m 4 -w '%{http_code}' 'https://223.5.5.5/resolve?name=qq.com&type=A' 2>/dev/null)
                if [[ $probe != 200 ]]; then mark 通过 "默认出口（$want）断外网已自动切备用" "$detail（当前不通外网，已正常改走 $other）"
                else mark 失败 "$what" "$detail"; fi
            fi
        else mark 失败 "$what" "$detail"; fi
    done
}

current_timezone() { readlink /etc/localtime 2>/dev/null | sed 's#.*/zoneinfo/##'; }
auto_timezone_on() { [[ $(defaults read /Library/Preferences/com.apple.timezone.auto Active 2>/dev/null) == 1 ]]; }
current_ntp() { awk '$1 == "server" { print $2; exit }' /etc/ntp.conf 2>/dev/null; }

verify() {
    VERIFY_OK=0 VERIFY_BAD=0
    local c a='' i tun_if mode='' clash_if='' def_if='' before=0 dev listen sent w gl v6 v6svc v6rt v6dns dual_text=否
    tun_if=$(ifconfig 2>/dev/null | awk '/^[a-z]/ { i = $1; sub(/:$/, "", i) } /inet 198\.18\.0\.1 / { print i; exit }')
    read_dual_exit_merge
    mode=$DE_MODE clash_if=$DE_CLASH def_if=$DE_DEF
    if [[ -n $mode && -z $def_if ]]; then
        list_nics
        for i in "${!NIC_DEV[@]}"; do
            [[ ${NIC_DEV[i]} != "$clash_if" && $(nic_status "${NIC_DEV[i]}") == active ]] && { def_if=${NIC_DEV[i]}; break; }
        done
    fi
    [[ $mode == all ]] && dual_text="all（开 TUN 时一切走 ${clash_if}，关 TUN 走 ${def_if}）"
    [[ $mode == split ]] && dual_text="split（代理走 ${clash_if}，直连走 ${def_if}）"
    read_active_profile_state
    say ''
    say "TUN：$([[ -n $tun_if ]] && echo "开（${tun_if}）" || echo 关)；当前配置：${CUR_NAME:-未知}；双出口：$dual_text" "$CYAN"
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
            [[ $mode == all && -n $def_if ]] && before=$(nic_bytes "$def_if" 10)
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
            elif [[ $gl =~ ^(CN|HK|MO)$ ]]; then mark 失败 'Google 认定的地区' "Google 认为你在 ${gl}，Gemini 等 Google AI 可能用不了：给 AI 组换一个未被 Google 送中的节点"
            else mark 通过 'Google 认定的地区' "${gl}（Google 全系均走 AI 层）"; fi
            c=$(trace https://www.cloudflare.com/cdn-cgi/trace)
            if [[ -n $c ]]; then mark 信息 '其他网站的出口' "$(kv ip "$c")，地区 $(kv loc "$c")（应是「其他」层所选节点）"; check_clock_skew "$(kv ts "$c")"; else mark 失败 '其他网站的出口' '没有响应'; fi
            c=$(curl -s -m 12 https://myip.ipip.net 2>/dev/null)
            if [[ -n $c ]]; then mark 信息 '国内网站直连' "$(trim "$c")"; else mark 失败 '国内网站直连' '没有响应'; fi
            a=$(dns_a claude.ai)
            if [[ $a == 198.18.* ]]; then mark 通过 'DNS 被 Clash 接管' "查询拿到假 IP $a"; else mark 失败 'DNS 被 Clash 接管' "拿到的是 ${a:-（没有结果）}"; fi
            # 浏览器等程序用的是系统解析器，它发给系统 DNS 的查询也要被接管；用随机子域名，免得读到缓存
            a=$(dscacheutil -q host -a name "verify-$RANDOM$RANDOM.claude.ai" 2>/dev/null | awk '$1 == "ip_address:" { print $2; exit }')
            if [[ $a == 198.18.* ]]; then mark 通过 '系统 DNS 也被 Clash 接管' "系统解析拿到假 IP $a"
            else mark 失败 '系统 DNS 也被 Clash 接管' "系统解析拿到的是 ${a:-（没有结果）}：系统 DNS 绕过了 Clash，查询会泄露、结果可能被污染。在 Clash Verge 里关掉再打开一次 TUN（它开 TUN 时会临时接管系统 DNS）"; fi
            if command -v dig >/dev/null 2>&1; then
                w=$(dig +short TXT whoami.ds.akahelp.net 2>/dev/null | tr -d '"' | grep '^ecs' | tr '\n' ' ')
                if [[ -n $w ]]; then mark 信息 'Clash 自己的境外查询出口' "$w"; else mark 跳过 'Clash 自己的境外查询出口' '查询没有返回'; fi
            else
                mark 跳过 'Clash 自己的境外查询出口' '没有 dig'
            fi
            if [[ $mode == all && -n $def_if ]]; then
                sent=$(( $(nic_bytes "$def_if" 10) - ${before:-0} ))
                if (( sent < 65536 )); then mark 通过 "默认出口（${def_if}）基本不发数据" "测试期间只发出 $(( sent / 1024 )) KB"
                else mark 失败 "默认出口（${def_if}）基本不发数据" "测试期间发出 $(( sent / 1024 )) KB"; fi
            fi
            if [[ $mode == split && -n $def_if ]]; then test_split_exit "$clash_if" "$def_if"; fi
        fi
    else
        mark 跳过 'Claude / DNS 相关检查' 'TUN 关着时这些请求会直连出去，所以不测；打开 TUN 后再运行一次 --verify'
        c=$(trace https://www.cloudflare.com/cdn-cgi/trace)
        if [[ -n $c ]]; then mark 信息 'TUN 关时的出口' "$(kv ip "$c")，地区 $(kv loc "$c")（应是本地网络）"; check_clock_skew "$(kv ts "$c")"; fi
        if [[ -n $mode ]]; then
            dev=$(route_if 1.1.1.1)
            if [[ -n $dev ]] && { [[ -n $def_if && $dev == "$def_if" ]] || [[ -z $def_if && $dev != "$clash_if" ]]; }; then
                mark 通过 "TUN 关时走默认出口（${def_if}）" "系统选 $dev"
            else
                mark 失败 "TUN 关时走默认出口（${def_if}）" "系统选 ${dev:-（没有路由）}"
            fi
        fi
    fi
    # 组合配置只走 IPv4：物理网卡上有公网 IPv6、IPv6 默认路由或 IPv6 DNS 时，流量可能绕过 Clash 导致卡顿与真实 IP 泄露
    v6='' v6rt='' v6dns=''
    list_nics
    for i in "${!NIC_DEV[@]}"; do
        ifconfig "${NIC_DEV[i]}" 2>/dev/null | awk '$1 == "inet6" { print $2 }' | grep -qE '^[23]' && { v6=${NIC_DEV[i]}; break; }
    done
    v6rt=$(route -n get -inet6 2001:4860:4860::8888 2>/dev/null | awk '$1 == "interface:" { print $2; exit }')
    [[ $v6rt == utun* ]] && v6rt=''
    v6dns=$(scutil --dns 2>/dev/null | awk '/nameserver\[[0-9]+\] : [0-9a-fA-F]*:/ { print $3 }' | grep -vE '^(::1|fe80:)' | head -1)
    if [[ -n $v6 ]]; then
        v6svc=$(service_of "$v6")
        mark 失败 '没有绕过 Clash 的 IPv6' "$v6 有公网 IPv6，流量会绕过 Clash 导致卡顿与真实地区泄露。关掉它：sudo networksetup -setv6off '${v6svc:-网络服务名}'"
    elif [[ -n $v6rt ]]; then
        v6svc=$(service_of "$v6rt")
        mark 失败 '没有绕过 Clash 的 IPv6' "存在经 $v6rt 出去的 IPv6 默认路由，可能绕过 Clash。关掉它：sudo networksetup -setv6off '${v6svc:-网络服务名}'"
    elif [[ -n $v6dns ]]; then
        mark 失败 '没有绕过 Clash 的 IPv6' "系统 DNS 里还有 IPv6 服务器（$v6dns），可能绕过 IPv4 TUN。请对当前网络服务执行：sudo networksetup -setv6off 'Wi-Fi'"
    else
        mark 通过 '没有绕过 Clash 的 IPv6' '无公网 IPv6、无 IPv6 默认路由、无 IPv6 DNS'
    fi
    listen=$(netstat -anv -p udp 2>/dev/null | awk '$4 ~ /[.:]1053$/ { print $4 }')
    if [[ -z $listen ]]; then mark 跳过 'DNS 只监听本机' 'Clash 没在运行'
    elif ! grep -vqE '^127\.0\.0\.1[.:]1053$' <<< "$listen"; then mark 通过 'DNS 只监听本机' '只有 127.0.0.1:1053'
    else mark 失败 'DNS 只监听本机' "$(tr '\n' ' ' <<< "$listen")"; fi
    verify_common_configs_and_env "$mode"
    if [[ -n $mode && -n $def_if && -n $clash_if ]]; then
        local ord_res
        ord_res=$(networksetup -listnetworkserviceorder 2>/dev/null | awk -v d="$def_if" -v c="$clash_if" '
            index($0, "Device: " d ")") { dp = NR }
            index($0, "Device: " c ")") { cp = NR }
            END { if (dp > 0 && cp > 0 && dp >= cp) print "bad" }')
        if [[ $ord_res == bad ]]; then
            mark 提醒 '双出口网络服务顺序' "${def_if} 未排在 ${clash_if} 之前，关 TUN 时可能走错出口，重新运行脚本可修复"
        fi
    fi
    if scutil --proxy 2>/dev/null | awk '/HTTPEnable : 1|HTTPSEnable : 1|SOCKSEnable : 1/{f=1} END{exit !f}'; then
        mark 提醒 'macOS 系统代理残留' '系统网络设置里仍开着 HTTP/HTTPS/SOCKS 代理，纯 TUN 模式下建议关掉，防残留旧端口断网'
    fi
    check_chromium_browser Chrome "$HOME/Library/Application Support/Google/Chrome/Local State" chrome
    check_chromium_browser Edge "$HOME/Library/Application Support/Microsoft Edge/Local State" edge
    check_chromium_browser Brave "$HOME/Library/Application Support/BraveSoftware/Brave-Browser/Local State" brave
    check_gecko_browser Firefox "$HOME/Library/Application Support/Firefox/Profiles"
    check_gecko_browser 'Zen Browser' "$HOME/Library/Application Support/zen/Profiles"
    if auto_timezone_on; then
        mark 失败 '时区不会被自动改掉' "「根据位置自动设置时区」开着，现在是 $(current_timezone)。关掉它：sudo defaults write /Library/Preferences/com.apple.timezone.auto Active -bool false"
    else
        mark 通过 '时区不会被自动改掉' "现在是 $(current_timezone)，没开「根据位置自动设置时区」"
    fi
    say ''
    say "通过 $VERIFY_OK 项，失败 $VERIFY_BAD 项。失效保护需要手动测：AI 组临时选「拒绝」，claude.ai 应该打不开。" "$( (( VERIFY_BAD )) && echo "$RED" || echo "$GREEN")"
    say '提示：若 Google 搜索仍显示真实城市，看页面底部来源小字：「根据你的设备」= 在「系统设置 → 隐私与安全性 → 定位服务」关掉浏览器的定位权限（防 Wi-Fi 周边定位）；用 Safari 时请关掉 iCloud 专用代理和 HTTP/3。' "$CYAN"
    (( VERIFY_BAD == 0 ))
}

set_timezone() {
    [[ $TIMEZONE == skip ]] && return 0
    if auto_timezone_on; then
        if "${SUDO[@]}" defaults write /Library/Preferences/com.apple.timezone.auto Active -bool false; then
            say '已关闭「根据位置自动设置时区」'
        else
            say '没关掉「根据位置自动设置时区」，请在「系统设置 → 通用 → 日期与时间」里手动关掉，不然时区会被改回去' "$YELLOW"
        fi
    fi
    [[ $(current_timezone) == "$TIMEZONE" ]] && { say "时区已经是 $TIMEZONE"; return 0; }
    "${SUDO[@]}" systemsetup -settimezone "$TIMEZONE" >/dev/null 2>&1 ||
        "${SUDO[@]}" ln -sf "/var/db/timezone/zoneinfo/$TIMEZONE" /etc/localtime
    if [[ $(current_timezone) == "$TIMEZONE" ]]; then say "时区已设为 $TIMEZONE"
    else say "时区没设好，可以之后手动运行 sudo systemsetup -settimezone $TIMEZONE" "$YELLOW"; fi
}
set_ntp() {
    if "${SUDO[@]}" systemsetup -setnetworktimeserver "$NTP_SERVER" >/dev/null 2>&1 &&
        "${SUDO[@]}" systemsetup -setusingnetworktime on >/dev/null 2>&1; then
        say "已开启自动对时（${NTP_SERVER}）"
    else
        say "自动对时没设好：在「系统设置 → 通用 → 日期与时间」里打开「自动设置时间和日期」，来源填 $NTP_SERVER" "$YELLOW"
    fi
}
disable_ipv6_services() {
    local s
    if (( ${#V6_SERVICES[@]} == 0 )); then
        say '物理网卡的 IPv6 已经关闭（或仅本地链接）'
        return 0
    fi
    for s in "${V6_SERVICES[@]}"; do
        if "${SUDO[@]}" networksetup -setv6off "$s" >/dev/null 2>&1; then
            say "已关闭「${s}」的 IPv6（防绕过 Clash 泄露与超时卡顿）"
        elif "${SUDO[@]}" networksetup -setv6linklocal "$s" >/dev/null 2>&1; then
            say "已将「${s}」的 IPv6 设为仅本地链接（防公网 IPv6 绕过 Clash）"
        else
            say "没关掉「${s}」的 IPv6，请手动运行：sudo networksetup -setv6off '${s}'" "$YELLOW"
        fi
    done
}
set_dual_exit_network() {
    local def_svc clash_svc s
    local -a order=()
    def_svc=$(service_of "$DEFAULT_IF"); clash_svc=$(service_of "$CLASH_IF")
    if [[ -z $def_svc || -z $clash_svc ]]; then
        say "没找到「${DEFAULT_IF}」或「${CLASH_IF}」对应的网络服务，双出口的网络设置要手动做：在「系统设置 → 网络」的服务顺序里把默认出口排第一、Clash 出口排最后。" "$YELLOW"
        return 0
    fi
    order=("$def_svc")
    while IFS= read -r s; do
        s=${s#\*}
        [[ -z $s || $s == "$def_svc" || $s == "$clash_svc" ]] || order+=("$s")
    done < <(networksetup -listallnetworkservices 2>/dev/null | tail -n +2)
    order+=("$clash_svc")
    if "${SUDO[@]}" networksetup -ordernetworkservices "${order[@]}"; then
        say "双出口：网络服务顺序改为 $(join_by ' > ' "${order[@]}")"
    else
        say "没改成网络服务顺序，请在「系统设置 → 网络 → 设定服务顺序」里把「${def_svc}」排第一、「${clash_svc}」排最后" "$YELLOW"
    fi
}

main() {
    local i k dual_text=否
    local -a names=()
    if (( EUID == 0 )) && [[ -z $CLASH_DIR ]]; then
        die '请用普通用户运行，不要加 sudo：配置在你自己的用户目录里，需要管理员的步骤脚本会自己调用 sudo。'
    fi
    [[ -f $VERGE_DIR/profiles.yaml ]] || die "找不到 Clash Verge 的配置目录 ${VERGE_DIR}。请先安装 Clash Verge Rev 并至少打开一次。"
    if (( VERIFY )); then verify; exit $?; fi
    if (( UPDATE_NODES )); then update_nodes; exit $?; fi

    say '=== Clash Verge 分流配置：安全连接 AI、合理分流、安全连接代理 ===' "$CYAN"
    (( DRY_RUN )) && say '（演练模式：只生成并检查配置，不改任何东西）' "$YELLOW"

    # 1–2. 选订阅与筛 AI 节点
    select_subscriptions_and_ai

    # 3. 时区
    if [[ -z $TIMEZONE ]]; then
        say ''
        say "时区要和 AI 节点所在地一致（网站会看到系统时区；现在是 $(current_timezone)）："
        for i in "${!TZ_IDS[@]}"; do say "  $(( i + 1 )). ${TZ_LABELS[i]}"; done
        ask_index '选哪个？' "${#TZ_IDS[@]}" 1; TIMEZONE=${TZ_IDS[REPLY_VAL]}
    fi
    if [[ $TIMEZONE != skip && ( $TIMEZONE == *..* || ! -f /usr/share/zoneinfo/$TIMEZONE ) ]]; then
        die "没有这个时区：${TIMEZONE}（用 sudo systemsetup -listtimezones 查，或填 skip）"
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
        list_nics
        if [[ -z $DEFAULT_IF || -z $CLASH_IF ]]; then
            (( ${#NIC_DEV[@]} >= 2 )) || die "双出口需要两块物理网卡，这台电脑只找到 ${#NIC_DEV[@]} 块。"
            say '物理网卡：'
            for i in "${!NIC_DEV[@]}"; do
                if [[ ${NIC_PORT[i]} == Wi-Fi* ]]; then kind=无线; (( def_wifi )) || def_wifi=$(( i + 1 ))
                else kind=有线; (( def_wired )) || def_wired=$(( i + 1 )); fi
                say "  $(( i + 1 )). ${NIC_DEV[i]}（${NIC_PORT[i]}，${kind}，$(nic_status "${NIC_DEV[i]}")）"
            done
            (( def_wired )) || def_wired=1; (( def_wifi )) || def_wifi=2
            (( def_wifi != def_wired )) || def_wifi=$(( def_wired == 1 ? 2 : 1 ))
            if [[ $DUAL_EXIT == all ]]; then def_role='关 TUN 时一切走它' clash_role='开 TUN 时一切走它'
            else def_role='直连流量和关 TUN 时都走它' clash_role='代理流量（所有节点）走它'; fi
            [[ -n $DEFAULT_IF ]] || { ask_index "哪块网卡做「默认出口」（${def_role}）？" "${#NIC_DEV[@]}" "$def_wired"; DEFAULT_IF=${NIC_DEV[REPLY_VAL]}; }
            [[ -n $CLASH_IF ]] || { ask_index "哪块网卡做「Clash 出口」（${clash_role}）？" "${#NIC_DEV[@]}" "$def_wifi"; CLASH_IF=${NIC_DEV[REPLY_VAL]}; }
        fi
        ifconfig "$DEFAULT_IF" >/dev/null 2>&1 && ifconfig "$CLASH_IF" >/dev/null 2>&1 || die "找不到网卡「${DEFAULT_IF}」或「${CLASH_IF}」。"
        [[ $DEFAULT_IF != "$CLASH_IF" ]] || die '默认出口和 Clash 出口不能是同一块网卡。'
        if [[ $DUAL_EXIT == all ]]; then lan_if=$CLASH_IF; else lan_if=$DEFAULT_IF; fi
        if [[ -z $LAN_DNS ]]; then
            found=$(detect_dns "$lan_if")
            if [[ -n $found ]]; then ask "局域网域名用的 DNS（从「${lan_if}」读到的，回车确认）" "$found"
            else ask "没读到「${lan_if}」的 DNS。运行 ipconfig getpacket ${lan_if}，把 domain_name_server 那一项填在这里" ''; fi
            LAN_DNS=$REPLY_VAL
        fi
        local re_ip='^([0-9]{1,3}\.){3}[0-9]{1,3}$'
        [[ $LAN_DNS =~ $re_ip ]] || die "局域网 DNS「${LAN_DNS}」不是 IPv4 地址。"
    fi

    # 系统设置里哪些要改：和现在一样的不动，一样都不用改就不要管理员密码
    local need_tz=0 need_ntp=0 need_v6=0 cur_ntp
    cur_ntp=$(current_ntp)
    collect_ipv6_services
    if (( ! SKIP_SYSTEM )); then
        [[ $TIMEZONE != skip ]] && { [[ $(current_timezone) != "$TIMEZONE" ]] || auto_timezone_on; } && need_tz=1
        [[ $cur_ntp != "$NTP_SERVER" ]] && need_ntp=1
        (( ${#V6_SERVICES[@]} )) && need_v6=1
    fi

    # 汇总
    for i in "${CHOSEN[@]}"; do names+=("${SUB_NAME[i]}"); done
    say ''
    say '=== 将要做的事 ===' "$CYAN"
    say "  订阅：$(join_by '、' "${names[@]}")"
    [[ $DUAL_EXIT == all ]] && dual_text="all（开 TUN 时一切走 ${CLASH_IF}，关 TUN 走 ${DEFAULT_IF}；局域网 DNS ${LAN_DNS}）"
    [[ $DUAL_EXIT == split ]] && dual_text="split（直连走 ${DEFAULT_IF}，代理走 ${CLASH_IF}；局域网 DNS ${LAN_DNS}）"
    say "  时区：${TIMEZONE}；广告拦截默认：${ADBLOCK}；双出口：$dual_text"
    if (( SKIP_SYSTEM )); then say '  系统设置：按 --skip-system 不动'
    else
        local -a sys_text=()
        (( need_tz )) && sys_text+=("时区（现在 $(current_timezone)$(auto_timezone_on && echo '，开着自动设置时区')）")
        (( need_ntp )) && sys_text+=("对时服务器（现在 ${cur_ntp:-没设}，改成 ${NTP_SERVER}）")
        (( need_v6 )) && sys_text+=("关闭物理网卡 IPv6（$(join_by '、' "${V6_SERVICES[@]}")）")
        [[ $DUAL_EXIT != no ]] && sys_text+=('双出口网络服务顺序')
        if (( ${#sys_text[@]} )); then say "  系统设置要改：$(join_by '、' "${sys_text[@]}")"; else say '  系统设置：时区、对时和 IPv6 都已经是要的设置，不用改'; fi
    fi
    if (( ! DRY_RUN && ! YES )); then
        say '  执行时需要先退出 Clash Verge；退出期间 TUN 会断开，所有流量（包括 AI）都会直连。' "$YELLOW"
        ask_choice '确认开始？y / n' y yes no
        [[ $REPLY_VAL == yes ]] || { say '已取消，什么都没改。'; exit 0; }
    fi

    # 生成两份配置并用内核检查（--dry-run 在此结束退出）
    APP=$(find_app)
    build_and_validate_profiles

    # 退出 Clash Verge 前先确认 config.yaml 格式与管理员权限，免得输密码或报错时一直断着代理
    if grep -Eq '^tun:[[:space:]]*[{][[:space:]]*[^}[:space:]]' "$VERGE_DIR/config.yaml" 2>/dev/null; then
        die 'config.yaml 里的 tun 是单行写法，脚本没法安全修改：先在 Clash Verge 的 TUN 设置里改一项再改回来（让它重新保存），然后重新运行。什么都没改。'
    fi
    SUDO=()
    if (( need_tz || need_ntp || need_v6 )) || [[ $DUAL_EXIT != no && $SKIP_SYSTEM == 0 ]]; then
        if (( EUID != 0 )); then
            say '改时区、对时、关闭物理网卡 IPv6（或双出口网络顺序）需要管理员权限，下面可能要你输入开机密码。'
            sudo -v || die '没拿到管理员权限，什么都没改。只想改 Clash 就加 --skip-system。'
            SUDO=(sudo)
        fi
    fi

    # 趁 Clash Verge 还开着预放规则集，然后退出（或等待退出）Clash Verge
    download_missing_rulesets
    wait_or_quit_clash

    # 备份
    local backup; backup="$VERGE_DIR/setup-backup-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$backup/profiles" || die "建不了备份目录 ${backup}，什么都没改。"
    for k in config.yaml verge.yaml profiles.yaml; do
        [[ -f $VERGE_DIR/$k ]] && { cp -p "$VERGE_DIR/$k" "$backup/" || die "备份 $k 失败，什么都没改。"; }
    done
    [[ -f $VERGE_DIR/profiles/Merge.yaml ]] && { cp -p "$VERGE_DIR/profiles/Merge.yaml" "$backup/profiles/" || die '备份 Merge.yaml 失败，什么都没改。'; }
    {
        echo "# 时区"; current_timezone
        echo "# 根据位置自动设置时区（1 = 开）"; defaults read /Library/Preferences/com.apple.timezone.auto Active 2>/dev/null
        echo "# /etc/ntp.conf"; cat /etc/ntp.conf 2>/dev/null
        echo "# 网络服务顺序"; networksetup -listnetworkserviceorder 2>/dev/null
        for k in "${PHYS_SERVICES[@]}"; do
            echo "# 网络服务「${k}」"; networksetup -getinfo "$k" 2>/dev/null
        done
        echo "# 网卡地址"; ifconfig 2>/dev/null
        echo "# 路由"; netstat -rn 2>/dev/null
    } > "$backup/system-state.txt" 2>&1
    say "已备份到 $backup" "$GREEN"

    # 系统设置
    if (( SKIP_SYSTEM )); then
        say '按 --skip-system 跳过时区、对时和网络设置' "$YELLOW"
    else
        if (( need_tz )); then set_timezone; elif [[ $TIMEZONE != skip ]]; then say "时区已经是 $TIMEZONE"; fi
        if (( need_ntp )); then set_ntp; else say "对时服务器已经是 $NTP_SERVER"; fi
        disable_ipv6_services
        if [[ $DUAL_EXIT != no ]]; then set_dual_exit_network; fi
    fi

    # Clash Verge 基础设置：config.yaml（macOS 上用 mixed 栈）
    load_lines "$VERGE_DIR/config.yaml"
    set_top_key mode rule
    set_top_key ipv6 false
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
    if ifconfig 2>/dev/null | grep -q 'inet 198\.18\.0\.1 '; then say '  3. 确认首页的「虚拟网卡模式」（TUN）开着（现在是开的）。'
    else say '  3. 回首页打开「虚拟网卡模式」（TUN；第一次会要求安装服务）。'; fi
    say '     不使用代理时，在「订阅」页点一下「安全直连」（保持「规则」模式与 TUN 开启，勿切首页的「直连」模式），即可直连上网并封死 AI / KYC / Google 防泄露。'
    say '     日后在 Clash Verge 更新了机场订阅时，运行  bash setup-clash-ai-macos.sh --update-nodes  即可同步新节点。'
    say '  然后运行  bash setup-clash-ai-macos.sh --verify  检查。'
    say '  浏览器也要关掉 HTTP/3（chrome://flags/#enable-quic → Disabled）和安全 DNS，并在「系统设置 → 隐私与安全性 → 定位服务」关掉浏览器的定位权限。' "$YELLOW"
    say "  恢复原样：退出 Clash Verge，把 $backup 里的文件拷回 ${VERGE_DIR}（原来的时区、对时、IPv6 和网络服务顺序记在同目录的 system-state.txt 里；恢复 IPv6 用 sudo networksetup -setv6automatic '网络服务名'）。"
    return 0
}

main
