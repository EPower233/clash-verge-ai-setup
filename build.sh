#!/usr/bin/env bash
# build.sh —— 从 src/ 单一信源组装根目录下的 5 个独立单文件产物，并校验同步状态、编码、换行符与语法。
#
# 用法：
#   bash build.sh          重新生成根目录下的 5 个单文件产物并运行自检
#   bash build.sh --check  只检查（不改工作区）：验证根目录产物与 src/ 完全一致、编码/LF 合规、Bash 语法与 macOS Bash 3.2 兼容

if [ -z "${BASH_VERSION:-}" ]; then echo "请用 bash 运行：bash $0" >&2; exit 1; fi
shopt -u patsub_replacement 2>/dev/null || true
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "$0")" && pwd)
CHECK_ONLY=0
if [[ ${1:-} == --check ]]; then
    CHECK_ONLY=1
elif [[ -n ${1:-} ]]; then
    echo "用法：bash $0 [--check]" >&2
    exit 2
fi

read_clean() {
    local _raw=''
    IFS= read -r -d '' _raw < "$2" || true
    _raw=${_raw#$'\xef\xbb\xbf'}
    _raw=${_raw//$'\r'/}
    _raw=${_raw%$'\n'}
    printf -v "$1" '%s' "$_raw"
}

replace_tok() {
    local s=$1 k=$2 v=$3 out=''
    while [[ $s == *"$k"* ]]; do
        out="${out}${s%%"$k"*}${v}"
        s=${s#*"$k"}
    done
    REPLY_STR="${out}${s}"
}

build_all() {
    local out_dir=$1
    local ai_core ai_exclude fake_ip_filter sniffer combined_tmpl safe_tmpl
    read_clean ai_core "$ROOT_DIR/src/yaml/ai-core.yaml"
    read_clean ai_exclude "$ROOT_DIR/src/yaml/ai-exclude.yaml"
    read_clean fake_ip_filter "$ROOT_DIR/src/yaml/fake-ip-filter.yaml"
    read_clean sniffer "$ROOT_DIR/src/yaml/sniffer.yaml"
    read_clean combined_tmpl "$ROOT_DIR/src/yaml/combined.tmpl.yaml"
    read_clean safe_tmpl "$ROOT_DIR/src/yaml/safe-direct.tmpl.yaml"

    # 1. 生成 Combined-Profile.template.yaml（手动配置模板）
    local manual_comb_hdr manual_comb_prov comb_manual
    IFS= read -r -d '' manual_comb_hdr <<'EOF' || true
# 组合配置模板：订阅只当节点来源；三层 DNS / AI / 其他 各选各的节点。
# 端口和 TUN 由 Clash Verge 的基础设置提供，这里不写。尖括号 <…> 是要替换的地方。
# 注意：Clash Verge Rev 2.5.10+ 的服务模式运行在隔离沙盒目录中，拦截本地 type: file 路径；推荐直接用脚本自动内联节点（type: inline），或在此处将订阅的 proxies 粘贴到 payload 下。
EOF
    manual_comb_hdr=${manual_comb_hdr%$'\n'}

    IFS= read -r -d '' manual_comb_prov <<'EOF' || true
# 每个订阅一段：名字自己起（会成为节点名前缀），把订阅文件 proxies: 下面的节点列表缩进后粘贴到 payload: 下。
# 只有一个订阅就删掉「订阅B」这段，并把下面所有 use 里的「订阅B」去掉；订阅更多就照样往下加。
proxy-providers:
  订阅A:
    type: inline
    exclude-filter: '剩余|到期|套餐|官网|客服|邮箱|重置|过期|支持AI|Traffic|Expire|Reset'
    exclude-type: 'direct'
    override:
      additional-prefix: '[订阅A] '
    payload:
      # - { name: 示例节点, type: ss, server: 1.2.3.4, port: 8388, cipher: aes-256-gcm, password: xxx }
  订阅B:
    type: inline
    exclude-filter: '剩余|到期|套餐|官网|客服|邮箱|重置|过期|支持AI|Traffic|Expire|Reset'
    exclude-type: 'direct'
    override:
      additional-prefix: '[订阅B] '
    payload:
      # - { name: 示例节点, type: ss, server: 1.2.3.4, port: 8388, cipher: aes-256-gcm, password: xxx }
EOF

    replace_tok "$combined_tmpl" '{{BUILD_COMBINED_HEADER}}' "$manual_comb_hdr"; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{BUILD_COMBINED_PROVIDERS}}' "$manual_comb_prov"; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{USE}}' '[订阅A, 订阅B]'; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{AI_FILTER}}' "'新加坡|狮城|台湾|日本|韩国|美国|加拿大|英国|德国|法国|荷兰|澳大利亚|Singapore|Taiwan|Japan|Korea|United States|USA|Canada|United Kingdom|Germany|France|Netherlands|Australia'"; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{AI_EXCLUDE}}' "'香港|澳门|中国|俄罗斯|伊朗|朝鲜|Hong Kong|HongKong|Macau|China|Russia'"; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{AD_PROXIES}}' '[PASS, REJECT]'; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{SPLIT_GROUP}}' ''; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{SHARED_AI_CORE}}' "$ai_core"; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{SHARED_AI_EXCLUDE}}' "$ai_exclude"; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{DIRECT_TARGET}}' 'DIRECT'; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{SHARED_FAKE_IP_FILTER}}' "$fake_ip_filter"; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{PROXY_DNS}}' "['https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query']"; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{DIRECT_DNS}}' "['https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query']"; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{PRIVATE_DNS}}' "'system', 'https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query'"; comb_manual=$REPLY_STR
    replace_tok "$comb_manual" '{{SHARED_SNIFFER}}' "$sniffer"; comb_manual=$REPLY_STR
    printf '%s\n' "$comb_manual" > "$out_dir/Combined-Profile.template.yaml"

    # 2. 生成 Safe-Direct.template.yaml（手动配置模板）
    local manual_safe_hdr safe_manual
    IFS= read -r -d '' manual_safe_hdr <<'EOF' || true
# 安全直连模板：不使用代理节点（例如离开校园网、热点关闭或不想耗代理流量时用），必须保持「规则」模式并开着 TUN。
# 高风控项（AI 本体、Claude Persona 等海外 KYC、Google 全系、Copilot 接口）在 DNS 与连接两层直接 REJECT，防止真实 IP 与账号 Cookie 泄露；
# 普通必应搜索（cn.bing.com）以及 Cloudflare Turnstile / Apple ID / Stripe 等通用基础设施正常放行直连，不影响日常使用。
# 注意：不要切到 Clash Verge 首页的「直连（Direct）」模式——Mihomo 的 Direct 模式会跳过所有规则，拦不住任何请求。
EOF
    manual_safe_hdr=${manual_safe_hdr%$'\n'}

    replace_tok "$safe_tmpl" '{{BUILD_SAFE_HEADER}}' "$manual_safe_hdr"; safe_manual=$REPLY_STR
    replace_tok "$safe_manual" '{{SAFE_PROXIES}}' ''; safe_manual=$REPLY_STR
    replace_tok "$safe_manual" '{{SAFE_GROUP}}' ''; safe_manual=$REPLY_STR
    replace_tok "$safe_manual" '{{AD_PROXIES}}' '[PASS, REJECT]'; safe_manual=$REPLY_STR
    replace_tok "$safe_manual" '{{SAFE_TARGET}}' 'DIRECT'; safe_manual=$REPLY_STR
    replace_tok "$safe_manual" '{{SHARED_AI_CORE}}' "$ai_core"; safe_manual=$REPLY_STR
    replace_tok "$safe_manual" '{{SHARED_AI_EXCLUDE}}' "$ai_exclude"; safe_manual=$REPLY_STR
    replace_tok "$safe_manual" '{{SAFE_RULE_PROXY}}' ''; safe_manual=$REPLY_STR
    replace_tok "$safe_manual" '{{SHARED_FAKE_IP_FILTER}}' "$fake_ip_filter"; safe_manual=$REPLY_STR
    replace_tok "$safe_manual" '{{SAFE_DNS}}' "['https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query']"; safe_manual=$REPLY_STR
    replace_tok "$safe_manual" '{{SAFE_PRIVATE_DNS}}' "'system', 'https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query'"; safe_manual=$REPLY_STR
    replace_tok "$safe_manual" '{{SHARED_SNIFFER}}' "$sniffer"; safe_manual=$REPLY_STR
    printf '%s\n' "$safe_manual" > "$out_dir/Safe-Direct.template.yaml"

    # 准备脚本内嵌的组合模板与安全直连模板函数
    make_script_templates() {
        local gen_name=$1 hdr s_hdr
        hdr="# 组合配置（由 ${gen_name} 生成）：订阅只当节点来源；三层 DNS / AI / 其他 各选各的节点。"$'\n'"# 端口和 TUN 由 Clash Verge 的基础设置提供，这里不写。"
        replace_tok "$combined_tmpl" '{{BUILD_COMBINED_HEADER}}' "$hdr"; SCRIPT_COMB=$REPLY_STR
        replace_tok "$SCRIPT_COMB" '{{BUILD_COMBINED_PROVIDERS}}' $'{{SPLIT_PROXIES}}proxy-providers:\n{{PROVIDERS}}'; SCRIPT_COMB=$REPLY_STR

        s_hdr="# 安全直连（由 ${gen_name} 生成）：不使用代理节点（例如离开校园网、热点关闭或不想耗代理流量时用），必须保持「规则」模式并开着 TUN。"$'\n'"# 高风控服务（AI 本体、海外 KYC、Google 全系、Copilot 接口）在 DNS 与连接两层直接 REJECT；普通必应搜索与验证码/Apple ID 正常直连。"$'\n'"# 注意：不要切到 Clash Verge 首页的「直连（Direct）」模式——Mihomo 的 Direct 模式会跳过所有规则，拦不住任何请求。"
        replace_tok "$safe_tmpl" '{{BUILD_SAFE_HEADER}}' "$s_hdr"; SCRIPT_SAFE=$REPLY_STR
    }

    # 3. 生成 Setup-ClashAI.ps1（必须带 UTF-8 BOM 以兼容 Windows PowerShell 5.1）
    local ps1_src ps1_block ps1_out
    read_clean ps1_src "$ROOT_DIR/src/ps1/Setup-ClashAI.src.ps1"
    make_script_templates 'Setup-ClashAI.ps1'
    printf -v ps1_block '%s' \
"# ───────────── 共享配置片段与模板（由 build.sh 从 src/yaml/ 单一信源注入） ─────────────
\$SharedRulesAndDns = @{
    AiCore = @'
${ai_core}
'@
    AiExclude = @'
${ai_exclude}
'@
    FakeIpFilter = @'
${fake_ip_filter}
'@
    Sniffer = @'
${sniffer}
'@
}

\$Template = @'
${SCRIPT_COMB}
'@

\$SafeTemplate = @'
${SCRIPT_SAFE}
'@"
    replace_tok "$ps1_src" '{{BUILD:PS1_TEMPLATES}}' "$ps1_block"; ps1_out=$REPLY_STR
    printf '\xef\xbb\xbf%s\n' "$ps1_out" > "$out_dir/Setup-ClashAI.ps1"

    # 4 & 5. 生成 setup-clash-ai.sh（Linux）与 setup-clash-ai-macos.sh（macOS）
    local sh_common linux_head linux_os macos_head macos_os sh_block common_rendered
    read_clean sh_common "$ROOT_DIR/src/sh/common.sh"
    read_clean linux_head "$ROOT_DIR/src/sh/linux-head.sh"
    read_clean linux_os "$ROOT_DIR/src/sh/linux-os.sh"
    read_clean macos_head "$ROOT_DIR/src/sh/macos-head.sh"
    read_clean macos_os "$ROOT_DIR/src/sh/macos-os.sh"

    build_sh_target() {
        local target_file=$1 head_str=$2 os_str=$3
        make_script_templates "$target_file"
        # 使用 read -r -d '' 读取 here-doc，兼容 macOS 自带 Bash 3.2（避免 $(cat <<'YAML' ...) 在含括号时触发旧解析器 bug）
        printf -v sh_block '%s' \
"# ───────────── 共享配置片段与模板（由 build.sh 从 src/yaml/ 单一信源注入） ─────────────
IFS= read -r -d '' SHARED_AI_CORE <<'YAML' || true
${ai_core}
YAML
SHARED_AI_CORE=\${SHARED_AI_CORE%\$'\\n'}

IFS= read -r -d '' SHARED_AI_EXCLUDE <<'YAML' || true
${ai_exclude}
YAML
SHARED_AI_EXCLUDE=\${SHARED_AI_EXCLUDE%\$'\\n'}

IFS= read -r -d '' SHARED_FAKE_IP_FILTER <<'YAML' || true
${fake_ip_filter}
YAML
SHARED_FAKE_IP_FILTER=\${SHARED_FAKE_IP_FILTER%\$'\\n'}

IFS= read -r -d '' SHARED_SNIFFER <<'YAML' || true
${sniffer}
YAML
SHARED_SNIFFER=\${SHARED_SNIFFER%\$'\\n'}

expand_shared() {
    replace_tok \"\$1\" '{{SHARED_AI_CORE}}' \"\$SHARED_AI_CORE\"
    replace_tok \"\$REPLY_STR\" '{{SHARED_AI_EXCLUDE}}' \"\$SHARED_AI_EXCLUDE\"
    replace_tok \"\$REPLY_STR\" '{{SHARED_FAKE_IP_FILTER}}' \"\$SHARED_FAKE_IP_FILTER\"
    replace_tok \"\$REPLY_STR\" '{{SHARED_SNIFFER}}' \"\$SHARED_SNIFFER\"
}

IFS= read -r -d '' TEMPLATE <<'YAML' || true
${SCRIPT_COMB}
YAML
TEMPLATE=\${TEMPLATE%\$'\\n'}

IFS= read -r -d '' SAFE_TEMPLATE <<'YAML' || true
${SCRIPT_SAFE}
YAML
SAFE_TEMPLATE=\${SAFE_TEMPLATE%\$'\\n'}"

        replace_tok "$sh_common" '{{BUILD:SH_TEMPLATES}}' "$sh_block"; common_rendered=$REPLY_STR
        printf '%s\n\n%s\n\n%s\n' "$head_str" "$common_rendered" "$os_str" > "$out_dir/$target_file"
        chmod +x "$out_dir/$target_file"
    }

    build_sh_target 'setup-clash-ai.sh' "$linux_head" "$linux_os"
    build_sh_target 'setup-clash-ai-macos.sh' "$macos_head" "$macos_os"
}

check_hex_bom() {
    local b=''
    b=$(od -An -tx1 -N3 "$1" | tr -d ' \n')
    [[ $b == efbbbf ]]
}

run_validations() {
    local target_dir=$1 fail=0 f

    # 1. BOM 与 LF 换行符检查
    if ! check_hex_bom "$target_dir/Setup-ClashAI.ps1"; then
        echo "[失败] Setup-ClashAI.ps1 缺少 UTF-8 BOM（Windows PowerShell 5.1 需要 BOM）" >&2
        fail=1
    fi
    if LC_ALL=C grep -q $'\r' "$target_dir/Setup-ClashAI.ps1"; then
        echo "[失败] Setup-ClashAI.ps1 含有 CRLF (\\r)" >&2
        fail=1
    fi

    local -a no_bom_files=(
        "$target_dir/Combined-Profile.template.yaml"
        "$target_dir/Safe-Direct.template.yaml"
        "$target_dir/setup-clash-ai.sh"
        "$target_dir/setup-clash-ai-macos.sh"
        "$ROOT_DIR/build.sh"
        "$ROOT_DIR/README.md"
    )
    for f in "$ROOT_DIR"/src/yaml/*.yaml "$ROOT_DIR"/src/sh/*.sh "$ROOT_DIR"/src/ps1/*.ps1; do
        [[ -f $f ]] && no_bom_files+=("$f")
    done
    if [[ -d $ROOT_DIR/.github ]]; then
        for f in "$ROOT_DIR"/.github/workflows/*.yml "$ROOT_DIR"/.github/workflows/*.yaml; do
            [[ -f $f ]] && no_bom_files+=("$f")
        done
    fi

    for f in "${no_bom_files[@]}"; do
        if check_hex_bom "$f"; then
            echo "[失败] ${f#"$ROOT_DIR/"} 不应包含 UTF-8 BOM" >&2
            fail=1
        fi
        if LC_ALL=C grep -q $'\r' "$f"; then
            echo "[失败] ${f#"$ROOT_DIR/"} 含有 CRLF (\\r)，必须使用 LF" >&2
            fail=1
        fi
    done

    # 2. Bash 语法检查
    for f in "$ROOT_DIR/build.sh" "$target_dir/setup-clash-ai.sh" "$target_dir/setup-clash-ai-macos.sh"; do
        if ! bash -n "$f"; then
            echo "[失败] bash -n 语法检查未通过：$f" >&2
            fail=1
        fi
    done

    # 3. macOS Bash 3.2 兼容性扫描（剥离 YAML here-doc 后扫描禁止出现的 Bash 4+ 语法与 GNU 专属参数）
    local stripped
    stripped=$(awk '
        /^IFS= read -r -d \x27\x27 .* <<\x27YAML\x27/ { skip=1; next }
        skip && /^YAML$/ { skip=0; next }
        !skip { print NR ":" $0 }
    ' "$target_dir/setup-clash-ai-macos.sh")

    local -a bad_patterns=(
        'local -n|declare -n|typeset -n'
        'declare -A|local -A'
        '\b(mapfile|readarray)\b'
        '\$\{[A-Za-z_][A-Za-z0-9_]*,,'
        '\$\{[A-Za-z_][A-Za-z0-9_]*\^\^'
        '\|&|&>>'
        'stat -c'
    )
    local pat hits
    for pat in "${bad_patterns[@]}"; do
        hits=$(printf '%s\n' "$stripped" | grep -E "$pat" || true)
        if [[ -n $hits ]]; then
            echo "[失败] setup-clash-ai-macos.sh 检测到不兼容 macOS Bash 3.2 / BSD 的写法 ($pat)：" >&2
            echo "$hits" >&2
            fail=1
        fi
    done

    return "$fail"
}

if (( CHECK_ONLY )); then
    tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/clash-ai-build-check.XXXXXX")
    trap 'rm -rf "$tmp_dir"' EXIT
    build_all "$tmp_dir"
    drift=0
    for artifact in Combined-Profile.template.yaml Safe-Direct.template.yaml Setup-ClashAI.ps1 setup-clash-ai.sh setup-clash-ai-macos.sh; do
        if [[ ! -f $ROOT_DIR/$artifact ]]; then
            echo "[失败] 缺少根目录产物：$artifact（请运行 bash build.sh）" >&2
            drift=1
        elif ! cmp -s "$tmp_dir/$artifact" "$ROOT_DIR/$artifact"; then
            echo "[失败] $artifact 与 src/ 源码不一致（请运行 bash build.sh 同步）：" >&2
            diff -u "$ROOT_DIR/$artifact" "$tmp_dir/$artifact" | head -n 40 >&2 || true
            drift=1
        fi
    done
    run_validations "$tmp_dir" || drift=1
    (( drift == 0 )) || exit 1
    echo "[通过] 所有单文件产物与 src/ 完全同步，编码（BOM/LF）、Bash 语法及 macOS Bash 3.2 兼容性检查全部通过。"
else
    build_all "$ROOT_DIR"
    run_validations "$ROOT_DIR"
    echo "[完成] 已从 src/ 更新全部 5 个单文件产物并通过编码与语法自检。"
fi
