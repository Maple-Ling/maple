#!/bin/bash
# ============================================================
#  无界刷流优化工具箱 v3.1  (1wujie.sh)
#  PT · VLESS · qBittorrent · Vertex
#  兼容: Debian / Alpine Linux | amd64 / arm64
# ============================================================
set -u
set -o pipefail

# ---- 临时文件统一清理，Ctrl-C 也不残留 ----
cleanup_tmp() {
    rm -f -- /tmp/qb_cookie.txt /tmp/wujie_update.sh 2>/dev/null || true
    rm -f -- /tmp/.wj_bench_* /tmp/.wj_pw_* /tmp/.wj_pr_* /tmp/.wj_up_* 2>/dev/null || true
}
trap cleanup_tmp EXIT INT TERM

# ============================================================
#  环境检测 & 初始化系统抽象层
# ============================================================
detect_env() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        OS_NAME="${ID:-unknown}"
    else
        OS_NAME="unknown"
    fi
    case "$OS_NAME" in
        debian|ubuntu)    OS_TYPE="debian" ;;
        alpine)           OS_TYPE="alpine" ;;
        *)                OS_TYPE="unknown" ;;
    esac
    ARCH_RAW=$(uname -m)
    case "$ARCH_RAW" in
        x86_64|amd64)     ARCH="amd64" ;;
        aarch64|arm64)    ARCH="arm64" ;;
        *)                ARCH="$ARCH_RAW" ;;
    esac
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        INIT="systemd"
    elif command -v rc-service >/dev/null 2>&1; then
        INIT="openrc"
    else
        INIT="unknown"
    fi
    if command -v ss >/dev/null 2>&1; then
        NET_TOOL="ss"
    elif command -v netstat >/dev/null 2>&1; then
        NET_TOOL="netstat"
    else
        NET_TOOL="none"
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        case "$OS_TYPE" in
            debian) apt-get install -y python3 2>/dev/null || true ;;
            alpine) apk add --no-cache python3 2>/dev/null || true ;;
        esac
    fi
    if [ "$INIT" = "unknown" ]; then
        echo "警告: 未检测到 systemd / openrc，服务启停与开机自启功能将不可用" >&2
    fi
}
detect_env

# ============================================================
#  服务管理抽象 (systemd / openrc)
# ============================================================
svc_stop()      { case "$INIT" in systemd) systemctl stop "$1" 2>/dev/null ;; openrc) rc-service "$1" stop 2>/dev/null ;; esac; }
svc_start()     { case "$INIT" in systemd) systemctl start "$1" ;; openrc) rc-service "$1" start ;; esac; }
svc_enable()    { case "$INIT" in systemd) systemctl enable "$1" 2>/dev/null ;; openrc) rc-update add "$1" default 2>/dev/null ;; esac; }
svc_disable()   { case "$INIT" in systemd) systemctl disable "$1" 2>/dev/null ;; openrc) rc-update delete "$1" default 2>/dev/null ;; esac; }
svc_is_active() { case "$INIT" in systemd) systemctl is-active --quiet "$1" ;; openrc) rc-service "$1" status >/dev/null 2>&1 ;; esac; }
svc_reload()    { case "$INIT" in systemd) systemctl daemon-reload 2>/dev/null ;; esac; }
svc_journal()   { case "$INIT" in systemd) journalctl -u "$1" --no-pager -n 20 2>/dev/null ;; esac; }
svc_path()      { case "$INIT" in systemd) echo "/etc/systemd/system/${1}.service" ;; openrc) echo "/etc/init.d/$1" ;; esac; }

check_port() {
    local port="$1"
    case "$NET_TOOL" in
        ss)      ss -tuln 2>/dev/null | grep -q ":${port} " ;;
        netstat) netstat -tuln 2>/dev/null | grep -q ":${port} " ;;
        *)       return 1 ;;
    esac
}

CONNTRACK_PARAM=""
CONNTRACK_CHECKED=""
detect_conntrack() {
    # 只探测一次；先尝试加载模块，再直接读 /proc（比 sysctl -a 快且可靠）
    if [ -z "$CONNTRACK_CHECKED" ]; then
        if command -v modprobe >/dev/null 2>&1; then
            modprobe nf_conntrack >/dev/null 2>&1 || true
        fi
        if [ -r /proc/sys/net/netfilter/nf_conntrack_max ]; then
            CONNTRACK_PARAM="net.netfilter.nf_conntrack_max"
        else
            CONNTRACK_PARAM=""
        fi
        CONNTRACK_CHECKED="1"
    fi
    [ -n "$CONNTRACK_PARAM" ] && echo "$CONNTRACK_PARAM"
    return 0
}

# ============================================================
#  qBittorrent 全局配置 — 凭据从 .wujie_qb_creds 动态读取
# ============================================================
CREDS_FILE="/root/.wujie_qb_creds"

QB_URL="http://127.0.0.1:8080"
QB_USER="admin"
QB_PASS=""
COOKIE="/tmp/qb_cookie.txt"

QB_PATH="/pt"
QB_BIN="$QB_PATH/qbittorrent-nox"
QB_CONF="/pt/qBittorrent/config/qBittorrent.conf"
QB_SERVICE=$(svc_path "qbittorrent-nox")

CONFIG_FILE="/etc/sysctl.d/99-auto-opt.conf"

if [ -f "$CREDS_FILE" ]; then
    . "$CREDS_FILE"
    QB_USER="${QB_USER:-admin}"
    QB_PASS="${QB_PASS:-}"
    QB_URL="${QB_URL:-http://127.0.0.1:8080}"
fi

save_qb_creds() {
    local u="$1" p="$2" u_url="$3"
    cat > "$CREDS_FILE" <<CREDS
QB_USER="${u}"
QB_PASS="${p}"
QB_URL="${u_url}"
CREDS
    chmod 600 "$CREDS_FILE"
    ok "凭据已保存至 $CREDS_FILE"
}

# ============================================================
#  +----  UI 引擎 v3 -- 炫酷 | 居中 | 响应式自适应宽度  ----+
# ============================================================
R='\033[31m'; G='\033[32m'; Y='\033[33m'; B='\033[34m'; C='\033[36m'; M='\033[35m'; W='\033[37m'; K='\033[0m'
RB='\033[41m'; GB='\033[42m'; YB='\033[43m'; BB='\033[44m'; CB='\033[46m'; MB='\033[45m'; WB='\033[47m'
BR='\033[1;31m'; BG='\033[1;32m'; BY='\033[1;33m'; BBM='\033[1;34m'; BC='\033[1;36m'; BM='\033[1;35m'; BW='\033[1;37m'
DIM='\033[2m'; ND='\033[0m'

get_w() {
    local w
    w=$(tput cols 2>/dev/null)
    [ -z "$w" ] && w="${COLUMNS:-80}"
    [ "$w" -lt 40 ] 2>/dev/null && w=40
    echo "$w"
}

get_vis_len() {
    [ -z "${1:-}" ] && { echo 0; return; }
    local s
    # 先剥 ANSI 颜色码，再按 UTF-8 计算终端显示宽度
    # 规则: CJK(3字节) 与 emoji(4字节) 记 2 列；块元素/制表符(U+2500-25FF)
    #       在等宽字体下实际只占 1 列，故按 1 列算，否则边框会歪
    s=$(printf '%b' "$1" | sed 's/\x1b\[[0-9;]*m//g')
    printf '%s' "$s" | LC_ALL=C awk '
        {
            s = $0
            t = s; gsub(/[\200-\277]/, "", t); c = length(t)
            w = 0
            u = s; while (match(u, /[\344-\351][\200-\277][\200-\277]/)) { w++; u = substr(u, RSTART + 3) }
            u = s; while (match(u, /[\360-\364][\200-\277][\200-\277][\200-\277]/)) { w++; u = substr(u, RSTART + 4) }
            print c + w
        }'
}

panel() {
    local color="${1:-$C}"
    local w line_w pad line
    w=$(get_w)
    line_w=$(( w < 56 ? w - 2 : w * 8 / 10 ))
    pad=$(( (w - line_w) / 2 ))
    line=$(printf "%*s" "$line_w" "" | tr ' ' '-')
    printf "%${pad}s" ""
    echo -e "${color}${line}${K}"
}

sysinfo_bar() {
    local cpu mem mem_gb os ver info_str w len pad
    cpu=$(nproc 2>/dev/null || echo "?")
    mem=$(free -m 2>/dev/null | awk '/Mem:/ {print $2}')
    [ -z "$mem" ] && mem=0
    mem_gb=$((mem / 1024))
    [ "$mem_gb" -lt 1 ] 2>/dev/null && mem_gb="${mem}MB" || mem_gb="${mem_gb}GB"
    os=$(cat /etc/os-release 2>/dev/null | grep PRETTY_NAME | cut -d'"' -f2 | cut -d' ' -f1 || echo "Linux")
    ver=$(cat /etc/os-release 2>/dev/null | grep VERSION_ID | cut -d'"' -f2 || echo "")
    info_str="—— ${os} ${ver}  |  ${cpu}核  |  ${mem_gb} ——"
    w=$(get_w)
    len=$(get_vis_len "$info_str")
    pad=$(( (w - len) / 2 ))
    [ "$pad" -lt 0 ] && pad=0
    printf "%${pad}s" ""
    echo -e "${DIM}${info_str}${K}"
}

show_banner() {
    clear
    local w
    w=$(get_w)
    echo
    local logo=(
        "██╗    ██╗██╗   ██╗    ██╗██╗███████╗"
        "██║    ██║██║   ██║    ██║██║██╔════╝"
        "██║ █╗ ██║██║   ██║    ██║██║█████╗  "
        "██║███╗██║██║   ██║██   ██║██║██╔══╝  "
        "╚███╔███╔╝╚██████╔╝╚█████╔╝██║███████╗"
        " ╚══╝╚══╝  ╚═════╝  ╚════╝ ╚═╝╚══════╝"
    )
    local line len pad
    if [ "$w" -ge 50 ]; then
        for line in "${logo[@]}"; do
            len=$(get_vis_len "$line")
            pad=$(( (w - len) / 2 ))
            [ "$pad" -lt 0 ] && pad=0
            printf "%${pad}s" ""
            echo -e "${BM}${line}${K}"
        done
    fi
    echo
    local title_str="无界刷流优化工具箱 v3.1  |  PT · 代理 · 游戏 · qB"
    local t_len t_pad
    t_len=$(get_vis_len "$title_str")
    t_pad=$(( (w - t_len) / 2 ))
    [ "$t_pad" -lt 0 ] && t_pad=0
    printf "%${t_pad}s" ""
    echo -e "${BG}无界刷流优化工具箱 v3.1${K}  ${DIM}|  PT · 代理 · 游戏 · qB${K}"
    echo
    sysinfo_bar
    echo
}

show_submenu_banner() {
    clear
    local title="$1"
    local sub="WU JIE TOOLBOX v3.1"
    local color="${2:-$BC}"
    local w box_w pad_left sp top_bar t_len t_pad t_sp1 t_sp2 s_len s_pad s_sp1 s_sp2 bot_bar
    w=$(get_w)
    box_w=$(( w < 60 ? w - 4 : 60 ))
    pad_left=$(( (w - box_w) / 2 ))
    sp=$(printf "%${pad_left}s" "")
    echo
    top_bar=$(printf "%*s" $((box_w - 2)) "" | tr ' ' '-')
    echo -e "${sp}${color}┌${top_bar}┐${K}"
    t_len=$(get_vis_len "$title")
    t_pad=$(( (box_w - 2 - t_len) / 2 ))
    t_sp1=$(printf "%*s" "$t_pad" "")
    t_sp2=$(printf "%*s" $((box_w - 2 - t_len - t_pad)) "")
    echo -e "${sp}${color}│${t_sp1}${BR}${title}${color}${t_sp2}│${K}"
    s_len=$(get_vis_len "$sub")
    s_pad=$(( (box_w - 2 - s_len) / 2 ))
    s_sp1=$(printf "%*s" "$s_pad" "")
    s_sp2=$(printf "%*s" $((box_w - 2 - s_len - s_pad)) "")
    echo -e "${sp}${color}│${s_sp1}${DIM}${sub}${K}${color}${s_sp2}│${K}"
    bot_bar=$(printf "%*s" $((box_w - 2)) "" | tr ' ' '-')
    echo -e "${sp}${color}└${bot_bar}┘${K}"
    echo
    sysinfo_bar
    echo
}

mrow() {
    local num="$1" icon="$2" name="$3" desc="$4"
    local num_color="${5:-$W}" desc_color="${DIM}"
    local w container_w left_str left_len right_str right_len spaces_needed space_pad global_pad global_sp
    w=$(get_w)
    container_w=$(( w < 56 ? w - 4 : 56 ))
    left_str="[ ${num} ] ${icon}  ${name}"
    left_len=$(get_vis_len "${left_str}")
    right_str="${desc}"
    right_len=$(get_vis_len "$right_str")
    spaces_needed=$(( container_w - left_len - right_len ))
    [ "$spaces_needed" -lt 2 ] && spaces_needed=2
    space_pad=$(printf "%${spaces_needed}s" "")
    global_pad=$(( (w - container_w) / 2 ))
    [ "$global_pad" -lt 0 ] && global_pad=0
    global_sp=$(printf "%${global_pad}s" "")
    echo -e "${global_sp}${num_color}[ ${num} ]${K} ${icon} ${num_color}${name}${K}${space_pad}${desc_color}${desc}${K}"
    echo
}

mrow2() {
    local num="$1" icon="$2" name="$3" num_color="${4:-$W}"
    local w container_w global_pad global_sp
    w=$(get_w)
    container_w=$(( w < 56 ? w - 4 : 56 ))
    global_pad=$(( (w - container_w) / 2 ))
    [ "$global_pad" -lt 0 ] && global_pad=0
    global_sp=$(printf "%${global_pad}s" "")
    echo -e "${global_sp}${num_color}[ ${num} ]${K} ${icon} ${num_color}${name}${K}"
    echo
}

centered_read() {
    local text="$1" color="${2:-$BC}" varname="$3"
    local w prompt_str len pad
    w=$(get_w)
    prompt_str="▸ ${text}: "
    len=$(get_vis_len "$prompt_str")
    pad=$(( (w - len) / 2 ))
    [ "$pad" -lt 0 ] && pad=0
    printf "%${pad}s" ""
    echo -en "${color}${prompt_str}${K}"
    if ! read -r "$varname"; then
        printf -v "$varname" '%s' ""
    fi
}

msg_box() {
    local color="$1" prefix="$2" text="$3"
    local w str len pad
    w=$(get_w)
    str=" ${prefix}  ${text} "
    len=$(get_vis_len "$str")
    pad=$(( (w - len) / 2 ))
    [ "$pad" -lt 0 ] && pad=0
    printf "%${pad}s" ""
    echo -e "${color}${str}${K}"
}

ok()    { msg_box "$BG" " [OK] " "$1"; }
err()   { msg_box "$BR" " [!!] " "$1"; }
warn()  { msg_box "$BY" " [!!] " "$1"; }
info()  { msg_box "$BC" " [>]  " "$1"; }
step()  { msg_box "$DIM" "     " "$1"; }

print_title() { echo; msg_box "$BG" ">>>" "$1"; echo; }
print_line()  { echo; panel "$DIM"; echo; }
print_ok()    { ok "$1"; }
print_err()   { err "$1"; }
print_warn()  { warn "$1"; }
print_info()  { info "$1"; }
ok_info()     { ok "$1"; }
warn_info()   { warn "$1"; }
info_info()   { info "$1"; }
step_info()   { step "$1"; }

wait_key() {
    echo
    local w str len pad
    w=$(get_w)
    str="--- 按回车键继续 ---"
    len=$(get_vis_len "$str")
    pad=$(( (w - len) / 2 ))
    [ "$pad" -lt 0 ] && pad=0
    printf "%${pad}s" ""
    echo -e "${BY}${str}${K}"
    echo
    read -r || true
}

cntr() {
    local text="$1" color="${2:-$BW}"
    local w len pad
    w=$(get_w)
    len=$(get_vis_len "$text")
    pad=$(( (w - len) / 2 ))
    [ "$pad" -lt 0 ] && pad=0
    printf "%${pad}s" ""
    echo -e "${color}${text}${K}"
}

card() { echo; show_submenu_banner "$1" "${2:-$BG}" "${3:-}"; }
sysinfo() { sysinfo_bar; }
banner()  { show_banner; }
hr()      { panel "${1:-$C}"; }

# ============================================================
#  公共辅助函数
# ============================================================
gen_qb_password() {
    if ! command -v python3 >/dev/null 2>&1; then
        err "缺少 python3，无法生成 qB 密码哈希"
        return 1
    fi
    python3 -c "
import os, base64, hashlib, sys
p = sys.argv[1].encode()
s = os.urandom(16)
dk = hashlib.pbkdf2_hmac('sha512', p, s, 100000, dklen=64)
print(f'@ByteArray({base64.b64encode(s).decode()}:{base64.b64encode(dk).decode()})')
" "$1"
}

setup_shortcut() {
    # 跟随脚本自身真实位置，从 /tmp 或 ./wujie.sh 跑也能正确建软链
    local script_path
    script_path=$(readlink -f "$0" 2>/dev/null || echo "$0")
    case "$script_path" in
        */wj|/tmp/*|/var/tmp/*) return 0 ;;
    esac
    local bin_path="/usr/local/bin/wj"
    if [ -L "$bin_path" ] && [ "$(readlink "$bin_path")" == "$script_path" ]; then
        return
    fi
    rm -f "$bin_path"
    ln -s "$script_path" "$bin_path"
    chmod +x "$bin_path"
    ok "快捷键 'wj' 已全自动配置"
}

get_conntrack() {
    local mem
    mem=$(free -m | awk '/Mem:/ {print $2}')
    if   [ "$mem" -le 1024 ];  then echo 262144
    elif [ "$mem" -le 2048 ];  then echo 524288
    elif [ "$mem" -le 4096 ];  then echo 1048576
    else echo 2097152; fi
}

apply_sysctl(){
    local conf="$1"
    step "应用系统优化参数..."
    # netfilter 参数只有模块加载后才存在，否则 sysctl 会整段报错
    if command -v modprobe >/dev/null 2>&1; then
        modprobe nf_conntrack 2>/dev/null || true
        modprobe nf_conntrack_netlink 2>/dev/null || true
    fi
    local out rc=0
    out=$(sysctl -p "$conf" 2>&1) || rc=$?
    if [ "$rc" -eq 0 ]; then
        ok "系统参数已应用"
    else
        local errors
        errors=$(printf '%s\n' "$out" | grep -i "error\|fail\|cannot\|unknown\|invalid" || true)
        if [ -n "$errors" ]; then
            warn "部分参数应用失败（可能不被当前内核支持）:"
            echo "$errors" | while IFS= read -r line; do step "  $line"; done
        fi
        ok "可应用的参数已生效"
    fi

    # ---- conntrack buckets 跟随 max，避免哈希冲突 ----
    if [ -w /proc/sys/net/netfilter/nf_conntrack_buckets ] && \
       [ -r /proc/sys/net/netfilter/nf_conntrack_max ]; then
        local ct_max ct_buckets want_buckets
        ct_max=$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo 0)
        ct_buckets=$(cat /proc/sys/net/netfilter/nf_conntrack_buckets 2>/dev/null || echo 0)
        want_buckets=$((ct_max / 4))
        if [ "$ct_max" -gt 0 ] && [ "$ct_buckets" -lt "$want_buckets" ]; then
            if echo "$want_buckets" > /proc/sys/net/netfilter/nf_conntrack_buckets 2>/dev/null; then
                ok "conntrack buckets: ${ct_buckets} → ${want_buckets}（匹配 max=${ct_max}）"
            else
                warn "conntrack buckets 调整失败（需要 root 或内核不支持）"
            fi
        fi
    fi

    # ---- default_qdisc 只影响新建网卡，需对现有网卡显式生效 ----
    local want_qdisc
    want_qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "")
    if [ -n "$want_qdisc" ] && command -v tc >/dev/null 2>&1; then
        local iface applied=""
        for iface in $(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | cut -d'@' -f1 | grep -vE '^lo$'); do
            [ -e "/sys/class/net/${iface}" ] || continue
            # 已在目标队列上则跳过
            if tc qdisc show dev "$iface" 2>/dev/null | head -1 | grep -q "qdisc ${want_qdisc} "; then
                continue
            fi
            if tc qdisc replace dev "$iface" root "$want_qdisc" 2>/dev/null; then
                applied="${applied} ${iface}"
            fi
        done
        if [ -n "$applied" ]; then
            ok "队列算法 ${want_qdisc} 已应用到网卡:${applied}"
        else
            step "队列算法 ${want_qdisc} 已是当前状态，无需调整"
        fi
    fi
}
# ============================================================
#  [*] 统一优化引擎 — 三档互斥: game / proxy / pt
#      1) game  小带宽游戏  (<=100 Mbps) 延迟优先, cake 整形
#      2) proxy 大带宽代理  (>100 Mbps)  吞吐优先, cake 不限速 AQM
#      3) pt    PT 刷流                  抢种优先, fq 不整形, 高并发
#  为什么必须互斥: root qdisc 与 /etc/sysctl.d 是全局唯一资源。旧版 PT/VLESS
#  共用 99-auto-opt.conf、游戏用 99-game-opt.conf, 开机按文件名顺序加载,
#  后加载者静默覆盖前者 -> 大缓冲被小缓冲压死, 两套还互抢 root qdisc。
#  现在统一: 单一 sysctl 文件 + 单一 qos-qdisc.sh + 切换时先清后建,
#  失败自动回滚到切换前快照。
# ============================================================

QOS_ROOT="${QOS_ROOT:-}"          # 非空 = 演练模式(只写文件, 不碰系统与服务)
QOS_STATE="$QOS_ROOT/etc/qos-active"
QOS_SYSDIR="$QOS_ROOT/etc/sysctl.d"
QOS_BINDIR="$QOS_ROOT/usr/local/bin"
QOS_UNITDIR="$QOS_ROOT/etc/systemd/system"
QOS_LOCALD="$QOS_ROOT/etc/local.d"
QOS_BKDIR="$QOS_ROOT/root/qos-backup"
QOS_CUT=100                       # 小带宽游戏 / 大带宽代理 分界线(Mbps)

qos_dry(){ [ -n "$QOS_ROOT" ]; }

qos_pname(){
    case "$1" in
        game)  echo "🎮 小带宽游戏优化" ;;
        proxy) echo "🌊 大带宽代理优化" ;;
        pt)    echo "🚀 PT 刷流优化" ;;
        *)     echo "未配置" ;;
    esac
}
qos_pdesc(){
    case "$1" in
        game)  echo "延迟优先 · cake整形 · 小缓冲 · DSCP EF" ;;
        proxy) echo "吞吐优先 · cake不限速AQM · 大缓冲 · DSCP EF" ;;
        pt)    echo "抢种优先 · fq不整形 · 满缓冲 · 高并发" ;;
        *)     echo "尚未选择任何优化档位" ;;
    esac
}
qos_pcolor(){
    case "$1" in game) echo "$BM" ;; proxy) echo "$BC" ;; pt) echo "$BG" ;; *) echo "$DIM" ;; esac
}
qos_cur(){ [ -r "$QOS_STATE" ] && sed -n 's/^PROFILE=//p' "$QOS_STATE" 2>/dev/null | head -1; }
qos_sget(){ [ -r "$QOS_STATE" ] && sed -n "s/^${1}=//p" "$QOS_STATE" 2>/dev/null | head -1; }

qos_iface(){ ip -o route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -1; }
qos_gw(){ ip -o route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="via") print $(i+1)}' | head -1; }
qos_ram(){ local r; r=$(free -m 2>/dev/null | awk '/Mem:/{print $2}'); [ -z "${r:-}" ] && r=1024; echo "$r"; }

# 单 socket 缓冲上限随内存档位走, 避免小内存机被单条连接吃爆
qos_buf_cap(){
    local r; r=$(qos_ram)
    if   [ "$r" -le 1024 ]; then echo 16777216
    elif [ "$r" -le 2048 ]; then echo 33554432
    elif [ "$r" -le 4096 ]; then echo 67108864
    else                         echo 134217728
    fi
}
qos_ports(){
    ss -lunp 2>/dev/null \
      | grep -Ei 'sing-box|hysteria|xray|v2ray|tuic|naive|clash' \
      | sed -n 's/.*:\([0-9][0-9]*\) .*/\1/p' | sort -un | tr '\n' ' '
}
# 每目标取 min、跨目标取中位数; anycast 会把 ping 打到近处节点,
# 故按线路类型给下限兜底, 否则会算出远小于客户端真实 RTT 的值
qos_rtt_auto(){
    local line="$1" floor t a list=""
    case "$line" in
        cn2|gia|iplc|premium|optimized) floor=30 ;;
        *) floor=80 ;;
    esac
    for t in 119.29.29.29 223.5.5.5 180.76.76.76 119.28.28.28 202.96.128.86 218.201.4.3; do
        a=$(ping -c 5 -i 0.2 -W 2 "$t" 2>/dev/null | awk -F'= ' '/rtt|round-trip/{split($2,x,"/"); print x[1]}')
        [ -n "$a" ] && list="$list $a"
    done
    set -- $list
    if [ $# -eq 0 ]; then echo 40; return; fi
    a=$(printf '%s\n' "$@" | sort -n | awk '{v[NR]=$1} END{printf "%.0f\n", v[int((NR+1)/2)]}')
    [ "$a" -lt "$floor" ] && a=$floor
    echo "$a"
}
# 小带宽: 缓冲 = (链路BDP + cake队列) x 2.5, 延迟由 cake rtt 兜底
qos_calc_game(){
    awk -v bw="$1" -v rtt="$2" -v lm="$(printf '%s' "$3" | tr 'A-Z' 'a-z')" 'BEGIN{
        if (lm=="cn2"||lm=="gia"||lm=="iplc"||lm=="premium"||lm=="optimized") {pct=0.95; rf=1.35}
        else {pct=0.90; rf=1.60}
        rate=bw*1000*pct; if(rate<500) rate=500
        bdp=bw*125000*rtt/1000; if(bdp<8192) bdp=8192
        cr=rtt*rf; if(cr<20) cr=20; if(cr>200) cr=200; cr=int(cr+0.5)
        q=rate*cr/8; need=bdp+q
        mx=int(need*2.5); if(mx<65536) mx=65536; if(mx>4194304) mx=4194304
        de=int(mx/4); if(de<4096) de=4096; if(de>mx) de=mx
        ns=int(bdp*1.5); if(ns<16384) ns=16384; if(ns>262144) ns=262144
        printf "RATE=%d BDP=%d CAKE_RTT=%d QUEUE=%d NEED=%d RMEM_MAX=%d RMEM_DEF=%d NOTSENT=%d PCT=%d\n", int(rate),int(bdp),cr,int(q),int(need),mx,de,int(ns),pct*100
    }'
}
# 大带宽: 不整形, 缓冲只需容纳链路BDP, 但受内存档位封顶
qos_calc_proxy(){
    awk -v bw="$1" -v rtt="$2" -v cap="$3" 'BEGIN{
        bdp=bw*125000*rtt/1000; if(bdp<16384) bdp=16384
        need=bdp*2
        mx=int(need); if(mx>cap) mx=cap; if(mx<262144) mx=262144
        de=int(mx/4); if(de<65536) de=65536; if(de>mx) de=mx
        ns=int(bdp/2); if(ns<262144) ns=262144; if(ns>8388608) ns=8388608
        printf "BDP=%d NEED=%d RMEM_MAX=%d RMEM_DEF=%d NOTSENT=%d\n", int(bdp),int(need),mx,de,int(ns)
    }'
}

qos_snapshot(){
    local ts d
    ts=$(date '+%Y%m%d-%H%M%S'); d="$QOS_BKDIR/$ts"
    mkdir -p "$d" 2>/dev/null || return 1
    cp -a "$QOS_STATE" "$d/qos-active" 2>/dev/null
    cp -a "$QOS_SYSDIR/99-qos.conf" "$d/" 2>/dev/null
    cp -a "$QOS_BINDIR/qos-qdisc.sh" "$QOS_BINDIR/qos-dscp.sh" "$d/" 2>/dev/null
    cp -a "$QOS_UNITDIR/qos-qdisc.service" "$QOS_UNITDIR/qos-dscp.service" "$d/" 2>/dev/null
    echo "$d"
}
qos_restore(){
    local d="$1" u
    [ -d "$d" ] || return 1
    step "回滚: 从 $d 恢复"
    cp -a "$d/qos-active" "$QOS_STATE" 2>/dev/null
    cp -a "$d/99-qos.conf" "$QOS_SYSDIR/" 2>/dev/null
    cp -a "$d/qos-qdisc.sh" "$QOS_BINDIR/" 2>/dev/null
    cp -a "$d/qos-dscp.sh" "$QOS_BINDIR/" 2>/dev/null
    cp -a "$d/qos-qdisc.service" "$QOS_UNITDIR/" 2>/dev/null
    cp -a "$d/qos-dscp.service" "$QOS_UNITDIR/" 2>/dev/null
    qos_dry && return 0
    svc_reload
    sysctl --system >/dev/null 2>&1
    for u in qos-qdisc qos-dscp; do
        [ -f "$QOS_UNITDIR/$u.service" ] && systemctl restart "$u" >/dev/null 2>&1
    done
    return 0
}
qos_clean(){
    step "清理旧配置(三档互斥, 先清后建)"
    local f u
    for f in "$QOS_SYSDIR/99-auto-opt.conf" "$QOS_SYSDIR/99-game-opt.conf" "$QOS_SYSDIR/99-game-qos.conf"; do
        [ -f "$f" ] && mv -f "$f" "$f.disabled" && step "  停用旧 sysctl: $f"
    done
    rm -f "$QOS_SYSDIR/99-qos.conf" 2>/dev/null
    for u in game-qdisc game-dscp game-qos-qdisc game-qos-dscp; do
        if ! qos_dry && systemctl list-unit-files 2>/dev/null | grep -q "^${u}\.service"; then
            svc_stop "$u" >/dev/null 2>&1; svc_disable "$u" >/dev/null 2>&1
            step "  停用旧服务: ${u}.service"
        fi
        rm -f "$QOS_UNITDIR/${u}.service" 2>/dev/null
    done
    for f in "$QOS_BINDIR/game-qdisc.sh" "$QOS_BINDIR/game-dscp.sh" \
             "$QOS_BINDIR/game-qdisc-off.sh" "$QOS_BINDIR/game-qos-qdisc.sh" \
             "$QOS_BINDIR/game-qos-dscp.sh"; do
        [ -f "$f" ] && mv -f "$f" "$f.pre-qos" && step "  留档旧脚本: $f"
    done
    rm -f "$QOS_BINDIR/qos-qdisc.sh" "$QOS_BINDIR/qos-dscp.sh" 2>/dev/null
    if ! qos_dry && command -v nft >/dev/null 2>&1; then
        nft delete table inet game_qos 2>/dev/null
        nft delete table inet qos 2>/dev/null
    fi
    rm -f "$QOS_LOCALD/game-qdisc.start" "$QOS_LOCALD/qos.start" 2>/dev/null
    qos_dry || svc_reload
    return 0
}
# 生成的启动脚本: 参数已固化, 开机直接照搬, 不再依赖任何外部状态解析
qos_write_qdisc(){
    local q="$1" prof="$2" f="$QOS_BINDIR/qos-qdisc.sh"
    cat > "$f" <<EOF
#!/bin/sh
# 由 wujie.sh 生成 — 档位: ${prof}
# qdisc: ${q}
IFACE=\$(ip -o route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if(\$i=="dev") print \$(i+1)}' | head -1)
[ -z "\$IFACE" ] && IFACE=\$(ip -o link show 2>/dev/null | awk -F': ' '{print \$2}' | cut -d'@' -f1 | grep -vE '^lo\$' | head -1)
[ -z "\$IFACE" ] && exit 1
modprobe sch_cake 2>/dev/null || true
[ -d /sys/module/sch_cake ] || true
tc qdisc replace dev "\$IFACE" root ${q} 2>/dev/null && exit 0
tc qdisc replace dev "\$IFACE" root fq_codel 2>/dev/null || true
exit 0
EOF
    chmod +x "$f"
}
qos_write_dscp(){
    local ports="$1" p rules="" f="$QOS_BINDIR/qos-dscp.sh"
    for p in $ports; do
        rules="$rules
nft add rule inet qos post udp sport $p ip dscp set ef counter comment \"ef-$p\"
nft add rule inet qos post udp sport $p ip6 dscp set ef counter comment \"ef6-$p\""
    done
    cat > "$f" <<EOF
#!/bin/sh
# 由 wujie.sh 生成 — 把加速器出向 UDP 流量标 DSCP EF, 让 cake diffserv4 真正分流
command -v nft >/dev/null 2>&1 || exit 0
nft delete table inet qos 2>/dev/null
nft add table inet qos
nft add chain inet qos post '{ type filter hook postrouting priority mangle; policy accept; }'
${rules}
exit 0
EOF
    chmod +x "$f"
}
qos_write_units(){
    local prof="$1" has_dscp="$2"
    cat > "$QOS_UNITDIR/qos-qdisc.service" <<EOF
[Unit]
Description=qos qdisc ($(qos_pname "$prof"))
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$QOS_BINDIR/qos-qdisc.sh

[Install]
WantedBy=multi-user.target
EOF
    if [ "$has_dscp" = 1 ]; then
        cat > "$QOS_UNITDIR/qos-dscp.service" <<EOF
[Unit]
Description=qos DSCP EF marking
After=network-online.target qos-qdisc.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$QOS_BINDIR/qos-dscp.sh

[Install]
WantedBy=multi-user.target
EOF
    else
        rm -f "$QOS_UNITDIR/qos-dscp.service" 2>/dev/null
    fi
}
qos_activate(){
    local conf="$QOS_SYSDIR/99-qos.conf" has_dscp="$1" u
    if qos_dry; then step "(演练模式) 未应用到系统"; return 0; fi
    apply_sysctl "$conf"
    systemctl enable qos-qdisc >/dev/null 2>&1
    systemctl restart qos-qdisc >/dev/null 2>&1
    if [ "$has_dscp" = 1 ]; then
        systemctl enable qos-dscp >/dev/null 2>&1
        systemctl restart qos-dscp >/dev/null 2>&1
    else
        systemctl disable qos-dscp >/dev/null 2>&1
    fi
    return 0
}

# ---------------- 三个档位的具体实现 ----------------
qos_apply_game(){
    local BW="$1" RTT="$2" LINE="$3"
    local RATE BDP CAKE_RTT QUEUE NEED RMEM_MAX RMEM_DEF NOTSENT PCT
    eval "$(qos_calc_game "$BW" "$RTT" "$LINE")"
    local ports pcount=0
    ports=$(qos_ports)
    [ -n "$ports" ] && pcount=$(printf '%s\n' $ports | grep -c .)
    mkdir -p "$QOS_SYSDIR" "$QOS_BINDIR" "$QOS_UNITDIR" 2>/dev/null

    cat > "$QOS_SYSDIR/99-qos.conf" <<EOF
# ===== 99-qos.conf — 由 wujie.sh 生成 $(date '+%Y-%m-%d %H:%M') =====
# 档位: game 小带宽游戏优化
# 带宽 ${BW}Mbps | RTT ${RTT}ms | 线路 ${LINE}(整形${PCT}%) | BDP ${BDP}B
# 缓冲 = (链路BDP ${BDP} + cake队列 ${QUEUE}) x 2.5 -> ${RMEM_MAX}B
# 延迟由 cake rtt ${CAKE_RTT}ms 兜底, 故缓冲放大不会造成 bufferbloat
net.core.rmem_max = ${RMEM_MAX}
net.core.wmem_max = ${RMEM_MAX}
net.ipv4.tcp_rmem = 4096 ${RMEM_DEF} ${RMEM_MAX}
net.ipv4.tcp_wmem = 4096 ${RMEM_DEF} ${RMEM_MAX}
net.ipv4.tcp_notsent_lowat = ${NOTSENT}
net.ipv4.tcp_congestion_control = bbr
net.core.default_qdisc = cake
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_slow_start_after_idle = 0
net.core.somaxconn = 8192
EOF
    qos_write_qdisc "cake bandwidth ${RATE}kbit diffserv4 triple-isolate nonat nowash rtt ${CAKE_RTT}ms split-gso" game
    if [ "$pcount" -gt 0 ]; then qos_write_dscp "$ports"; qos_write_units game 1
    else qos_write_units game 0; fi
    qos_activate "$([ "$pcount" -gt 0 ] && echo 1 || echo 0)"
    ok "档位 game 已生成: ${RATE}kbit / rtt ${CAKE_RTT}ms / 缓冲 ${RMEM_MAX}B / DSCP $([ "$pcount" -gt 0 ] && echo "${pcount}个端口" || echo 未配置)"
    return 0
}
qos_apply_proxy(){
    local BW="$1" RTT="$2"
    local BDP NEED RMEM_MAX RMEM_DEF NOTSENT
    eval "$(qos_calc_proxy "$BW" "$RTT" "$(qos_buf_cap)")"
    local ports pcount=0
    ports=$(qos_ports)
    [ -n "$ports" ] && pcount=$(printf '%s\n' $ports | grep -c .)
    mkdir -p "$QOS_SYSDIR" "$QOS_BINDIR" "$QOS_UNITDIR" 2>/dev/null

    cat > "$QOS_SYSDIR/99-qos.conf" <<EOF
# ===== 99-qos.conf — 由 wujie.sh 生成 $(date '+%Y-%m-%d %H:%M') =====
# 档位: proxy 大带宽代理优化
# 带宽 ${BW}Mbps | RTT ${RTT}ms | BDP ${BDP}B | 内存档位 $(qos_ram)MB
# 不整形: 队列交给 cake 的 AQM, 缓冲 = BDP x 2 (受内存档位封顶)
net.core.rmem_max = ${RMEM_MAX}
net.core.wmem_max = ${RMEM_MAX}
net.ipv4.tcp_rmem = 4096 ${RMEM_DEF} ${RMEM_MAX}
net.ipv4.tcp_wmem = 4096 ${RMEM_DEF} ${RMEM_MAX}
net.ipv4.tcp_notsent_lowat = ${NOTSENT}
net.ipv4.tcp_congestion_control = bbr
net.core.default_qdisc = cake
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_slow_start_after_idle = 0
net.core.somaxconn = 32768
net.ipv4.tcp_max_syn_backlog = 32768
net.core.netdev_max_backlog = 32768
net.core.optmem_max = 65536
net.ipv4.udp_rmem_min = 16384
net.ipv4.ip_local_port_range = 10240 65535
net.ipv4.tcp_fastopen = 3
EOF
    qos_write_qdisc "cake diffserv4 triple-isolate nonat nowash split-gso" proxy
    if [ "$pcount" -gt 0 ]; then qos_write_dscp "$ports"; qos_write_units proxy 1
    else qos_write_units proxy 0; fi
    qos_activate "$([ "$pcount" -gt 0 ] && echo 1 || echo 0)"
    ok "档位 proxy 已生成: 不限速AQM / BDP ${BDP}B / 缓冲 ${RMEM_MAX}B / DSCP $([ "$pcount" -gt 0 ] && echo "${pcount}个端口" || echo 未配置)"
    return 0
}
qos_apply_pt(){
    local CONNTRACK CT_PARAM CT_BLOCK="" RAM_MB BUF_MAX BACKLOG SOMAXCONN
    RAM_MB=$(qos_ram)
    if   [ "$RAM_MB" -le 1024 ]; then BUF_MAX=16777216;  BACKLOG=16384;  SOMAXCONN=8192
    elif [ "$RAM_MB" -le 2048 ]; then BUF_MAX=33554432;  BACKLOG=32768;  SOMAXCONN=16384
    elif [ "$RAM_MB" -le 4096 ]; then BUF_MAX=67108864;  BACKLOG=65536;  SOMAXCONN=32768
    else                              BUF_MAX=134217728; BACKLOG=131072; SOMAXCONN=65535
    fi
    CONNTRACK=$(get_conntrack)
    CT_PARAM=$(detect_conntrack)
    if [ -n "${CT_PARAM:-}" ]; then
        CT_BLOCK="net.netfilter.nf_conntrack_max = ${CONNTRACK}"
    else
        warn "未检测到 nf_conntrack 模块, 跳过 conntrack 参数"
    fi
    mkdir -p "$QOS_SYSDIR" "$QOS_BINDIR" "$QOS_UNITDIR" 2>/dev/null

    cat > "$QOS_SYSDIR/99-qos.conf" <<EOF
# ===== 99-qos.conf — 由 wujie.sh 生成 $(date '+%Y-%m-%d %H:%M') =====
# 档位: pt PT 刷流优化 — 高并发 / 大吞吐 / 抢连接 / 双栈
# 内存档位: ${RAM_MB}MB | 单 socket 缓冲上限: ${BUF_MAX}
# 注意: 本档位不整形、不标 DSCP —— 整形会砍抢种吞吐, EF 会把 seeding
#       流量灌进低延迟队列反而挤掉交互流量
fs.file-max = 2097152
fs.inotify.max_user_watches = 524288
fs.inotify.max_user_instances = 512
net.core.rmem_max = ${BUF_MAX}
net.core.wmem_max = ${BUF_MAX}
net.core.rmem_default = 524288
net.core.wmem_default = 524288
net.ipv4.tcp_rmem = 4096 131072 ${BUF_MAX}
net.ipv4.tcp_wmem = 4096 131072 ${BUF_MAX}
net.core.netdev_max_backlog = ${BACKLOG}
net.core.somaxconn = ${SOMAXCONN}
net.ipv4.tcp_max_syn_backlog = ${SOMAXCONN}
net.ipv4.tcp_max_tw_buckets = 131072
net.ipv4.tcp_tw_reuse = 1
net.ipv4.ip_local_port_range = 10240 65535
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_slow_start_after_idle = 0
# tcp_notsent_lowat 故意不设: 设小会压制发送吞吐
net.ipv4.tcp_fin_timeout = 15
net.ipv4.tcp_keepalive_time = 60
net.ipv4.tcp_keepalive_intvl = 3
net.ipv4.tcp_keepalive_probes = 2
net.ipv4.tcp_congestion_control = bbr
net.core.default_qdisc = fq
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_window_scaling = 1
net.core.optmem_max = 65536
net.core.netdev_budget = 600
net.core.netdev_budget_usecs = 8000
${CT_BLOCK}

vm.dirty_background_ratio = 3
vm.dirty_ratio = 15
vm.swappiness = 5
vm.dirty_expire_centisecs = 300
vm.dirty_writeback_centisecs = 100
vm.vfs_cache_pressure = 50

# IPv6 双栈支持 — 无 V6 的机器自动忽略
net.ipv6.conf.all.accept_ra = 1
net.ipv6.conf.default.accept_ra = 1
net.ipv6.conf.all.use_tempaddr = 0
EOF
    qos_write_qdisc "fq" pt
    qos_write_units pt 0
    qos_activate 0
    ok "档位 pt 已生成: fq不整形 / 缓冲 $((BUF_MAX / 1048576))MB / backlog ${BACKLOG} / conntrack ${CONNTRACK}"
    return 0
}

qos_verify(){
    local bk="$1" gw okflag=0
    if qos_dry; then step "(演练模式) 跳过连通性验证"; return 0; fi
    sleep 1
    gw=$(qos_gw)
    [ -n "$gw" ] && ping -c 2 -W 3 "$gw" >/dev/null 2>&1 && okflag=1
    [ "$okflag" -eq 0 ] && ping -c 2 -W 3 223.5.5.5 >/dev/null 2>&1 && okflag=1
    [ "$okflag" -eq 1 ] && return 0
    err "连通性验证失败, 自动回滚到切换前的配置"
    if [ -n "$bk" ] && [ -d "$bk" ]; then qos_restore "$bk"; else qos_clean; fi
    return 1
}
qos_apply(){
    local PROFILE="$1" BW="${2:-}" RTT="${3:-0}" LINE="${4:-cn2}" bk=""
    bk=$(qos_snapshot)
    qos_clean || return 1
    case "$PROFILE" in
        game)  qos_apply_game  "$BW" "$RTT" "$LINE" || { err "应用失败"; [ -n "$bk" ] && qos_restore "$bk"; return 1; } ;;
        proxy) qos_apply_proxy "$BW" "$RTT" || { err "应用失败"; [ -n "$bk" ] && qos_restore "$bk"; return 1; } ;;
        pt)    qos_apply_pt || { err "应用失败"; [ -n "$bk" ] && qos_restore "$bk"; return 1; } ;;
        *) err "未知档位: $PROFILE"; return 2 ;;
    esac
    mkdir -p "$(dirname "$QOS_STATE")" 2>/dev/null
    { echo "PROFILE=$PROFILE"; echo "BW=$BW"; echo "RTT=$RTT"; echo "LINE=$LINE"
      echo "APPLIED=$(date '+%Y-%m-%d %H:%M:%S')"; } > "$QOS_STATE"
    echo
    qos_verify "$bk"
}
qos_status(){
    local p iface q
    p=$(qos_cur); iface=$(qos_iface)
    print_title "当前优化档位"
    if [ -z "${p:-}" ]; then
        warn "尚未选择任何优化档位（三档互斥，必须选一个）"
    else
        ok "$(qos_pname "$p")  —  $(qos_pdesc "$p")"
        step "参数: 带宽=$( [ -n "$(qos_sget BW)" ] && echo "$(qos_sget BW)Mbps" || echo 不适用 ) RTT=$( [ -n "$(qos_sget RTT)" ] && echo "$(qos_sget RTT)ms" || echo 不适用 ) 线路=$(qos_sget LINE) 时间=$(qos_sget APPLIED)"
    fi
    echo
    step "网卡: ${iface:-未知}"
    q=$(tc qdisc show dev "${iface:-lo}" 2>/dev/null | head -1)
    step "qdisc: ${q:-未知}"
    step "TCP: $(sysctl -n net.ipv4.tcp_rmem 2>/dev/null | tr -s ' ') | rmem_max $(sysctl -n net.core.rmem_max 2>/dev/null) | cc $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)"
    step "DSCP 规则: $(nft list table inet qos 2>/dev/null | grep -c 'dscp set ef') 条"
    step "开机自启: qdisc=$(systemctl is-enabled qos-qdisc 2>/dev/null || echo 无) dscp=$(systemctl is-enabled qos-dscp 2>/dev/null || echo 无)"
    echo
    if tc -s -d qdisc show dev "${iface:-lo}" 2>/dev/null | grep -q cake; then
        step "cake 分类计数(确认分流是否生效):"
        tc -s -d qdisc show dev "$iface" 2>/dev/null | grep -E '^\s+(Bulk|Best Effort|Video|Voice)|av_delay' | head -8
    fi
    wait_key
}
qos_rollback(){
    local bk=""
    bk=$(ls -1d "$QOS_BKDIR"/* 2>/dev/null | tail -1)
    warn "将撤销全部优化并恢复系统默认"
    step "1/4 停用 qos 服务"
    svc_stop qos-qdisc >/dev/null 2>&1; svc_disable qos-qdisc >/dev/null 2>&1
    svc_stop qos-dscp  >/dev/null 2>&1; svc_disable qos-dscp  >/dev/null 2>&1
    rm -f "$QOS_UNITDIR/qos-qdisc.service" "$QOS_UNITDIR/qos-dscp.service" 2>/dev/null
    svc_reload
    step "2/4 删除 nft 表与 qdisc"
    nft delete table inet qos 2>/dev/null
    local iface; iface=$(qos_iface)
    [ -n "$iface" ] && tc qdisc del dev "$iface" root 2>/dev/null
    step "3/4 恢复被停用的旧 sysctl"
    local f b
    for f in "$QOS_SYSDIR"/*.disabled; do
        [ -f "$f" ] || continue
        b="${f%.disabled}"
        case "$b" in */99-qos.conf) continue ;; esac
        mv -f "$f" "$b" 2>/dev/null && step "  恢复: $(basename "$b")"
    done
    rm -f "$QOS_SYSDIR/99-qos.conf" 2>/dev/null
    rm -f "$QOS_BINDIR/qos-qdisc.sh" "$QOS_BINDIR/qos-dscp.sh" "$QOS_STATE" 2>/dev/null
    step "4/4 重载 sysctl"
    qos_dry || sysctl --system >/dev/null 2>&1
    [ -n "$bk" ] && step "历史快照保留在: $QOS_BKDIR"
    ok "已回滚"
    wait_key
}
qos_opt(){
    local want="$1" cur bw rtt line="" ans ports pcount
    cur=$(qos_cur)
    clear
    show_submenu_banner "$(qos_pname "$want")" "$(qos_pcolor "$want")"
    step "优化目标: $(qos_pdesc "$want")"
    echo
    centered_read "回车=配置本档 | s=查看当前档位 | r=撤销全部优化 | 其他=返回" "$BC" ans
    case "${ans:-}" in
        '') ;;
        s|S) qos_status; return 0 ;;
        r|R) qos_rollback; return 0 ;;
        *)   return 0 ;;
    esac
    if [ -n "${cur:-}" ] && [ "$cur" != "$want" ]; then
        warn "当前档位为「$(qos_pname "$cur")」，三档互斥，切换会清掉它的全部配置"
        centered_read "确认切换? (y/N)" "$BY" ans
        case "${ans:-}" in y|Y|yes|YES) ;; *) info "已取消"; sleep 1; return 0 ;; esac
    fi

    if [ "$want" != "pt" ]; then
        local last; last=$(qos_sget BW)
        while :; do
            centered_read "标称带宽(Mbps, 必填; 商家标称值, 不信任网卡自报)" "$BC" bw
            [ -z "${bw:-}" ] && [ -n "${last:-}" ] && bw=$last
            case "${bw:-}" in ''|*[!0-9]*) warn "请输入整数, 例如 3 / 100 / 1000"; continue ;; esac
            [ "$bw" -ge 1 ] || { warn "至少 1 Mbps"; continue; }
            break
        done
        if [ "$want" = "game" ]; then
            info "线路类型决定整形比例: 优化线路 95%/队列1.35xRTT, 普通线路 90%/1.60xRTT"
            centered_read "线路: cn2/优化线路输入 1, 普通共享线路输入 2" "$BC" ans
            case "${ans:-}" in 2|163|4837|normal) line="163" ;; *) line="cn2" ;; esac
            if [ "$bw" -gt "$QOS_CUT" ]; then
                warn "${bw}Mbps 超过 ${QOS_CUT}Mbps 分界线, 更建议用「大带宽代理优化」(不整形)"
            fi
        else
            if [ "$bw" -le "$QOS_CUT" ]; then
                warn "${bw}Mbps 未超过 ${QOS_CUT}Mbps, 小水管不整形会更划算, 可考虑「小带宽游戏优化」"
            fi
        fi
        info "正在自动测 RTT (国内多点取中位数, 封 ICMP 的目标自动跳过)..."
        rtt=$(qos_rtt_auto "$line")
        step "自动测得 RTT ≈ ${rtt}ms (客户端真实延迟更高, 可手动覆盖)"
        centered_read "RTT(ms), 回车直接用 ${rtt}" "$BC" ans
        case "${ans:-}" in ''|*[!0-9]*) rtt=$rtt ;; *) rtt=$ans ;; esac
    fi
    echo
    warn "将执行: 清理旧配置 -> 写入 99-qos.conf -> 应用 qdisc -> DSCP -> 连通性验证(失败自动回滚)"
    centered_read "确认执行? (y/N)" "$BY" ans
    case "${ans:-}" in y|Y|yes|YES) ;; *) info "已取消"; sleep 1; return 0 ;; esac
    echo
    if qos_apply "$want" "${bw:-}" "${rtt:-0}" "${line:-}"; then
        echo
        ok "完成。当前档位: $(qos_pname "$want")"
        step "查看状态: 主菜单 7 -> 当前优化档位, 或再次进入本菜单"
        step "撤销全部: 在本菜单选择回滚"
    fi
    wait_key
}



# ===== qB 控制函数 =====
qb_stop(){
    svc_stop qbittorrent-nox
    pkill -TERM qbittorrent-nox 2>/dev/null || true
    sleep 2
    if pgrep -f qbittorrent-nox >/dev/null 2>&1; then
        pkill -9 qbittorrent-nox 2>/dev/null || true
        sleep 1
    fi
}

qb_wait_ready() {
    local timeout="${1:-30}"
    local elapsed=0
    while [ "$elapsed" -lt "$timeout" ]; do
        if curl -s --max-time 3 -H "Referer: ${QB_URL}/" "$QB_URL/api/v2/app/version" >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
        elapsed=$((elapsed + 1))
    done
    return 1
}

qb_start(){
    svc_start qbittorrent-nox
    if qb_wait_ready 30; then
        return 0
    else
        warn "qBittorrent 启动超时，已尝试启动"
        return 1
    fi
}

qb_restart(){
    warn "正在重启 qBittorrent..."
    qb_stop
    qb_start
    ok "qBittorrent 已重启"
}

qb_login(){
    # 必须用 --data-urlencode: 密码含 & + % 空格时手拼表单必然登录失败
    curl -s --max-time 8 -c "$COOKIE" \
        -H "Referer: ${QB_URL}/" \
        --data-urlencode "username=${QB_USER}" \
        --data-urlencode "password=${QB_PASS}" \
        "$QB_URL/api/v2/auth/login" >/dev/null 2>&1
}

# ============================================================
#  qBittorrent 核心优化
# ============================================================

# ===== 硬件画像 =====
# 目的：给每个 qB 参数找到它真正依赖的硬件维度，而不是拿 CPU 核数和内存
# 大小套公式。核数跟磁盘并发能力没有因果关系，内存大小也推不出网络缓冲该多大。
#
# 结果存到全局 HW_* 变量，由 qb_derive_params() 消费。

# 统计已加载的种子数。connections_limit 的正确依据是种子数，
# 因为 libtorrent 文档写明它有一个"每种子至少 2 条"的硬下限。
hw_torrent_count() {
    local d="/pt/qBittorrent/data/BT_backup" n=0
    if [ -d "$d" ]; then
        n=$(ls -1 "$d" 2>/dev/null | grep -c '\.fastresume$')
    fi
    case "$n" in ''|*[!0-9]*) n=0 ;; esac
    printf '%s' "$n"
}

# 硬件画像：只采集"有明确物理含义"的量，并写入全局变量。
# 刻意不测并发饱和点——VPS 上的邻居噪声会让相邻两档的读数差一倍，
# 据此定线程数等于拿随机数当配置。
hw_profile() {
    local dir="$1"
    HW_CPU=$(nproc)
    case "$HW_CPU" in ''|*[!0-9]*) HW_CPU=1 ;; esac
    [ "$HW_CPU" -lt 1 ] && HW_CPU=1
    HW_RAM=$(free -m | awk '/Mem:/ {print $2}')
    HW_AVAIL=$(free -m | awk '/Mem:/ {print $7}')
    HW_SWAP=$(free -m | awk '/Swap:/ {print $2}')
    case "$HW_RAM" in ''|*[!0-9]*) HW_RAM=1024 ;; esac
    case "$HW_AVAIL" in ''|*[!0-9]*) HW_AVAIL=$(( HW_RAM / 2 )) ;; esac
    case "$HW_SWAP" in ''|*[!0-9]*) HW_SWAP=0 ;; esac
    [ "$HW_AVAIL" -le 0 ] && HW_AVAIL=$(( HW_RAM / 2 ))
    HW_TORRENTS=$(hw_torrent_count)

    # ---- 4K 随机读 IOPS 与延迟 ----
    # 单点测 iodepth=32 / numjobs=1，代表"一块盘在合理队列深度下的能力"。
    # IOPS 只用来给上传槽位设一个"磁盘撑不住"的上限，不参与线程数推导。
    # 必须按 JSON 结构取 jobs[0].read.iops 和 clat_ns.mean：
    # fio 的 JSON 里 "mean" 在多个段都出现，用正则抓第一个会抓错键
    # （曾因此把 2358us 的延迟读成 29us）。
    HW_IOPS=0
    HW_LAT_US=0
    if command -v fio >/dev/null 2>&1 && [ -d "$dir" ]; then
        local f="${dir%/}/.wj_hw_$$"
        if dd if=/dev/zero of="$f" bs=1M count=128 2>/dev/null; then
            local out parsed
            out=$(fio --name=wj --filename="$f" --rw=randread --bs=4k \
                    --iodepth=32 --numjobs=1 --ioengine=libaio --direct=1 \
                    --size=128m --runtime=5 --time_based --group_reporting \
                    --output-format=json 2>/dev/null)
            if [ -n "$out" ]; then
                parsed=$(printf '%s' "$out" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    r = d['jobs'][0]['read']
    print('%.0f %.0f' % (r['iops'], r['clat_ns']['mean'] / 1000.0))
except Exception:
    print('0 0')
" 2>/dev/null)
                HW_IOPS=$(printf '%s' "$parsed" | awk '{printf "%.0f", $1+0}')
                HW_LAT_US=$(printf '%s' "$parsed" | awk '{printf "%.0f", $2+0}')
            fi
            rm -f "$f" 2>/dev/null
        fi
    fi
    case "$HW_IOPS" in ''|*[!0-9]*) HW_IOPS=0 ;; esac
    case "$HW_LAT_US" in ''|*[!0-9]*) HW_LAT_US=0 ;; esac

    # ---- 网络 RTT ----
    # 只用于算单个 peer 的发送缓冲窗口。取三个目标的实测中位数，
    # ping 不通就退回 150ms（跨国 PT 的常见量级）。
    HW_RTT=150
    if command -v ping >/dev/null 2>&1; then
        local p rtts="" t
        for p in 1.1.1.1 8.8.8.8 9.9.9.9; do
            t=$(ping -c 2 -W 2 "$p" 2>/dev/null | sed -n 's/.*time=\([0-9.]*\) ms.*/\1/p' | tail -1)
            [ -n "$t" ] && rtts="$rtts $t"
        done
        if [ -n "$rtts" ]; then
            HW_RTT=$(printf '%s\n' $rtts | sort -n | awk '{a[NR]=$1} END{printf "%.0f", a[int((NR+1)/2)]}')
            case "$HW_RTT" in ''|*[!0-9]*) HW_RTT=150 ;; esac
            # ping 到的是最近的公共 DNS（机房内或同城，通常 1-5ms），
            # 而 BT peer 分布在全球，跨洲单程就是 100-250ms。
            # 直接拿这个读数算窗口会把跨洋连接算窄一个数量级，
            # 所以以 100ms 作为"真实 peer RTT"的下限。
            [ "$HW_RTT" -lt 100 ] && HW_RTT=100
        fi
    fi

    # ---- 上传带宽 ----
    # 上传槽位数和发送缓冲都要除以它，所以必须实测。
    #
    # 探测文件必须足够大：4MB 在百兆以上链路上不到 0.1 秒就传完，读数几乎
    # 全是 TLS 握手和 TCP 慢启动的开销。实测同一台机器，4MB 读 13.3MB/s、
    # 16MB 读 39.6MB/s，真实速率被压低三倍，槽位数就跟着少算三倍。
    #
    # 取最大值而不是中位数：speed.cloudflare.com 的接收端会随机排队，实测
    # 同一台机器 5 轮读数 23.8/28.0/29.3/76.2/84.9 MB/s，中位数被服务端
    # 停顿压到真实速率的一半以下，而最大值两批次之间只差 6%。这些停顿是
    # 单向下压的，最大值才反映链路本身的能力。
    HW_NET_UP=0
    if command -v curl >/dev/null 2>&1; then
        local i best=0 v f=/tmp/.wj_up_$$
        head -c $(( 32 * 1024 * 1024 )) /dev/zero > "$f" 2>/dev/null
        for i in 1 2 3 4 5; do
            v=$(curl -4 -s -o /dev/null -w '%{speed_upload}' --max-time 30 \
                -F "file=@$f" https://speed.cloudflare.com/__up 2>/dev/null)
            v=$(awk -v x="$v" 'BEGIN{printf "%.0f", x+0}')
            case "$v" in ''|*[!0-9]*) v=0 ;; esac
            [ "$v" -gt "$best" ] && best=$v
        done
        rm -f "$f" 2>/dev/null
        case "$best" in ''|*[!0-9]*) best=0 ;; esac
        HW_NET_UP=$best
    fi
    # 测不出来按 100Mbps 估。宁可保守，也不要让缓冲算出天文数字。
    [ "$HW_NET_UP" -le 0 ] && HW_NET_UP=$(( 100 * 1000 * 1000 / 8 ))
    return 0
}

# 由硬件画像推导 qB 参数。所有输入都是实测值或系统计数，
# 不含任何"某台机器上手工测出来"的性能数字。
# 每个参数的依据都对照 libtorrent 1.2 settings_pack 的官方注释。
qb_derive_params() {
    local aio cache upload upload_t max_conn per_conn
    local buf buf_low factor up_kbps per_peer rtt_ms tor iops_cap conn_min cpu_cap conn_cpu

    # ---- async_io_threads ----
    # 文档只说它是"磁盘 IO 线程池的线程数"，没有给出与磁盘能力的关系，
    # 所以不能拿磁盘吞吐反推它。这些线程做的是把 IO 完成事件搬进用户态，
    # 属 CPU 开销，因此按核数给：每核 2 个，最少 4（默认 10，小机上偏多），
    # 最多 16（再多只是互相抢调度）。
    aio=$(( HW_CPU * 2 ))
    [ "$aio" -lt 4 ] && aio=4
    [ "$aio" -gt 16 ] && aio=16

    # ---- disk_cache ----
    # 文档：cache_size 是"写缓存 + 读缓存"，单位 16KiB 块，
    # 且 peer 的发送/接收缓冲也计入这个额度。
    # 做种机靠读缓存避免热门 piece 被反复从盘上读，所以纯做种也要给；
    # 但按"可用内存"的比例给而不是总量——无 swap 的机器吃满就是 OOM。
    if [ "$HW_SWAP" -eq 0 ]; then
        cache=$(( HW_AVAIL * 15 / 100 ))
    else
        cache=$(( HW_AVAIL * 25 / 100 ))
    fi
    [ "$cache" -lt 64 ] && cache=64
    [ "$cache" -gt 1024 ] && cache=1024

    # ---- max_uploads (unchoke_slots_limit) ----
    # 文档：unchoke_slots_limit 是同时解除阻塞的 peer 数，在固定槽位 choke
    # 算法下生效（qB 默认就是 fixed_slots_choker）。
    # 每多解除一个 peer，就要有独立的上行带宽喂它，否则只是把带宽切碎，
    # 所以先按"每个 peer 约 256KB/s 才算有效"估；
    # 再用实测 4K IOPS 压一道：每 256KB/s 的 16KiB 块读约需 16 IOPS。
    up_kbps=$(( HW_NET_UP / 1024 ))
    [ "$up_kbps" -le 0 ] && up_kbps=12800
    upload=$(( up_kbps / 256 ))
    if [ "$HW_IOPS" -gt 0 ]; then
        iops_cap=$(( HW_IOPS * 70 / 100 / 16 ))
        [ "$iops_cap" -lt 20 ] && iops_cap=20
        [ "$upload" -gt "$iops_cap" ] && upload=$iops_cap
    fi
    # 每解除一个 peer 都要单独维护状态机、加密和 piece 挑选，这是纯 CPU 开销，
    # libtorrent 的 peer 调度又基本是单线程的。单核机器上几百个上传槽位会先
    # 把 CPU 吃满、反而拖慢整体吞吐，所以按每核 100 个槽位再压一道。
    cpu_cap=$(( HW_CPU * 100 ))
    [ "$cpu_cap" -lt 40 ] && cpu_cap=40
    [ "$upload" -gt "$cpu_cap" ] && upload=$cpu_cap
    [ "$upload" -lt 20 ] && upload=20
    [ "$upload" -gt 400 ] && upload=400
    upload_t=$(( upload / 8 ))
    [ "$upload_t" -lt 4 ] && upload_t=4
    [ "$upload_t" -gt 50 ] && upload_t=50

    # ---- max_connec (connections_limit) ----
    # 文档：connections_limit 有"每种子至少 2 条"的硬下限，
    # 所以它的依据是种子数，不是 CPU 或内存。
    # 每个种子按 50 条给（上传中 + 候选 peer + 空闲长连接），
    # 再与"上传槽位 × 8"取大，免得连接数反过来卡住槽位。
    tor=$HW_TORRENTS
    case "$tor" in ''|*[!0-9]*) tor=0 ;; esac
    if [ "$tor" -le 0 ]; then
        # 没有任何种子时不存在连接需求，给一个默认量级即可。
        # 此时若还拿上行带宽去放大连接数，等于凭空造出一堆空连接上限，
        # 而它又会跟着测速抖动，每跑一次结果都不一样。
        max_conn=500
    else
        max_conn=$(( tor * 50 ))
        conn_min=$(( upload * 8 ))
        [ "$conn_min" -gt "$max_conn" ] && max_conn=$conn_min
    fi
    # 连接同样吃 CPU：每条连接都要跑加密、收发和超时判断。
    # 每核 600 条是留了余量的经验上限（qB 默认 500 就在这个量级），
    # 否则 1 核 VPS 会被算出上千条连接，光调度就耗尽 CPU。
    conn_cpu=$(( HW_CPU * 600 ))
    [ "$conn_cpu" -lt 500 ] && conn_cpu=500
    [ "$max_conn" -gt "$conn_cpu" ] && max_conn=$conn_cpu
    [ "$max_conn" -lt 500 ] && max_conn=500
    [ "$max_conn" -gt 4000 ] && max_conn=4000
    per_conn=$(( max_conn / 10 ))
    [ "$per_conn" -lt 50 ] && per_conn=50
    [ "$per_conn" -gt 200 ] && per_conn=200

    # ---- send_buffer_watermark_factor 与 send_buffer_watermark ----
    # 这两个键必须一起看，文档原文：
    #   "the current upload rate to a peer is multiplied by this factor to get
    #    the send buffer watermark... This product is clamped to the
    #    send_buffer_watermark setting to not exceed the max."
    # 即：真实水位 = min(该 peer 速率 × factor/100, watermark)。
    # watermark 只是**上限**，"当上传速率低时实际水位可能更低"，不预分配内存。
    #
    # factor/100 的物理含义是"在这个 peer 上囤几秒的数据"。要盖住 2 个 RTT
    # 才能保证链路始终有数据在飞：factor = 2×RTT/10ms = RTT/5。
    # 默认 50 已经覆盖 RTT ≤ 250ms，也就是绝大多数互联网 peer，
    # 所以只有高延迟链路才需要上调，下限保持默认值不动。
    rtt_ms=$HW_RTT
    [ "$rtt_ms" -lt 100 ] && rtt_ms=100
    factor=$(( rtt_ms / 5 ))
    [ "$factor" -lt 50 ] && factor=50
    [ "$factor" -gt 200 ] && factor=200

    # 上限要装得下 factor 要求的数据量，否则 factor 被这个上限截断、
    # 调它等于白调。fair-share 速率 = 上行/槽位。
    per_peer=$(( up_kbps / upload ))
    [ "$per_peer" -le 0 ] && per_peer=256
    buf=$(awk -v r="$per_peer" -v f="$factor" 'BEGIN{printf "%.0f", r*f/100}')
    # 不低于 libtorrent 默认 500KiB：算出来更小说明默认值已经够宽，
    # 硬塞一个更小的值只会压住突发，是负优化。
    [ "$buf" -lt 500 ] && buf=500
    [ "$buf" -gt 8192 ] && buf=8192
    # 文档：low watermark 是"初始窗口大小"，决定多快爬到峰值速率，
    # 建议至少装得下几个块（4 × 16KiB = 64KiB）。
    buf_low=$(( buf / 4 ))
    [ "$buf_low" -lt 64 ] && buf_low=64
    [ "$buf_low" -ge "$buf" ] && buf_low=$(( buf / 2 ))

    QBD_MAX_CONN=$max_conn
    QBD_PER_CONN=$per_conn
    QBD_UPLOAD=$upload
    QBD_UPLOAD_T=$upload_t
    QBD_CACHE=$cache
    QBD_BUF=$buf
    QBD_BUF_LOW=$buf_low
    QBD_FACTOR=$factor
    QBD_AIO=$aio
    return 0
}

qb_optimize() {
    local no_wait="${1:-0}"
    clear
    show_submenu_banner "qBittorrent 性能优化" "$BM"

    local CPU RAM MEM_GB max_conn per_conn upload upload_t cache
    local buf buf_low factor aio ram_label

    # 连接数、缓存、异步线程这些参数跟 CPU 核数没有因果关系，
    # 拿核数套系数等于瞎猜。这里先实测硬件，再按各自的物理依据推导。
    step "正在实测硬件性能（约 90 秒）..."
    hw_profile "$(bench_pick_dir 2>/dev/null || echo /)"
    qb_derive_params

    CPU=$HW_CPU
    RAM=$HW_RAM
    MEM_GB=$((RAM / 1024))
    [ "$MEM_GB" -eq 0 ] && MEM_GB=1
    max_conn=$QBD_MAX_CONN
    per_conn=$QBD_PER_CONN
    upload=$QBD_UPLOAD
    upload_t=$QBD_UPLOAD_T
    cache=$QBD_CACHE
    buf=$QBD_BUF
    buf_low=$QBD_BUF_LOW
    factor=$QBD_FACTOR
    aio=$QBD_AIO

    ram_label="${RAM}MB"
    [ "$MEM_GB" -ge 1 ] && ram_label="${MEM_GB}GB"

    echo
    step "CPU: ${CPU}核  |  内存: ${ram_label}"
    step "-------------------------------"
    ok "总连接数:     ${max_conn}  (单种: ${per_conn})"
    ok "总上传数:     ${upload}  (单种: ${upload_t})"
    ok "磁盘缓存:     ${cache}MB"
    ok "Send Buffer:  ${buf}KB / ${buf_low}KB  (factor ${factor})"
    ok "Async IO:     ${aio} threads"
    echo

    # 确保 qB 已停止，先写 config 再启动
    qb_stop
    mkdir -p /pt/qBittorrent/config /pt/downloads

    cat > "$QB_CONF" <<EOF
[Preferences]
General\\Locale=zh
Downloads\\SavePath=/pt/downloads
Connection\\UPnP=false
Connection\\UseUPnP=false
# uTP 对 PT 更友好；若机房封 UDP 可改回 TCP
Connection\\Protocol=TCP+uTP
Queueing\\QueueingEnabled=false
Bittorrent\\DHT=false
Bittorrent\\PeX=false
Bittorrent\\LSD=false
Bittorrent\\ValidateHTTPSTrackerCertificate=false
Advanced\\AnonymousMode=false
Advanced\\trackerPort=-1
Session\\DisableAutoTMMByDefault=false
WebUI\\Address=*
# CSRF 保持开启，脚本所有 API 调用均已带 Referer 头
WebUI\\CSRFProtection=true
WebUI\\ClickjackingProtection=true
# HostHeaderValidation 保持关闭: 开启后只能通过 localhost 访问，IP 直连会被拒
WebUI\\HostHeaderValidation=false
EOF

    # 启动 qB，等待就绪
    info "启动 qBittorrent..."
    qb_start
    if ! qb_wait_ready 30; then
        err "qBittorrent 启动超时，无法连接 API"
        warn "请手动检查 qB 是否运行在 ${QB_URL}"
        wait_key
        return
    fi

    # 登录
    qb_login
    local login_check
    login_check=$(curl -s --max-time 5 -b "$COOKIE" -H "Referer: ${QB_URL}/" "$QB_URL/api/v2/app/version" 2>&1)
    if [ -z "$login_check" ]; then
        warn "WebUI 登录失败，尝试重新登录..."
        qb_login
        login_check=$(curl -s --max-time 5 -b "$COOKIE" -H "Referer: ${QB_URL}/" "$QB_URL/api/v2/app/version" 2>&1)
    fi
    if [ -z "$login_check" ]; then
        err "qB WebUI 登录失败！请检查账号密码"
        info "当前 QB_URL=${QB_URL}  QB_USER=${QB_USER}"
        wait_key
        return
    fi
    ok "qB WebUI 连接成功"

    # ---- disk_cache 在 qB 4.6+ 已移除，按实际版本决定是否下发 ----
    local disk_cache_json=""
    local qb_ver qb_major qb_minor
    qb_ver=$(curl -s --max-time 5 -b "$COOKIE" -H "Referer: ${QB_URL}/" "$QB_URL/api/v2/app/version" 2>/dev/null)
    qb_major=${qb_ver%%.*}
    qb_minor=${qb_ver#*.}; qb_minor=${qb_minor%%.*}
    case "$qb_major" in ''|*[!0-9]*) qb_major=4 ;; esac
    case "$qb_minor" in ''|*[!0-9]*) qb_minor=3 ;; esac
    if [ "$qb_major" -eq 4 ] && [ "$qb_minor" -lt 6 ]; then
        disk_cache_json="'disk_cache': $cache,"
        step "qB 版本 ${qb_ver}，下发 disk_cache=${cache}MB"
    else
        step "qB 版本 ${qb_ver}，已移除 disk_cache 参数，跳过"
    fi

    # 通过 API 设置参数
    if ! command -v python3 >/dev/null 2>&1; then
        err "缺少 python3，无法通过 API 下发参数"
        wait_key; return 1
    fi
    local json_prefs
    json_prefs=$(python3 -c "
import json
print(json.dumps({
    'max_connec': $max_conn,
    'max_connec_per_torrent': $per_conn,
    'max_uploads': $upload,
    'max_uploads_per_torrent': $upload_t,
    $disk_cache_json
    'send_buffer_watermark': $(( buf * 1024 )),
    'send_buffer_low_watermark': $(( buf_low * 1024 )),
    'send_buffer_watermark_factor': $factor,
    'async_io_threads': $aio,
    'auto_tmm_enabled': True,
    'enable_dht': False,
    'enable_pex': False,
    'enable_lsd': False,
    'web_ui_clickjacking_protection': False,
    'web_ui_host_header_validation': False,
    'validate_https_tracker_certificate': False,
}))
")
    curl -s --max-time 10 -b "$COOKIE" -H "Referer: ${QB_URL}/" \
        --data-urlencode "json=${json_prefs}" "$QB_URL/api/v2/app/setPreferences" >/dev/null 2>&1
    sleep 2
    curl -s --max-time 10 -b "$COOKIE" -H "Referer: ${QB_URL}/" \
        --data-urlencode 'json={"enable_dht":false,"enable_pex":false,"enable_lsd":false}' \
        "$QB_URL/api/v2/app/setPreferences" >/dev/null 2>&1

    # 验证设置是否生效
    local verify
    verify=$(curl -s --max-time 8 -b "$COOKIE" -H "Referer: ${QB_URL}/" "$QB_URL/api/v2/app/preferences" 2>/dev/null | python3 -c "
import json,sys
try:
    d=json.load(sys.stdin)
    print(f'max_connec={d.get(\"max_connec\",\"?\")}  max_uploads={d.get(\"max_uploads\",\"?\")}')
    print(f'async_io_threads={d.get(\"async_io_threads\",\"?\")}  disk_cache={d.get(\"disk_cache\",\"?\")}')
    print(f'send_buffer_watermark={d.get(\"send_buffer_watermark\",\"?\")}  factor={d.get(\"send_buffer_watermark_factor\",\"?\")}')
    print(f'validate_https_tracker_certificate={d.get(\"validate_https_tracker_certificate\",\"?\")}')
except: print('verify failed')
" 2>/dev/null)
    if [ -n "$verify" ]; then
        echo "$verify" | while IFS= read -r line; do step "$line"; done
        ok "参数已通过 API 确认"
    fi

    ok "qBittorrent 优化完成"
    [ "$no_wait" = "0" ] && wait_key
}

# ===== 种子备份 / 恢复 =====
qb_backup(){
    clear
    print_title "备份种子"
    local SRC="/pt/qBittorrent/data/BT_backup"
    local DST="/pt/BT_backup"
    if [ ! -d "$SRC" ]; then err "源目录不存在: $SRC"; wait_key; return; fi
    if svc_is_active qbittorrent-nox 2>/dev/null || pgrep -f qbittorrent-nox >/dev/null 2>&1; then
        warn "qBittorrent 正在运行，备份的 .fastresume 可能不完整"
        info "如需一致性备份，请先停止 qBittorrent 再执行本操作"
    fi
    rm -rf -- "$DST"
    cp -a "$SRC" "$DST"
    ok "备份完成 -> $DST"
    wait_key
}

qb_restore(){
    clear
    print_title "恢复种子"
    local SRC="/pt/BT_backup"
    local DST="/pt/qBittorrent/data/BT_backup"
    if [ ! -d "$SRC" ]; then err "备份不存在: $SRC"; wait_key; return; fi
    qb_stop
    mkdir -p "/pt/qBittorrent/data"
    rm -rf -- "$DST"
    cp -a "$SRC" "$DST"
    ok "恢复完成"
    info "正在重新启动 qBittorrent..."
    if qb_start; then ok "qBittorrent 已启动"; else warn "qBittorrent 启动失败，请手动检查"; fi
    wait_key
}

qb_install(){
    clear
    print_title "安装 qBittorrent"
    mkdir -p "$QB_PATH"
    ARCH=$(uname -m)
    info "当前架构: $ARCH"
    if [[ "$ARCH" == "x86_64" ]]; then
        QB_URL_DL="https://raw.githubusercontent.com/jerry048/Seedbox-Components/main/Torrent%20Clients/qBittorrent/x86_64/qBittorrent-4.3.9%20-%20libtorrent-v1.2.20/qbittorrent-nox"
    elif [[ "$ARCH" == "aarch64" || "$ARCH" == "arm64" ]]; then
        QB_URL_DL="https://raw.githubusercontent.com/jerry048/Seedbox-Components/main/Torrent%20Clients/qBittorrent/ARM64/qBittorrent-4.3.9%20-%20libtorrent-v1.2.20/qbittorrent-nox"
    elif [[ "$ARCH" == arm* ]]; then
        err "不支持的ARM架构: $ARCH"; wait_key; return
    else
        err "未知架构: $ARCH"; wait_key; return
    fi
    info "下载: $QB_URL_DL"
    wget -q -O "$QB_BIN" "$QB_URL_DL"
    if [ ! -s "$QB_BIN" ]; then
        err "下载失败，文件为空或不存在"
        rm -f -- "$QB_BIN"
        wait_key; return
    fi
    # 校验魔数: 真实 ELF 前 4 字节为 7f 45 4c 46，否则多半是 404 页面或限流提示
    local magic
    magic=$(head -c 4 "$QB_BIN" | od -An -tx1 | tr -d ' 	')
    magic=$(printf '%s' "$magic" | tr -d '\n')
    if [ "$magic" != "7f454c46" ]; then
        err "下载内容不是可执行文件（魔数: ${magic}），已删除"
        rm -f -- "$QB_BIN"
        wait_key; return
    fi
    chmod +x "$QB_BIN"

    case "$INIT" in
        systemd)
            cat > "$QB_SERVICE" <<EOF
[Unit]
Description=qBittorrent
After=network.target
[Service]
ExecStart=$QB_BIN --profile=/pt
Restart=always
LimitNOFILE=1048576
LimitNPROC=65535
[Install]
WantedBy=multi-user.target
EOF
            ;;
        openrc)
            cat > "$QB_SERVICE" <<EOF
#!/sbin/openrc-run
name="qbittorrent-nox"
command="$QB_BIN"
command_args="--profile=/pt"
command_user="root"
command_background=true
pidfile="/var/run/qbittorrent-nox.pid"
rc_need="net"
rc_start=20
EOF
            chmod +x "$QB_SERVICE"
            ;;
        *)
            err "不支持的初始化系统: $INIT"; wait_key; return ;;
    esac

    svc_reload
    svc_enable qbittorrent-nox
    echo "y" | "$QB_BIN" --profile=/pt >/dev/null 2>&1 &
    sleep 3
    pkill -TERM qbittorrent-nox 2>/dev/null || true
    sleep 2
    pkill -9 qbittorrent-nox 2>/dev/null || true
    # 临时强制使用默认端口，因为此时 qB 还没配置用户端口
    local _saved_QB_URL="$QB_URL"
    local _saved_QB_USER="$QB_USER"
    local _saved_QB_PASS="$QB_PASS"
    QB_URL="http://127.0.0.1:8080"
    QB_USER="admin"
    QB_PASS="adminadmin"
    qb_optimize 1
    QB_URL="$_saved_QB_URL"
    QB_USER="$_saved_QB_USER"
    QB_PASS="$_saved_QB_PASS"
    qb_stop >/dev/null 2>&1

    print_line
    info "设置 WebUI 端口:"
    read -p "    输入 WebUI 端口 (默认: 8080): " WEB_PORT
    [ -z "$WEB_PORT" ] && WEB_PORT="8080"

    read -p "    输入监听端口 (默认: 57777): " LISTEN_PORT
    [ -z "$LISTEN_PORT" ] && LISTEN_PORT="57777"

    QB_WEB_PORT=$WEB_PORT
    QB_LISTEN_PORT=$LISTEN_PORT
    QB_URL="http://127.0.0.1:$QB_WEB_PORT"
    echo

    start_time=$(date +%s)
    read -p "    请输入 WebUI 账号（默认 admin）: " input_user
    read -r -s -p "    请输入 WebUI 密码（默认 adminadmin，输入不回显）: " input_pass
    echo
    end_time=$(date +%s)
    elapsed=$((end_time - start_time))

    [ -z "$input_user" ] && input_user="admin"
    if [ -z "$input_pass" ]; then
        input_pass="adminadmin"
        warn "使用了默认密码 adminadmin，WebUI 若暴露公网请立即修改！"
    fi
    if [ "$input_pass" = "adminadmin" ]; then
        warn "默认密码风险极高，建议在「设置 → WebUI」中改为强密码"
    fi
    HASH=$(gen_qb_password "$input_pass") || { err "密码哈希生成失败，已中止"; wait_key; return 1; }

    sed -i '/Connection\\PortRangeMin/d' "$QB_CONF"
    sed -i '/Connection\\PortRangeMax/d' "$QB_CONF"
    sed -i '/WebUI\\Port/d' "$QB_CONF"
    sed -i '/WebUI\\Username/d' "$QB_CONF"
    sed -i '/WebUI\\Password_PBKDF2/d' "$QB_CONF"
    cat >> "$QB_CONF" <<EOF
Connection\\PortRangeMin=$QB_LISTEN_PORT
Connection\\PortRangeMax=$QB_LISTEN_PORT
WebUI\\Port=$QB_WEB_PORT
WebUI\\Username=$input_user
WebUI\\Password_PBKDF2="$HASH"
EOF

    save_qb_creds "$input_user" "$input_pass" "$QB_URL"

    if [ "$elapsed" -lt 10 ]; then
        local wait_time=$((10 - elapsed))
        info "等待 ${wait_time}s 初始化..."
        sleep "$wait_time"
    fi
    qb_start >/dev/null 2>&1
    ok "安装完成"
    wait_key
}

qb_uninstall(){
    clear
    print_title "卸载 qBittorrent"
    warn "警告：此操作将永久删除 qBittorrent 及其配置！"
    echo
    read -p "    确认要卸载吗？(y/N): " confirm
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        qb_stop
        svc_disable qbittorrent-nox
        rm -f -- "$QB_BIN" "$QB_SERVICE"
        if [ -d "/pt/qBittorrent" ]; then
            rm -rf -- "/pt/qBittorrent"
        fi
        svc_reload
        ok "已彻底卸载"
    else
        info "卸载已取消"
    fi
    wait_key
}

# ============================================================
#  Vertex 管理
# ============================================================
VERTEX_DATA_DIR="/root/vertex_data"

vertex_install() {
    clear
    print_title "Vertex 安装"

    info "检测Docker环境..."
    if command -v docker >/dev/null 2>&1; then
        ok "Docker 已安装，版本: $(docker --version)"
    else
        warn "Docker 未安装，正在安装..."
        if [ "$OS_TYPE" = "debian" ]; then
            local DOCKER_DISTRO="debian"
            local DOCKER_CODENAME
            DOCKER_CODENAME=$(. /etc/os-release && echo "${VERSION_CODENAME:-bookworm}")
            # Ubuntu 走 ubuntu 源，其余(Debian)走 debian 源
            [ "${OS_NAME}" = "ubuntu" ] && DOCKER_DISTRO="ubuntu"
            apt-get update || warn "apt-get update 有报错，继续尝试"
            apt-get install -y ca-certificates curl gnupg
            install -m 0755 -d /etc/apt/keyrings
            rm -f /etc/apt/keyrings/docker.gpg
            curl -fsSL "https://download.docker.com/linux/${DOCKER_DISTRO}/gpg" | gpg --dearmor -o /etc/apt/keyrings/docker.gpg || {
                err "下载 Docker GPG 密钥失败"; wait_key; return 1
            }
            chmod a+r /etc/apt/keyrings/docker.gpg
            # 覆盖写入，避免残留错误的 ubuntu 源
            echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${DOCKER_DISTRO} ${DOCKER_CODENAME} stable" > /etc/apt/sources.list.d/docker.list
            ok "已写入 Docker 源: ${DOCKER_DISTRO} ${DOCKER_CODENAME}"
            apt-get update || { err "Docker 源不可用，请检查 /etc/apt/sources.list.d/docker.list"; wait_key; return 1; }
            apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin || {
                err "Docker 安装失败"; wait_key; return 1
            }
        elif [ "$OS_TYPE" = "alpine" ]; then
            apk add --no-cache docker openrc
            rc-update add docker default
        else
            err "不支持的操作系统: ${OS_NAME}, 请手动安装 Docker"; wait_key; return 1
        fi
        svc_start docker
        svc_enable docker
        ok "Docker 安装完成"
    fi

    # ---- Vertex 官方以 Docker 镜像分发，无独立二进制 ----
    if ! command -v docker >/dev/null 2>&1; then
        err "Docker 未就绪，无法安装 Vertex"
        wait_key; return 1
    fi
    if ! docker info >/dev/null 2>&1; then
        warn "Docker 守护进程未运行，正在启动..."
        svc_start docker
        sleep 3
        if ! docker info >/dev/null 2>&1; then
            err "Docker 守护进程启动失败"; wait_key; return 1
        fi
    fi

    print_line
    info "设置Vertex访问端口"
    read -p "    请输入Vertex Web界面端口 (默认: 3000): " VERTEX_PORT
    VERTEX_PORT="${VERTEX_PORT:-3000}"
    if check_port "$VERTEX_PORT"; then
        warn "端口 $VERTEX_PORT 已被占用"
        read -p "    请输入新的端口号: " VERTEX_PORT
        VERTEX_PORT="${VERTEX_PORT:-3000}"
    fi

    # 已存在同名容器则先移除（数据目录保留）
    if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "vertex"; then
        warn "检测到已存在的 vertex 容器，正在移除旧容器（数据保留）..."
        docker rm -f vertex >/dev/null 2>&1
    fi

    mkdir -p "$VERTEX_DATA_DIR"
    # 容器内以 root 运行，755 足够；777 会让任何本地用户都能改配置
    chmod 755 "$VERTEX_DATA_DIR"

    # ---- 自定义登录账号密码 ----
    print_line
    info "设置 Vertex 登录账号（直接回车使用默认值 admin / adminadmin）"
    local VERTEX_USER VERTEX_PASS
    read -p "    请输入用户名 (默认: admin): " VERTEX_USER
    VERTEX_USER="${VERTEX_USER:-admin}"
    read -r -s -p "    请输入密码 (默认: adminadmin，输入不回显): " VERTEX_PASS
    echo
    VERTEX_PASS="${VERTEX_PASS:-adminadmin}"
    ok "登录用户名: ${VERTEX_USER}"

    info "拉取 Vertex 镜像 lswl/vertex:stable（约 250MiB，请耐心等待）..."
    if ! docker pull lswl/vertex:stable; then
        err "镜像拉取失败，请检查网络或 Docker 配置"
        wait_key; return 1
    fi

    info "创建并启动 Vertex 容器..."
    docker run -d \
        --name vertex \
        --restart unless-stopped \
        -p "${VERTEX_PORT}:3000" \
        -v "${VERTEX_DATA_DIR}:/vertex" \
        -e TZ=Asia/Shanghai \
        lswl/vertex:stable || {
        err "容器创建失败"
        docker logs --tail 20 vertex 2>&1
        wait_key; return 1
    }

    info "等待服务就绪..."
    local v_ok=false
    for i in 1 2 3 4 5 6 7 8 9 10; do
        if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "vertex"; then
            v_ok=true; break
        fi
        sleep 2
    done

    if $v_ok; then
        ok "Vertex 容器已启动"
    else
        err "Vertex 容器未能正常运行，最近日志："
        docker logs --tail 30 vertex 2>&1
        wait_key; return 1
    fi

    # ---- 写入自定义账号密码（setting.json 存的是密码的 md5）----
    local V_SETTING="${VERTEX_DATA_DIR}/data/setting.json"
    local waited=0
    while [ ! -f "$V_SETTING" ] && [ $waited -lt 30 ]; do
        sleep 1; waited=$((waited + 1))
    done

    if [ -f "$V_SETTING" ]; then
        local V_HASH
        V_HASH=$(printf '%s' "$VERTEX_PASS" | md5sum | awk '{print $1}')
        cp -f "$V_SETTING" "${V_SETTING}.bak" 2>/dev/null
        printf '{\n  "username": "%s",\n  "password": "%s"\n}\n' "$VERTEX_USER" "$V_HASH" > "$V_SETTING"
        chmod 600 "$V_SETTING"
        info "应用账号密码，重启容器生效..."
        docker restart vertex >/dev/null 2>&1
        sleep 8
        ok "账号密码已写入并生效"
    else
        warn "未找到 setting.json，保留官方默认账号（admin + 随机密码）"
        VERTEX_USER="admin"
        VERTEX_PASS=$(cat "${VERTEX_DATA_DIR}/data/password" 2>/dev/null)
    fi

    local ip_addr
    ip_addr=$(curl -s4 --max-time 8 ifconfig.me 2>/dev/null || curl -s4 --max-time 8 ip.sb 2>/dev/null || echo "你的服务器IP")
    echo
    ok "Vertex 安装完成！"
    echo
    cntr "访问地址: http://${ip_addr}:${VERTEX_PORT}" "$BY"
    cntr "登录用户名: ${VERTEX_USER}" "$BY"
    cntr "登录密码: ${VERTEX_PASS}" "$BY"
    cntr "修改账号: 面板左侧「全局设置 -> 安全设置」" "$BY"
    cntr "容器状态: docker ps | grep vertex" "$BY"
    cntr "查看日志: docker logs -f vertex" "$BY"
    wait_key
}

vertex_restart(){
    clear
    print_title "重启 Vertex"

    if ! command -v docker >/dev/null 2>&1; then
        err "未检测到 Docker，无法重启 Vertex"
        wait_key; return 1
    fi
    if ! docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "vertex"; then
        err "未找到 vertex 容器，请先安装"
        wait_key; return 1
    fi

    local was_running=false
    docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "vertex" && was_running=true
    if $was_running; then
        info "正在重启 vertex 容器..."
    else
        info "vertex 容器未运行，正在启动..."
    fi

    if ! docker restart vertex >/dev/null 2>&1; then
        err "重启失败，最近日志："
        docker logs --tail 20 vertex 2>&1
        wait_key; return 1
    fi

    info "等待服务就绪..."
    local ok_flag=false
    for i in 1 2 3 4 5 6 7 8 9 10; do
        if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "vertex"; then
            ok_flag=true; break
        fi
        sleep 2
    done

    if $ok_flag; then
        ok "Vertex 已重启完成"
        local port
        port=$(docker port vertex 3000/tcp 2>/dev/null | head -1 | awk -F: '{print $NF}')
        [ -n "$port" ] && cntr "访问地址: http://$(curl -s4 --max-time 8 ifconfig.me 2>/dev/null || echo "你的服务器IP"):${port}" "$BY"
    else
        err "容器未能正常运行，最近日志："
        docker logs --tail 30 vertex 2>&1
        wait_key; return 1
    fi

    wait_key
}

vertex_uninstall(){
    clear
    print_title "删除 Vertex"

    # 先停掉容器
    if command -v docker >/dev/null 2>&1 && docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "vertex"; then
        info "停止并移除 vertex 容器..."
        docker rm -f vertex >/dev/null 2>&1 && ok "容器已移除"
    else
        warn "未发现 vertex 容器"
    fi
    # 清理旧版脚本可能残留的二进制与 systemd 单元
    if [ -f /usr/local/bin/vertex ] || [ -f "$(svc_path vertex)" ]; then
        info "清理旧版残留文件..."
        svc_stop vertex; svc_disable vertex
        rm -f -- /usr/local/bin/vertex "$(svc_path vertex)"
        svc_reload
    fi

    info "是否删除Vertex数据目录？"
    read -p "    确认删除数据目录 $VERTEX_DATA_DIR 吗？(y/N): " delete_data

    if [[ "$delete_data" =~ ^[Yy]$ ]]; then
        info "删除Vertex数据目录..."
        if [ -d "$VERTEX_DATA_DIR" ]; then
            rm -rf -- "$VERTEX_DATA_DIR"
            ok "数据目录已删除"
        else
            warn "数据目录不存在"
        fi
    else
        info "已跳过删除数据目录"
    fi

    echo
    info "是否卸载Docker环境？"
    echo "    1. 是，卸载Docker及所有相关组件"
    echo "    2. 否，保留Docker环境"
    read -p "    请选择 (1/2，默认2): " docker_choice

    if [[ "$docker_choice" == "1" ]]; then
        info "开始卸载Docker..."
        case "$OS_TYPE" in
            debian)
                apt-get purge -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
                apt-get autoremove -y
                # 清掉残留源与密钥，否则后续 apt update 会一直访问 docker 源
                rm -f /etc/apt/sources.list.d/docker.list /etc/apt/keyrings/docker.gpg 2>/dev/null || true
                apt-get update >/dev/null 2>&1 || true
                ok "Docker已卸载 (APT)"
                ;;
            alpine)
                apk del --no-cache docker
                ok "Docker已卸载 (Alpine)"
                ;;
            *)
                warn "无法自动卸载Docker，请手动操作"
                ;;
        esac
    else
        info "Docker环境已保留。"
    fi

    ok "Vertex 删除完成！"
    wait_key
}

# ===== Vertex 管理菜单 =====
vertex_menu() {
    while true; do
        clear
        show_submenu_banner "Vertex 管理" "$BM"
        mrow "1" "📦" "安装 Vertex"          ""  "$BC"
        mrow "2" "🔄" "重启 Vertex"          "导入备份后生效"  "$BY"
        mrow "3" "🗑️" "删除 Vertex"          "(可选卸载Docker)"  "$BR"
        mrow2 "0" "◀️" "返回主菜单"           "$W"
        panel "$C"
        # 检测 Vertex 安装状态（Docker 容器方式）
        local vertex_installed=false
        local vertex_running=false
        if command -v docker >/dev/null 2>&1; then
            docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "vertex" && vertex_installed=true
            docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "vertex" && vertex_running=true
        fi
        if $vertex_installed; then
            $vertex_running && step "Vertex: 已安装 ✅ 运行中" || step "Vertex: 已安装 ⏹️ 未运行"
        else
            step "Vertex: 未安装 ❌"
        fi
        echo
        centered_read "请选择 (0-3)" "$BC" choice
        case "$choice" in
            1) vertex_install ;;
            2) vertex_restart ;;
            3) vertex_uninstall ;;
            0) break ;;
            *) err "无效选择，请重新输入"; sleep 1 ;;
        esac
    done
}

# ===== 脚本自动更新 =====
update_script() {
    clear
    print_title "检查脚本更新"
    info "正在检测远程版本..."

    local remote_url="https://raw.githubusercontent.com/Maple-Ling/maple/main/wujie.sh"
    # 更新正在运行的这一份（软链会被解析成真实路径），避免写死 /root
    local local_path
    local_path=$(readlink -f "$0" 2>/dev/null || echo "")
    if [ -z "$local_path" ] || [ ! -f "$local_path" ]; then
        local_path="/root/wujie.sh"
    fi
    local temp_path="/tmp/wujie_update.sh"

    # -f: 404/500 时直接失败，否则会把 HTML 错误页当脚本写下去
    if ! curl -fsSL --max-time 60 "$remote_url" -o "$temp_path"; then
        err "下载失败，请检查网络连接。"
        rm -f -- "$temp_path"
        sleep 2; return
    fi
    # 语法校验: 内容必须是合法 bash，否则拒绝更新
    if ! bash -n "$temp_path" 2>/dev/null; then
        err "远程脚本语法校验失败（可能下载到错误页面），已放弃更新。"
        rm -f -- "$temp_path"
        sleep 2; return
    fi
    if [ ! -s "$temp_path" ]; then
        err "下载内容为空，已放弃更新。"
        rm -f -- "$temp_path"
        sleep 2; return
    fi

    local local_md5
    local_md5=$(md5sum "$local_path" 2>/dev/null | awk '{print $1}')
    local remote_md5
    remote_md5=$(md5sum "$temp_path" | awk '{print $1}')

    if [[ "$local_md5" == "$remote_md5" ]]; then
        ok "当前已是最新版本，无需更新。"
        rm -f -- "$temp_path"; sleep 2
    else
        warn "检测到新版本，正在自动更新并重启..."
        if [ -f "$local_path" ]; then
            cp -f "$local_path" "${local_path}.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null
        fi
        mv -f "$temp_path" "$local_path"
        chmod +x "$local_path"
        ok "更新成功！正在重新载入脚本..."
        sleep 2
        exec "$local_path"
    fi
}

# ============================================================
#  机器性能测试 - 磁盘 IO + 网络上下行 + qB 限速建议
# ============================================================

# 字节/秒 转可读文本
fmt_bw() {
    local bps="${1:-0}"
    if [ "$bps" -ge 1000000000 ]; then
        awk -v v="$bps" 'BEGIN{printf "%.2f GB/s", v/1000000000}'
    elif [ "$bps" -ge 1000000 ]; then
        awk -v v="$bps" 'BEGIN{printf "%.1f MB/s", v/1000000}'
    elif [ "$bps" -ge 1000 ]; then
        awk -v v="$bps" 'BEGIN{printf "%.1f KB/s", v/1000}'
    else
        echo "${bps} B/s"
    fi
}

# 字节/秒 转 Mbps
fmt_mbps() {
    awk -v v="${1:-0}" 'BEGIN{printf "%.0f Mbps", v*8/1000000}'
}

# 找一块可写的测试目录
# ---------- 性能测试辅助 ----------
# 把 dd 输出的 "498 MB/s" 统一转成 字节/秒
dd_rate() {
    local s
    s=$(printf '%s' "$1" | grep -oE '[0-9.]+ *[kKMG]?B/s' | tail -1)
    if [ -z "$s" ]; then echo 0; return 0; fi
    printf '%s' "$s" | awk '{v=$1; u=$2;
        if (u ~ /^GB/) v *= 1e9;
        else if (u ~ /^MB/) v *= 1e6;
        else if (u ~ /^[kK]B/) v *= 1e3;
        printf "%.0f", v}'
}

# 纳秒时间戳；BusyBox date 不支持 %N 时降级到秒
now_ns() {
    local t
    t=$(date +%s%N 2>/dev/null)
    case "$t" in
        ''|*[!0-9]*) echo $(( $(date +%s) * 1000000000 )) ;;
        *) echo "$t" ;;
    esac
}

# 4K 小块并发测速：N 个 dd 同时跑，聚合吞吐
# 参数: 目录 并发数 每个MB read|write 源文件 O_DIRECT参数
bench_par_io() {
    local dir="$1" np="$2" mb="$3" op="$4" src="$5" od="$6"
    local i=1 cnt t0 t1 tot ms pid files="" pids=""
    cnt=$(( mb * 1024 / 4 ))

    t0=$(now_ns)
    while [ "$i" -le "$np" ]; do
        if [ "$op" = "write" ]; then
            files="$files ${dir}/.wj_par_${i}_$$"
            dd if=/dev/zero of="${dir}/.wj_par_${i}_$$" bs=4k count="$cnt" $od 2>/dev/null &
        else
            dd if="$src" of=/dev/null bs=4k count="$cnt" $od 2>/dev/null &
        fi
        pids="$pids $!"
        i=$(( i + 1 ))
    done
    for pid in $pids; do wait "$pid" 2>/dev/null; done
    t1=$(now_ns)

    tot=$(( np * mb * 1024 * 1024 ))
    ms=$(( (t1 - t0) / 1000000 ))
    [ "$ms" -le 0 ] && ms=1
    [ -n "$files" ] && rm -f $files 2>/dev/null
    echo $(( tot * 1000 / ms ))
}

# fio 测真随机 4K，在指定文件上跑，返回 字节/秒
# 文件必须已存在，避免把 256MB 的文件预分配时间算进测速窗口
bench_fio_on() {
    local f="$1" rw="$2" rt="${3:-10}"
    local out b num unit
    out=$(fio --name=wj --filename="$f" --rw="$rw" --bs=4k --iodepth=32 \
            --ioengine=libaio --direct=1 --size=256m --runtime="$rt" --time_based \
            --numjobs=1 --group_reporting 2>/dev/null \
          | grep -m1 -E '^  (read|write):')
    b=$(printf '%s' "$out" | grep -oE 'BW=[0-9.]+[KMG]?iB/s' | head -1)
    if [ -z "$b" ]; then echo 0; return 0; fi
    num=$(printf '%s' "$b" | sed 's/BW=//; s/iB\/s//')
    case "$b" in
        *GiB/s*) unit=1073741824 ;;
        *MiB/s*) unit=1048576 ;;
        *KiB/s*) unit=1024 ;;
        *)       unit=1 ;;
    esac
    awk -v n="$num" -v u="$unit" 'BEGIN{printf "%.0f", n*u}'
}

# fio 测真随机 4K（自建临时文件），返回 字节/秒
bench_fio() {
    local dir="$1" rw="$2"
    local f="${dir}/.wj_fio_$$" r
    r=$(bench_fio_on "$f" "$rw" 10)
    rm -f "$f" 2>/dev/null
    echo "$r"
}

bench_pick_dir() {
    local d
    for d in /pt /root /var/tmp /tmp; do
        if [ -d "$d" ] && [ -w "$d" ]; then
            echo "$d"; return 0
        fi
    done
    echo "/tmp"
}

# 确保 fio 可用：没有就询问是否安装，装不上返回 1（调用方降级）
bench_ensure_fio() {
    command -v fio >/dev/null 2>&1 && return 0

    # 非交互环境问不了，直接降级（设备节点存在不代表能打开，要真开一次）
    if ! { : </dev/tty; } 2>/dev/null; then
        BENCH_NOTE="${BENCH_NOTE:+$BENCH_NOTE；}未装 fio 且无终端可询问，4K 用顺序并发 dd 代替"
        return 1
    fi

    printf '  未检测到 fio（真随机 4K 测试需要，约 3-6MB）。现在安装？[Y/n] ' >&2
    local ans=""
    read -r ans 2>/dev/null </dev/tty || ans="n"
    case "$ans" in
        n|N|no|NO|No)
            BENCH_NOTE="${BENCH_NOTE:+$BENCH_NOTE；}未装 fio（已跳过），4K 用顺序并发 dd 代替"
            return 1 ;;
    esac

    local pm=""
    if command -v apt-get >/dev/null 2>&1; then
        pm="apt-get"
    elif command -v apk >/dev/null 2>&1; then
        pm="apk"
    fi
    if [ -z "$pm" ]; then
        warn "找不到 apt-get / apk，无法自动安装 fio" >&2
        BENCH_NOTE="${BENCH_NOTE:+$BENCH_NOTE；}未装 fio（无包管理器），4K 用顺序并发 dd 代替"
        return 1
    fi

    local log="/tmp/.wj_fio_install.$$.log"
    info "正在安装 fio（$pm）..." >&2
    if [ "$pm" = "apt-get" ]; then
        # 先直接装；软件源索引过期时再更新重试一次
        if ! DEBIAN_FRONTEND=noninteractive apt-get install -y -qq fio >"$log" 2>&1; then
            { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq fio; } >>"$log" 2>&1
        fi
    else
        apk add --no-cache fio >"$log" 2>&1
    fi

    if command -v fio >/dev/null 2>&1; then
        info "fio 安装成功 ($(fio --version 2>/dev/null | head -1))" >&2
        rm -f "$log" 2>/dev/null
        return 0
    fi
    warn "fio 安装失败，日志在 $log" >&2
    BENCH_NOTE="${BENCH_NOTE:+$BENCH_NOTE；}fio 安装失败，4K 用顺序并发 dd 代替"
    return 1
}

# 磁盘测速: 顺序读写 + 4K 随机
bench_disk() {
    local dir size_mb
    dir=$(bench_pick_dir)
    size_mb=512
    BENCH_DIR="$dir"
    BENCH_NOTE=""
    BENCH_METHOD="dd"

    local avail_mb
    avail_mb=$(df -m "$dir" 2>/dev/null | awk 'NR==2{print $4}')
    if [ -n "$avail_mb" ] && [ "$avail_mb" -lt 2048 ]; then
        size_mb=128
    fi

    # 有其他磁盘负载时结果不可信，先告诉用户
    if pgrep -x qbittorrent-nox >/dev/null 2>&1; then
        BENCH_NOTE="qBittorrent 正在运行，实测值会偏低；要准确结果请先暂停所有种子"
        warn "$BENCH_NOTE" >&2
    fi

    local tf="${dir}/.wj_bench_$$"

    # O_DIRECT 在 tmpfs / 部分 overlay 上不可用
    local od_w="oflag=direct" od_r="iflag=direct"
    if ! dd if=/dev/zero of="${tf}.probe" bs=1M count=1 oflag=direct 2>/dev/null; then
        od_w=""; od_r=""
        BENCH_NOTE="${BENCH_NOTE:+$BENCH_NOTE；}该目录不支持 O_DIRECT，结果含页缓存影响，仅供参考"
        info "当前目录不支持 O_DIRECT，已降级为普通 IO" >&2
    fi
    rm -f "${tf}.probe" 2>/dev/null

    local seq_w=0 seq_r=0 ser_w=0 ser_r=0 blk_w=0 blk_r=0 par_w=0 par_r=0
    local out

    info "磁盘顺序写测试 (${size_mb}MB, 1M 块)..." >&2
    out=$(dd if=/dev/zero of="$tf" bs=1M count="$size_mb" $od_w 2>&1 | tail -1)
    seq_w=$(dd_rate "$out")

    if [ -f "$tf" ]; then
        info "磁盘顺序读测试..." >&2
        out=$(dd if="$tf" of=/dev/null bs=1M $od_r 2>&1 | tail -1)
        seq_r=$(dd_rate "$out")
    fi

    # ---- 4K 小块：串行 vs 并发 ----
    # dd 是串行发 I/O 的（队列深度恒为 1），吞吐 = 1/单次延迟，
    # 只能反映延迟，测不出 SSD 的并发能力。所以两个数都给。
    info "4K 小块串行写 (40MB, 队列深度=1)..." >&2
    out=$(dd if=/dev/zero of="${tf}_4k" bs=4k count=10240 $od_w 2>&1 | tail -1)
    ser_w=$(dd_rate "$out")

    if [ -f "${tf}_4k" ]; then
        info "4K 小块串行读 (队列深度=1)..." >&2
        out=$(dd if="${tf}_4k" of=/dev/null bs=4k count=10240 $od_r 2>&1 | tail -1)
        ser_r=$(dd_rate "$out")
    fi
    rm -f "${tf}_4k" 2>/dev/null

    if bench_ensure_fio; then
        info "检测到 fio，用 fio 测真随机 4K (iodepth=32)..." >&2
        blk_w=$(bench_fio "$dir" randwrite)
        blk_r=$(bench_fio "$dir" randread)
        if [ "$blk_w" -gt 0 ] || [ "$blk_r" -gt 0 ]; then
            BENCH_METHOD="fio 随机"
        else
            info "fio 结果为空，回退到并发 dd" >&2
            blk_w=0; blk_r=0
        fi
    fi

    if [ "$blk_w" -le 0 ] && [ "$blk_r" -le 0 ]; then
        BENCH_METHOD="dd 8 路并发"
        info "用 8 路并发 dd 逼近真实队列深度..." >&2
        info "（注意：这是顺序 4K 并发，不是真随机，但能反映并发能力）" >&2
        blk_w=$(bench_par_io "$dir" 8 8 write "" "$od_w")
        if [ -f "$tf" ]; then
            blk_r=$(bench_par_io "$dir" 8 32 read "$tf" "$od_r")
        fi
    fi

    # ---- 并发读写（PT 真实场景）----
    # 下载新种 = 1 路顺序大块写入；做种上传 = 多个种子同时 4K 读。
    # 所以这里用 1 写 + 4 读并发，而不是单读单写。
    local tf_w="${tf}_w"
    local pw="${dir}/.wj_pw_$$"
    local rd_n=4
    local i pf
    local pr_files=""
    if [ -f "$tf" ]; then
        if [ "$BENCH_METHOD" = "fio 随机" ]; then
            info "并发读写测试 (10 秒, 1 路写入 + fio 随机读 iodepth=32)..." >&2
        else
            info "并发读写测试 (10 秒, 1 路写入 + ${rd_n} 路读取, 模拟多种子做种)..." >&2
        fi
        local wcmd
        if command -v timeout >/dev/null 2>&1; then
            wcmd="timeout -s INT 10 dd if=/dev/zero of=$tf_w bs=1M count=$size_mb $od_w"
        else
            wcmd="dd if=/dev/zero of=$tf_w bs=1M count=$size_mb $od_w"
        fi
        if [ "$BENCH_METHOD" = "fio 随机" ]; then
            # 与单项测试用同一方法、同一队列深度，唯一变量是有没有并发写入，
            # 这样算出来的衰减才是真实衰减，而不是两种测法的差异
            local fiof="${dir}/.wj_fio_c_$$"
            dd if=/dev/zero of="$fiof" bs=1M count=256 2>/dev/null
            ( $wcmd 2>&1 | tail -1 > "$pw" ) &
            par_r=$(bench_fio_on "$fiof" randread 10)
            wait
            rm -f "$fiof" 2>/dev/null
        else
            ( $wcmd 2>&1 | tail -1 > "$pw" ) &
            i=1
            while [ "$i" -le "$rd_n" ]; do
                pf="${dir}/.wj_pr_${i}_$$"
                pr_files="$pr_files $pf"
                if command -v timeout >/dev/null 2>&1; then
                    ( timeout -s INT 10 dd if="$tf" of=/dev/null bs=4k $od_r 2>&1 | tail -1 > "$pf" ) &
                else
                    ( dd if="$tf" of=/dev/null bs=4k count=16384 $od_r 2>&1 | tail -1 > "$pf" ) &
                fi
                i=$(( i + 1 ))
            done
            wait
            # 各路读取在同一时间窗口内，速率相加即聚合带宽
            par_r=0
            for pf in $pr_files; do
                par_r=$(( par_r + $(dd_rate "$(cat "$pf" 2>/dev/null)") ))
            done
        fi
        par_w=$(dd_rate "$(cat "$pw" 2>/dev/null)")
    fi

    rm -f "$tf" "$tf_w" "$pw" $pr_files 2>/dev/null

    # 回传: 顺序写 顺序读 串行4K写 串行4K读 并发4K写 并发4K读 并发写 并发读 目录 方式 备注
    echo "${seq_w}|${seq_r}|${ser_w}|${ser_r}|${blk_w}|${blk_r}|${par_w}|${par_r}|${dir}|${BENCH_METHOD}|${BENCH_NOTE}"
}

# 网络测速: 只测 2 轮，取最大值避免 DNS/节点抖动误判
bench_net() {
    local dl=0 ul=0 tmpf="/tmp/.wj_up_$$"
    local i b best v sz got

    # Cloudflare 对 bytes 参数有上限，超过直接 403 只回 1 字节。
    # 所以逐个降级试，并且必须校验真的收到了数据。
    info "下载测速 (预热 + 多档重试)..." >&2
    curl -4 -o /dev/null -s --max-time 3 \
        "https://speed.cloudflare.com/__down?bytes=25000000" 2>/dev/null

    for b in 50000000 25000000 10000000; do
        best=0
        for i in 1 2 3; do
            v=$(curl -4 -o /dev/null -s -w '%{speed_download} %{size_download}' \
                --max-time 30 "https://speed.cloudflare.com/__down?bytes=$b" 2>/dev/null)
            sz=$(printf '%s' "$v" | awk '{print $2}')
            got=$(printf '%s' "$v" | awk '{print $1}')
            got=${got%%.*}
            [ -z "$got" ] && got=0
            # 只收到几字节说明被拒绝，这个数不能用
            if [ -n "$sz" ] && [ "$sz" -gt 1000000 ] && [ "$got" -gt "$best" ]; then
                best=$got
            fi
        done
        if [ "$best" -gt 0 ]; then
            dl=$best
            break
        fi
        info "  ${b} 字节档不可用，降级重试..." >&2
    done

    info "上传测速..." >&2
    dd if=/dev/zero of="$tmpf" bs=1M count=50 2>/dev/null
    best=0
    for i in 1 2 3; do
        v=$(curl -4 -o /dev/null -s -w '%{speed_upload} %{size_download}' --max-time 40 \
            -X POST --data-binary @"$tmpf" "https://speed.cloudflare.com/__up" 2>/dev/null)
        got=$(printf '%s' "$v" | awk '{print $1}')
        got=${got%%.*}
        [ -z "$got" ] && got=0
        [ "$got" -gt "$best" ] && best=$got
    done
    ul=$best
    rm -f "$tmpf" 2>/dev/null

    echo "${dl}|${ul}"
}

# 延迟测试
bench_latency() {
    # 多目标取丢包最少的那个，并记录各目标的延迟/丢包明细
    local h out avg loss best_avg="" best_loss=999 detail=""
    for h in 1.1.1.1 9.9.9.9 8.8.8.8; do
        out=$(ping -c 5 -W 2 "$h" 2>/dev/null)
        [ -z "$out" ] && continue
        avg=$(printf '%s' "$out" | awk -F'/' '/rtt|round-trip/ {print $5; exit}')
        loss=$(printf '%s' "$out" | grep -oE '[0-9]+% packet loss' | awk '{print $1+0}')
        [ -z "$avg" ] && continue
        [ -z "$loss" ] && loss=0
        detail="${detail}${h} ${avg}ms/${loss}%  "
        if [ "$loss" -lt "$best_loss" ]; then
            best_loss=$loss
            best_avg=$avg
        fi
    done
    # 通过返回值回传，避免子 shell 拿不到全局变量
    echo "${best_avg:-0}|${detail}"
}

# 主测试入口
speed_test() {
    clear
    show_submenu_banner "机器性能测试" "$BY"
    step "测磁盘真实 IO 与网络上下行，并给出 qB 限速建议"
    echo

    if [ "$EUID" -ne 0 ]; then
        err "需要 root 权限才能准确测磁盘 IO"
        wait_key; return 1
    fi

    local disk_res net_res lat
    disk_res=$(bench_disk)
    local seq_w seq_r ser_w ser_r blk_w blk_r par_w par_r
    local b_dir b_method b_note
    IFS='|' read -r seq_w seq_r ser_w ser_r blk_w blk_r par_w par_r \
        b_dir b_method b_note <<< "$disk_res"

    net_res=$(bench_net)
    local dl ul
    IFS='|' read -r dl ul <<< "$net_res"

    local lat_res lat_detail
    lat_res=$(bench_latency)
    IFS='|' read -r lat lat_detail <<< "$lat_res"

    # ================= 结果展示 =================
    echo
    print_line
    print_title "测试结果"

    step "测试目录: ${b_dir:-未知}    测试方式: ${b_method:-dd}"
    [ -n "${b_note:-}" ] && warn "$b_note"
    echo

    cntr "【 磁盘 IO - 顺序大块 (1M) 】" "$BC"
    step "顺序写入:   $(fmt_bw "$seq_w")   ($(fmt_mbps "$seq_w"))"
    step "顺序读取:   $(fmt_bw "$seq_r")   ($(fmt_mbps "$seq_r"))"
    echo

    cntr "【 磁盘 IO - 4K 小块 】队列深度决定一切" "$BM"
    step "串行写(队列=1): $(fmt_bw "$ser_w")   ($(fmt_mbps "$ser_w"))   $(( ser_w / 4096 )) IOPS"
    step "串行读(队列=1): $(fmt_bw "$ser_r")   ($(fmt_mbps "$ser_r"))   $(( ser_r / 4096 )) IOPS"
    step "并发写(队列>1): $(fmt_bw "$blk_w")   ($(fmt_mbps "$blk_w"))   $(( blk_w / 4096 )) IOPS"
    step "并发读(队列>1): $(fmt_bw "$blk_r")   ($(fmt_mbps "$blk_r"))   $(( blk_r / 4096 )) IOPS"
    if [ "$ser_r" -gt 0 ] && [ "$blk_r" -gt 0 ]; then
        local gain=$(( blk_r * 100 / ser_r - 100 ))
        [ "$gain" -gt 0 ] && step "并发带来的读提升: +${gain}%（单线程 dd 严重低估了这块盘）"
    fi
    echo

    cntr "【 磁盘 IO - 并发读写 】PT 真实场景" "$BM"
    step "4K 读(做种上传): $(fmt_bw "$par_r")   ($(fmt_mbps "$par_r"))"
    step "1M 写(下载写入): $(fmt_bw "$par_w")   ($(fmt_mbps "$par_w"))"
    if [ "$blk_r" -gt 0 ] && [ "$par_r" -gt 0 ]; then
        local decay=$(( (blk_r - par_r) * 100 / blk_r ))
        if [ "$decay" -gt 0 ]; then
            step "并发衰减: 4K 读下降 ${decay}%（读写互抢带宽）"
        elif [ "$decay" -lt 0 ]; then
            step "并发读高于单项读 +$(( -decay ))%，单项测值受干扰偏低"
        fi
        [ "$decay" -eq 0 ] && step "并发读与单项读持平"
    fi
    echo

    cntr "【 网络 】" "$BC"
    step "下载:       $(fmt_bw "$dl")   ($(fmt_mbps "$dl"))"
    step "上传:       $(fmt_bw "$ul")   ($(fmt_mbps "$ul"))"
    step "延迟:       ${lat} ms"
    [ -n "${lat_detail:-}" ] && step "各目标:     ${lat_detail}"
    echo

    # ================= 限速建议 =================
    # PT 刷流是下载+上传同时进行的，必须用并发测试数据：
    #   上传做种 -> 吃 并发 4K 读 (par_r)
    #   下载新种 -> 吃 并发 1M 写 (par_w)
    # 两者已在同一时刻测得，不会重复计算磁盘带宽
    # 若并发数据缺失，回退到单项值
    [ "$par_r" -le 0 ] && par_r=$blk_r
    [ "$par_w" -le 0 ] && par_w=$blk_w

    local up_limit down_limit

    local disk_up_cap=$(( par_r * 70 / 100 ))
    local net_up_cap=$(( ul * 85 / 100 ))
    up_limit=$disk_up_cap
    [ "$net_up_cap" -lt "$up_limit" ] && up_limit=$net_up_cap
    [ "$up_limit" -le 0 ] && up_limit=$(( 10 * 1000000 ))

    local disk_down_cap=$(( par_w * 60 / 100 ))
    local net_down_cap=$(( dl * 85 / 100 ))
    down_limit=$disk_down_cap
    [ "$net_down_cap" -lt "$down_limit" ] && down_limit=$net_down_cap
    [ "$down_limit" -le 0 ] && down_limit=$(( 20 * 1000000 ))

    local up_mb down_mb mid_up_mb mid_down_mb
    local ag_up_mb ag_down_mb

    up_mb=$(( up_limit * 60 / 100 / 1000000 ))
    down_mb=$(( down_limit * 60 / 100 / 1000000 ))
    [ "$up_mb" -lt 5 ] && up_mb=5
    [ "$down_mb" -lt 5 ] && down_mb=5

    mid_up_mb=$(( up_limit * 85 / 100 / 1000000 ))
    mid_down_mb=$(( down_limit * 85 / 100 / 1000000 ))
    [ "$mid_up_mb" -lt 8 ] && mid_up_mb=8
    [ "$mid_down_mb" -lt 8 ] && mid_down_mb=8

    ag_up_mb=$(( par_r * 95 / 100 / 1000000 ))
    ag_down_mb=$(( par_w * 90 / 100 / 1000000 ))
    local ag_up_net=$(( ul * 95 / 100 / 1000000 ))
    local ag_down_net=$(( dl * 95 / 100 / 1000000 ))
    [ "$ag_up_net" -lt "$ag_up_mb" ] && ag_up_mb=$ag_up_net
    [ "$ag_down_net" -lt "$ag_down_mb" ] && ag_down_mb=$ag_down_net
    [ "$ag_up_mb" -lt 10 ] && ag_up_mb=10
    [ "$ag_down_mb" -lt 10 ] && ag_down_mb=10

    print_line
    print_title "qBittorrent 限速建议"

    cntr "【 保守 】 稳如老狗，不卡 IO" "$BG"
    step "上传 $(fmt_bw $((up_mb*1000000)))  |  下载 $(fmt_bw $((down_mb*1000000)))"
    echo
    cntr "【 中等 】 日常推荐" "$BC"
    step "上传 $(fmt_bw $((mid_up_mb*1000000)))  |  下载 $(fmt_bw $((mid_down_mb*1000000)))"
    echo
    cntr "【 激进 】 贴磁盘极限，可能 IO 排队" "$BY"
    step "上传 $(fmt_bw $((ag_up_mb*1000000)))  |  下载 $(fmt_bw $((ag_down_mb*1000000)))"
    echo

    # ================= 诊断 =================
    print_line
    cntr "【 瓶颈诊断 】" "$BM"

    local par_total=$(( par_r + par_w ))
    step "并发读写合计: $(fmt_bw "$par_total")"

    if [ "$blk_r" -gt 0 ] && [ "$seq_w" -gt 0 ]; then
        local ratio=$(( blk_r * 100 / seq_w ))
        if [ "$ratio" -lt 10 ]; then
            step "4K 并发读仅为顺序写的 ${ratio}%，小 IO 是主要瓶颈"
        elif [ "$ratio" -lt 30 ]; then
            step "4K 并发读为顺序写的 ${ratio}%，小 IO 偏弱，建议保守限速"
        else
            step "4K 并发读为顺序写的 ${ratio}%，磁盘 IO 尚可"
        fi
    fi

    if [ "$blk_r" -gt 0 ] && [ "$par_r" -gt 0 ]; then
        local decay2=$(( (blk_r - par_r) * 100 / blk_r ))
        if [ "$decay2" -ge 30 ]; then
            step "并发衰减严重（4K 读下降 ${decay2}%），读写互相抢带宽，必须降速"
        elif [ "$decay2" -ge 10 ]; then
            step "并发衰减明显（4K 读下降 ${decay2}%），建议保守档"
        elif [ "$decay2" -gt 0 ]; then
            step "并发衰减较小（4K 读下降 ${decay2}%），读写互扰不严重"
        elif [ "$decay2" -eq 0 ]; then
            step "并发读与单项读持平，读写互不干扰"
        else
            step "并发读反而高于单项读（+$(( -decay2 ))%），说明单项测值偏低"
            step "  通常是测单项时被其他 IO 干扰，建议暂停 qB 后重测"
        fi
    fi

    if [ "$par_r" -gt 0 ] && [ "$ul" -gt 0 ]; then
        if [ "$par_r" -lt "$ul" ]; then
            step "磁盘 4K 读($(fmt_bw "$par_r")) < 网络上传($(fmt_bw "$ul"))，磁盘是上传瓶颈"
        else
            step "网络上传($(fmt_bw "$ul")) < 磁盘 4K 读($(fmt_bw "$par_r"))，网络是上传瓶颈"
        fi
    fi
    if [ "$par_w" -gt 0 ] && [ "$dl" -gt 0 ]; then
        if [ "$par_w" -lt "$dl" ]; then
            step "磁盘 1M 写($(fmt_bw "$par_w")) < 网络下载($(fmt_bw "$dl"))，磁盘是下载瓶颈"
        else
            step "网络下载($(fmt_bw "$dl")) < 磁盘 1M 写($(fmt_bw "$par_w"))，网络是下载瓶颈"
        fi
    fi

    if [ "$ul" -gt 0 ] && [ "$dl" -gt 0 ]; then
        local nr=$(( ul * 100 / dl ))
        if [ "$nr" -lt 30 ]; then
            step "上传/下载 不对称（上传仅为下载的 ${nr}%），做种上传是弱项"
        fi
    fi

    if [ "$blk_r" -gt 0 ] && [ "$blk_r" -lt 50000000 ]; then
        step "4K 并发读低于 50MB/s，做种数量多时必然 IO 排队"
    fi
    if [ "$dl" -gt 0 ] && [ "$dl" -lt 100000000 ]; then
        step "下载低于 100MB/s，未跑满千兆，检查线路/DNS"
    fi

    echo
    info "PT 下载上传同时进行，以上数值已考虑并发互抢"

    # ---- 一键写入 qBittorrent ----
    # 坑：WebUI「全局速率限制」输入框单位是 KiB/s，上面显示的是 MB/s，
    # 手抄会差 1024 倍（想填 25MB/s 却填 25，实际只有 25KiB/s）。所以直接写入。
    if ! pgrep -x qbittorrent-nox >/dev/null 2>&1; then
        warn "未检测到运行中的 qBittorrent，无法自动写入"
        info "手动设置: qBittorrent → 设置 → 连接 → 全局速率限制"
        info "换算: KiB/s = MB/s × 1024（例如 25 MB/s 应填 25600）"
        wait_key
        return 0
    fi

    print_line
    cntr "选择一档写入 qBittorrent" "$BC"
    echo "    1. 保守   上传 $(fmt_bw $((up_mb*1000000)))   下载 $(fmt_bw $((down_mb*1000000)))"
    echo "    2. 中等   上传 $(fmt_bw $((mid_up_mb*1000000)))   下载 $(fmt_bw $((mid_down_mb*1000000)))"
    echo "    3. 激进   上传 $(fmt_bw $((ag_up_mb*1000000)))   下载 $(fmt_bw $((ag_down_mb*1000000)))"
    echo "    4. 不限速（清空限制）"
    echo "    0. 不写入"
    local pick=""
    printf '  请输入 [0-4]: '
    read -r pick 2>/dev/null </dev/tty || pick="0"
    case "$pick" in
        1) qb_apply_limit "保守" $((up_mb*1000000))     $((down_mb*1000000)) ;;
        2) qb_apply_limit "中等" $((mid_up_mb*1000000)) $((mid_down_mb*1000000)) ;;
        3) qb_apply_limit "激进" $((ag_up_mb*1000000))  $((ag_down_mb*1000000)) ;;
        4) qb_apply_limit "不限速" 0 0 ;;
        *) step "已取消，未改动 qB 设置" ;;
    esac

    wait_key
}

# ============================================================
#  把限速写入 qBittorrent
#  参数单位：字节/秒（与 qB API 一致）
#  配置文件里 Connection\Global*Limit 用 KiB/s，两者差 1024 倍
# ============================================================
qb_apply_limit() {
    local tier="$1" up_bps="$2" down_bps="$3"

    # 先归一到 KiB/s 再回算字节：qB 内部按 KiB 存，
    # 非 1024 整数倍的值会被取整，回读校验必然对不上
    local up_kib=$(( up_bps / 1024 ))
    local down_kib=$(( down_bps / 1024 ))
    [ "$up_bps" -eq 0 ] && up_kib=0
    [ "$down_bps" -eq 0 ] && down_kib=0
    up_bps=$(( up_kib * 1024 ))
    down_bps=$(( down_kib * 1024 ))

    echo
    print_line
    print_title "写入 qBittorrent 限速"
    step "档位: ${tier}"

    # 改动前先显示当前值。有的机器限速是特意设的（例如节点机怕 qB 抢
    # VLESS 带宽），不看一眼就覆盖会把它冲掉，事后很难想起来原值是多少。
    if [ -f "$QB_CONF" ]; then
        local cur_dl cur_up
        cur_dl=$(sed -n 's/^Connection\\GlobalDLLimit=\([0-9]*\).*/\1/p' "$QB_CONF" 2>/dev/null | head -1)
        cur_up=$(sed -n 's/^Connection\\GlobalUPLimit=\([0-9]*\).*/\1/p' "$QB_CONF" 2>/dev/null | head -1)
        cur_dl=${cur_dl:-0}
        cur_up=${cur_up:-0}
        if [ "$cur_dl" -eq 0 ] && [ "$cur_up" -eq 0 ]; then
            step "当前: 不限速"
        else
            step "当前: 上传 $(awk -v v="$cur_up" 'BEGIN{printf "%.1f", v/1024}') MiB/s   下载 $(awk -v v="$cur_dl" 'BEGIN{printf "%.1f", v/1024}') MiB/s"
        fi
    fi

    local up_mib down_mib
    up_mib=$(awk -v v="$up_kib" 'BEGIN{printf "%.1f", v/1024}')
    down_mib=$(awk -v v="$down_kib" 'BEGIN{printf "%.1f", v/1024}')
    if [ "$up_kib" -eq 0 ]; then
        step "上传: 不限速"
    else
        step "上传: ${up_mib} MiB/s   (WebUI 填 ${up_kib})"
    fi
    if [ "$down_kib" -eq 0 ]; then
        step "下载: 不限速"
    else
        step "下载: ${down_mib} MiB/s   (WebUI 填 ${down_kib})"
    fi
    echo

    # 备份用固定名且只存一份：保留"第一次写入前"的原始状态，
    # 否则每写一次生成一个文件，回滚时反而不知道该退到哪一份
    local bak="${QB_CONF}.bak.limit"
    if [ -f "$QB_CONF" ] && [ ! -f "$bak" ]; then
        if cp -a "$QB_CONF" "$bak" 2>/dev/null; then
            step "已备份原始配置: $bak"
        else
            bak=""
            warn "配置备份失败，继续写入"
        fi
    elif [ -f "$bak" ]; then
        step "已有原始配置备份: $bak"
    fi

    qb_login
    local ver
    ver=$(curl -s --max-time 6 -b "$COOKIE" -H "Referer: ${QB_URL}/" "$QB_URL/api/v2/app/version" 2>/dev/null)
    if [ -z "$ver" ]; then
        err "qB WebUI 登录失败，未写入任何内容"
        return 1
    fi

    if ! command -v python3 >/dev/null 2>&1; then
        err "缺少 python3，无法下发参数"
        return 1
    fi

    local json code
    json=$(python3 -c "import json;print(json.dumps({'dl_limit':$down_bps,'up_limit':$up_bps}))")
    code=$(curl -s --max-time 12 -b "$COOKIE" -H "Referer: ${QB_URL}/" \
        --data-urlencode "json=$json" \
        "$QB_URL/api/v2/app/setPreferences" -o /dev/null -w '%{http_code}' 2>/dev/null)

    if [ "$code" != "200" ]; then
        err "写入失败 (HTTP ${code:-无响应})"
        [ -n "$bak" ] && info "可回滚: cp -a '$bak' '$QB_CONF'"
        return 1
    fi

    # 回读验证：HTTP 200 不代表真的生效
    sleep 1
    local got gdl gup
    got=$(curl -s --max-time 8 -b "$COOKIE" -H "Referer: ${QB_URL}/" \
        "$QB_URL/api/v2/app/preferences" 2>/dev/null \
        | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('dl_limit',-1),d.get('up_limit',-1))" 2>/dev/null)
    read -r gdl gup <<< "$got"

    step "回读: 上传 ${gup:-?} B/s   下载 ${gdl:-?} B/s"
    if [ "${gdl:-x}" = "$down_bps" ] && [ "${gup:-x}" = "$up_bps" ]; then
        ok "已生效 (qB ${ver})"
        [ -n "$bak" ] && info "回滚: cp -a '$bak' '$QB_CONF' 后重启 qB"
    else
        warn "回读值与写入值不一致，请到 WebUI 设置→连接 确认"
        [ -n "$bak" ] && info "回滚: cp -a '$bak' '$QB_CONF' 后重启 qB"
    fi
    return 0
}

# ============================================================
#  系统信息
# ============================================================
sys_status() {
    clear
    show_submenu_banner "系统状态" "$BG"

    local cpu_count mem_total mem_avail mem_used mem_pct load
    local disk_total disk_avail disk_pct

    cpu_count=$(nproc)
    mem_total=$(free -m | awk '/Mem:/ {print $2}')
    mem_avail=$(free -m | awk '/Mem:/ {print $7}')
    mem_used=$((mem_total - mem_avail))
    mem_pct=$((mem_used * 100 / mem_total))
    load=$(cat /proc/loadavg | awk '{print $1, $2, $3}')

    disk_total=$(df -m / | awk 'NR==2 {print $2}')
    disk_avail=$(df -m / | awk 'NR==2 {print $4}')
    disk_pct=$(df -h / | awk 'NR==2 {print $5}' | tr -d '%')

    echo
    step "CPU: ${cpu_count}核"
    step "内存: ${mem_used}MB / ${mem_total}MB  (${mem_pct}%)"
    step "负载: ${load}"
    step "磁盘 (/): 可用 ${disk_avail}MB / 使用率 ${disk_pct}%"

    echo
    info "网络参数:"
    local rmem wmem cc qdisc
    rmem=$(sysctl -n net.core.rmem_max 2>/dev/null || echo "N/A")
    wmem=$(sysctl -n net.core.wmem_max 2>/dev/null || echo "N/A")
    cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "N/A")
    qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "N/A")
    step "rmem_max: ${rmem}"
    step "wmem_max: ${wmem}"
    step "拥塞控制: ${cc}"
    step "队列算法: ${qdisc}"

    echo
    if sysctl -n net.netfilter.nf_conntrack_max >/dev/null 2>&1; then
        local ct_used ct_max
        ct_used=$(cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || echo "?")
        ct_max=$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo "?")
        step "Conntrack: ${ct_used} / ${ct_max}"
    else
        warn "Conntrack 不可用（可能未启用 conntrack 模块）"
    fi

    echo
    info "运行中服务:"
    if [ "$INIT" = "systemd" ]; then
        # 检测 qB — 先查 systemd 服务，再查进程，再查 Docker 容器
        local qb_found=false
        svc_is_active qbittorrent-nox && qb_found=true
        if ! $qb_found && command -v docker >/dev/null 2>&1; then
            docker ps --format '{{.Names}}' 2>/dev/null | grep -qi "qbittorrent\|qb" && qb_found=true
        fi
        if ! $qb_found; then
            pgrep -f "qbittorrent-nox" >/dev/null 2>&1 && qb_found=true
        fi
        $qb_found && ok "qbittorrent-nox: 运行中" || step "qbittorrent-nox: 未运行"

        # 检测 Vertex — Docker 容器方式
        local vertex_found=false
        if command -v docker >/dev/null 2>&1; then
            docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "vertex" && vertex_found=true
        fi
        $vertex_found && ok "vertex: 运行中" || step "vertex: 未运行"

        # 检测 Docker
        svc_is_active docker && ok "docker: 运行中" || step "docker: 未运行"
    fi

    echo
    step "操作系统: ${OS_NAME} | 架构: ${ARCH} | 初始化: ${INIT}"
    wait_key
}

# ============================================================
#  qBittorrent 管理菜单
# ============================================================
qb_menu(){
    while true; do
        clear
        show_submenu_banner "qBittorrent 管理" "$BM"
        mrow "1" "⚙️"  "安装 + 优化"          "自动适配硬件"       "$BG"
        mrow "2" "▶️"  "启动"                 "systemctl start"    "$BG"
        mrow "3" "⏹️"  "停止"                 "systemctl stop"     "$BR"
        mrow "4" "🔄"  "重启"                 "restart"            "$BC"
        mrow "5" "💾"  "备份种子"             "BT_backup"          "$BY"
        mrow "6" "📂"  "恢复种子"             "从备份恢复"         "$BY"
        mrow "7" "❌"  "卸载"                 "彻底删除"           "$BR"
        mrow2 "0" "◀️" "返回主菜单"            "$W"
        panel "$C"
        # 检测 qB 安装状态
        local qb_installed=false
        [ -f "$QB_BIN" ] && qb_installed=true
        if $qb_installed; then
            local qb_running=false
            svc_is_active qbittorrent-nox 2>/dev/null && qb_running=true
            if ! $qb_running && command -v docker >/dev/null 2>&1; then
                docker ps --format '{{.Names}}' 2>/dev/null | grep -qi "qbittorrent\|qb" && qb_running=true
            fi
            if ! $qb_running; then
                pgrep -f "qbittorrent-nox" >/dev/null 2>&1 && qb_running=true
            fi
            $qb_running && step "qBittorrent: 已安装 ✅ 运行中" || step "qBittorrent: 已安装 ⏹️ 未运行"
        else
            step "qBittorrent: 未安装 ❌"
        fi
        echo
        centered_read "请选择 (0-7)" "$BC" choice
        case "$choice" in
            1) qb_install ;;
            2) qb_start ;;
            3) qb_stop ;;
            4) qb_restart ;;
            5) qb_backup ;;
            6) qb_restore ;;
            7) qb_uninstall ;;
            0) break ;;
            *) err "无效选择，请重新输入"; sleep 1 ;;
        esac
    done
}

# ============================================================
#  脚本目录 & 聚合脚本 (yuju / 科技lion / 哨兵 / DD重装 / 节点管理)
# ============================================================
run_yuju_toolbox() {
    clear; print_title "运行 yuju 工具箱"
    info "正在下载并运行 yuju 工具箱..."
    local temp_dir="/tmp/yuju_install"; mkdir -p "$temp_dir"; cd "$temp_dir" || return
    curl -sS -O https://raw.githubusercontent.com/yuju520/YujuToolBox/main/yuju.sh
    chmod +x yuju.sh; ./yuju.sh; cd - >/dev/null; wait_key
}
run_kejilion_toolbox() {
    clear; print_title "运行 科技lion 工具箱"
    info "正在下载并运行 科技lion 工具箱..."
    local temp_dir="/tmp/kejilion_install"; mkdir -p "$temp_dir"; cd "$temp_dir" || return
    curl -sS -O https://raw.githubusercontent.com/kejilion/sh/main/kejilion.sh
    chmod +x kejilion.sh; ./kejilion.sh; cd - >/dev/null; wait_key
}
run_ipsentinel_toolbox() {
    clear; print_title "运行 哨兵洗白ip养护"
    info "正在下载并运行 哨兵洗白ip养护..."
    local temp_dir="/tmp/install_install"; mkdir -p "$temp_dir"; cd "$temp_dir" || return
    curl -sS -O https://raw.githubusercontent.com/hotyue/IP-Sentinel/main/core/install.sh
    chmod +x install.sh; ./install.sh; cd - >/dev/null; wait_key
}

run_reinstall_interactive() {
    clear
    print_title "LeitboGi0ro 全能系统重装 (DD)"
    echo "请选择要安装的系统大类:"
    echo "1. Debian (7-13)"
    echo "2. Ubuntu (20.04, 22.04, 24.04)"
    echo "3. CentOS (7, 8, 9-stream)"
    echo "4. Alpine (3.16-3.18, edge)"
    echo "5. Windows (10, 11, 2012, 2016, 2019, 2022)"
    echo "6. Kali (rolling, dev, experimental)"
    read -p "请输入序号 (1-6, 默认1): " sys_num
    case $sys_num in
        2) os_type="ubuntu" ;; 3) os_type="centos" ;; 4) os_type="alpine" ;;
        5) os_type="windows" ;; 6) os_type="kali" ;; *) os_type="debian" ;;
    esac
    echo -e "\n${BY}提示: 直接回车将使用推荐版本${K}"
    case $os_type in
        debian)  default_ver="12";  read -p "请输入 Debian 版本 (7-13, 默认 $default_ver): " input_ver ;;
        ubuntu)  default_ver="22.04"; read -p "请输入 Ubuntu 版本 (20.04/22.04/24.04, 默认 $default_ver): " input_ver ;;
        centos)  default_ver="9-stream"; read -p "请输入 CentOS 版本 (7/8/9-stream, 默认 $default_ver): " input_ver ;;
        alpine)  default_ver="edge"; read -p "请输入 Alpine 版本 (3.16-3.18/edge, 默认 $default_ver): " input_ver ;;
        windows) default_ver="2022"; read -p "请输入 Windows 版本 (10/11/2012-2022, 默认 $default_ver): " input_ver ;;
        kali)    default_ver="rolling"; read -p "请输入 Kali 版本 (rolling/dev/experimental, 默认 $default_ver): " input_ver ;;
        *)       os_ver="12" ;;
    esac
    os_ver=${input_ver:-$default_ver}
    local lang_param=""
    if [[ "$os_type" == "windows" ]]; then
        default_port="3389"; default_pwd="Teddysun.com"
        user_name="Administrator"; conn_type="RDP (远程桌面)"
        echo -e "\n请设置 Windows 语言 (cn: 简体中文, en: 英文, jp: 日文)"
        read -p "请输入语言代码 (默认 cn): " win_lang
        win_lang=${win_lang:-cn}; lang_param="-lang $win_lang"
    else
        default_port="22"; default_pwd="LeitboGi0ro"
        user_name="root"; conn_type="SSH"
    fi
    echo ""
    read -p "请输入 $conn_type 端口 (默认 $default_port): " ssh_port
    ssh_port=${ssh_port:-$default_port}
    read -r -s -p "请输入新密码 (默认 $default_pwd，输入不回显): " ssh_pwd
    echo
    ssh_pwd=${ssh_pwd:-$default_pwd}
    if [ "$ssh_pwd" = "$default_pwd" ]; then
        warn "正在使用公开的默认密码（$default_pwd），重装后请立即修改！"
    fi
    echo -e "\n--- 待执行配置 ---"
    echo -e "安装系统: ${BC}$os_type $os_ver${K}"
    [[ "$os_type" == "windows" ]] && echo -e "系统语言: ${BC}$win_lang${K}"
    echo -e "登录用户: ${BG}$user_name${K}"
    echo -e "连接端口: ${BC}$ssh_port${K}"
    echo -e "系统密码: ${BC}$ssh_pwd${K}"
    print_line
    read -p "确认无误并开始重装吗？(y/N): " confirm
    [[ ! "$confirm" =~ ^[Yy]$ ]] && return
    info "正在检查环境并下载脚本..."
    if command -v apt-get >/dev/null 2>&1; then apt-get update && apt-get install wget curl -y
    elif command -v apk >/dev/null 2>&1; then apk add --no-cache wget curl
    fi
    wget --no-check-certificate -qO InstallNET.sh 'https://raw.githubusercontent.com/leitbogioro/Tools/master/Linux_reinstall/InstallNET.sh'
    chmod a+x InstallNET.sh
    ok "脚本启动成功。请等待系统断开并开始 DD 安装。"
    sleep 3
    echo -e "${BY}====== 开始执行DD系统重装配置 ======${K}"
    echo -e "${BC}以下将显示DD配置脚本的输出：${K}"
    print_line
    bash InstallNET.sh -${os_type} "${os_ver}" -port "${ssh_port}" -pwd "${ssh_pwd}" ${lang_param}
    print_line; echo
    echo "========================================"
    echo -e "${BG} DD 配置脚本已执行完毕 ${K}"
    echo "========================================"
    echo
    echo -e "${BY}重要提示：${K}"
    echo -e "1. 请仔细检查上方输出，确认配置信息无误。"
    echo -e "2. 如果配置成功，通常需要 ${BC}重启系统${K} 以启动真正的DD安装流程。"
    echo -e "3. 如果看到错误信息，请根据提示解决后再试。"
    echo
    echo -e "按下 ${BG}回车键${K} 将完全退出本优化脚本，之后您可以自行执行 'reboot' 重启。"
    echo -e "（此举是为了避免自动跳回主菜单，覆盖上面的重要信息）"
    echo
    read -p "按回车键退出..." </dev/tty
    exit 0
}

# ===== 节点管理一键安装 =====
run_warp_go() {
    clear; print_title "运行 WARP-GO"
    info "正在下载并运行 WARP-GO 脚本..."
    wget -N https://gitlab.com/fscarmen/warp/-/raw/main/menu.sh && bash menu.sh; wait_key
}
run_3x_ui() {
    clear; print_title "运行 3x-ui (v2.3.11)"
    bash <(curl -Ls https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh) v2.3.11; wait_key
}
run_vaxilu_xui() {
    clear; print_title "运行 官方 x-ui"
    bash <(curl -Ls https://raw.githubusercontent.com/vaxilu/x-ui/master/install.sh); wait_key
}
run_franz_xui() {
    clear; print_title "运行 FranzKafkaYu 版 x-ui"
    bash <(curl -Ls https://raw.githubusercontent.com/FranzKafkaYu/x-ui/956bf85bbac978d56c0e319c5fac2d6db7df9564/install.sh); wait_key
}
run_alpine_xui() {
    clear; print_title "运行 Alpine x-ui"
    info "正在安装依赖并启动脚本..."
    apk add curl && apk add bash && bash <(curl -Ls https://raw.githubusercontent.com/Lynn-Becky/Alpine-x-ui/main/alpine-xui.sh); wait_key
}
run_hy2_full() {
    clear; print_title "安装 Hysteria2"
    info "正在下载安装脚本..."
    wget -N --no-check-certificate https://raw.githubusercontent.com/flame1ce/hysteria2-install/main/hysteria2-install-main/hy2/hysteria.sh && bash hysteria.sh
    info "正在配置自启动并启动服务..."
    svc_enable hysteria-server
    svc_start hysteria-server
    if svc_is_active hysteria-server; then
        ok "Hysteria2 已安装并启动。"
    else
        warn "Hysteria2 服务未处于运行状态，请检查安装脚本输出。"
    fi
    wait_key
}
run_fscarmen_singbox() {
    clear; print_title "运行 fscarmen 版 sing-box"
    bash <(wget -qO- https://raw.githubusercontent.com/fscarmen/sing-box/main/sing-box.sh); wait_key
}
run_233boy_singbox() {
    clear; print_title "运行 233boy 版 sing-box"
    bash <(wget -qO- https://github.com/233boy/sing-box/raw/main/install.sh); wait_key
}
run_sublinkx_install() {
    clear; print_title "安装 sublinkX"
    info "正在下载并运行 sublinkX 安装脚本..."
    curl -fsSL -H "Cache-Control: no-cache" -H "Pragma: no-cache" https://raw.githubusercontent.com/gooaclok819/sublinkX/main/install.sh | bash; wait_key
}

# ===== 脚本目录菜单 =====
script_directory_menu() {
    while true; do
        clear
        show_submenu_banner "脚本目录" "$BG"
        mrow "1" "🧰" "yuju 工具箱"            "多功能运维"         "$BG"
        mrow "2" "🦁" "科技lion 工具箱"         "Lion 全家桶"        "$BR"
        mrow "3" "🛡️" "哨兵洗白ip养护"          "IP保护"             "$BC"
        mrow "4" "💿" "系统重装"                "Debian/Win/Alpine等" "$BM"
        mrow "5" "🔗" "节点管理"                "x-ui/sb/Hy2/WARP"   "$BG"
        mrow "6" "🔄" "sublinkX 安装"           "订阅转换"           "$BY"
        mrow2 "0" "◀️" "返回主菜单"              "$W"
        panel "$C"
        centered_read "请选择 (0-6)" "$BG" choice
        case "$choice" in
            1) run_yuju_toolbox ;;
            2) run_kejilion_toolbox ;;
            3) run_ipsentinel_toolbox ;;
            4) run_reinstall_interactive ;;
            5) node_management_menu ;;
            6) run_sublinkx_install ;;
            0) break ;;
            *) err "无效选择，请重新输入"; sleep 1 ;;
        esac
    done
}

# ===== 节点管理菜单 =====
node_management_menu() {
    while true; do
        clear
        show_submenu_banner "节点管理" "$BG"
        mrow "1" "🚀" "WARP-GO 脚本"           "F大"                "$BC"
        mrow "2" "⚙️" "3x-ui 面板"             "v2.3.11"            "$BM"
        mrow "3" "⚙️" "官方 x-ui"               "vaxilu"             "$BG"
        mrow "4" "⚙️" "FranzKafkaYu 版 x-ui"    "社区版"             "$BG"
        mrow "5" "⚙️" "Alpine 版 x-ui"          "轻量系统专用"       "$BC"
        mrow "6" "⚡" "Hysteria2 一键安装"      "含自启"             "$BG"
        mrow "7" "📦" "sing-box (F大)"          "sing-box 一键"      "$BY"
        mrow "8" "📦" "sing-box (233boy)"       "默认安装VLESS"      "$BY"
        mrow2 "0" "◀️" "返回上级菜单"            "$W"
        panel "$C"
        centered_read "请选择 (0-8)" "$BG" choice
        case "$choice" in
            1) run_warp_go ;;
            2) run_3x_ui ;;
            3) run_vaxilu_xui ;;
            4) run_franz_xui ;;
            5) run_alpine_xui ;;
            6) run_hy2_full ;;
            7) run_fscarmen_singbox ;;
            8) run_233boy_singbox ;;
            0) break ;;
            *) err "无效选择，请重新输入"; sleep 1 ;;
        esac
    done
}

# ============================================================
#  主菜单
# ============================================================
main_menu() {
    while true; do
        show_banner
        mrow "1" "🔥" "PT 刷流优化"           "高并发 · 抢连接"     "$BG"
        mrow "2" "🌊" "大带宽代理优化"         "吞吐优先 · >100M"     "$BC"
        mrow "3" "🎮" "小带宽游戏优化"           "延迟优先 · ≤100M"    "$BM"
        mrow "4" "💾" "qBittorrent 管理"       "安装 · 优化 · 备份"  "$BM"
        mrow "5" "🐳" "Vertex 管理"            "安装 · 卸载"         "$BM"
        mrow "6" "📁" "脚本目录"                "工具箱 · 重装 · 节点" "$BG"
        mrow "7" "📊" "系统状态"               "实时信息"            "$BY"
        mrow "8" "⚡" "机器性能测试"           "磁盘IO · 限速建议"    "$BY"
        mrow "9" "🔄" "脚本自动更新"           "远程更新"            "$BY"
        mrow2 "0" "🚪" "退出"                  "$W"
        panel "$C"
        centered_read "请选择 (0-9)" "$BC" choice
        case "$choice" in
            1) qos_opt pt ;;
            2) qos_opt proxy ;;
            3) qos_opt game ;;
            4) qb_menu ;;
            5) vertex_menu ;;
            6) script_directory_menu ;;
            7) sys_status ;;
            8) speed_test ;;
            9) update_script ;;
            0) cntr "感谢使用 无界刷流优化工具箱 v3.1  ——— 🌊 WU JIE 🌊"; exit 0 ;;
            *) err "无效选择，请重新输入"; sleep 1 ;;
        esac
    done
}

# ===== 脚本入口 =====
if [[ $EUID -ne 0 ]]; then
    echo -e "${BR}错误: 此脚本必须以 root 权限运行${K}"
    echo "请使用: sudo bash $0"
    exit 1
fi

setup_shortcut >/dev/null 2>&1

# ---- 入口: 进入主菜单（原文件末尾无换行符，已补上） ----
main_menu
