#!/bin/bash
# macOS / Bash 3.2. Run as the signed-in administrator, not as root.
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C

LABEL=org.mactailnetjoin.tailscaled
ROOT=/Library/MacTailnetJoin
PLIST=/Library/LaunchDaemons/$LABEL.plist
SOCKET=/var/run/mac-tailnet-join.sock
BREW=/opt/homebrew/bin/brew
BREW_REV=1df8e3f87f3a84ebc3ec2ebde1e17fcd44909b68
BREW_SHA=1a3e980f037257256f665a6dd3a67091d6f760e62459ea73c1bbd2e454c6530b

die() { printf '错误：%s\n' "$*" >&2; exit 1; }
usage() {
    cat <<'EOF'
用法：/bin/bash join.sh join [--server https://server.example.org] [--name my-mac]
                          [--ssh-from 管理端组网IPv4 --public-key 'ssh-ed25519 AAAA…']
      /bin/bash join.sh status | stop | start | update | check
不接收密码、私钥或注册令牌。请在目标 Mac 的终端运行。
EOF
}
ask() {
    local answer
    printf '%s [y/N] ' "$1" >/dev/tty
    IFS= read -r answer </dev/tty || return 1
    [[ $answer == y || $answer == Y ]]
}
valid_name() {
    [[ $1 =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]
}
valid_server() {
    local re='^https://([[:alnum:]]([[:alnum:].-]*[[:alnum:]])?)(:([1-9][0-9]{0,4}))?$'
    local host port part
    [[ $1 =~ $re ]] || return 1
    host=${BASH_REMATCH[1]}; port=${BASH_REMATCH[4]:-443}
    [[ $host != *..* && ${#host} -le 253 && $port -le 65535 ]] || return 1
    local IFS=.
    for part in $host; do valid_name "$part" || return 1; done
}
valid_ip() {
    local re='^100\.([1-9][0-9]{1,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$'
    [[ $1 =~ $re ]] || return 1
    (( BASH_REMATCH[1] >= 64 && BASH_REMATCH[1] <= 127 && BASH_REMATCH[2] <= 255 && BASH_REMATCH[3] <= 255 ))
}
valid_key() {
    local re='^ssh-ed25519 [a-zA-Z0-9+/]{68}$'
    [[ $1 =~ $re ]] && printf '%s\n' "$1" | ssh-keygen -l -f - >/dev/null 2>&1
}
download() {
    curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 120 "$1" -o "$2"
    local sum
    sum=$(shasum -a 256 "$2")
    [[ ${sum%% *} == "$3" ]] || die '下载文件的 SHA-256 不符，已中止。'
}
platform() {
    [[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || die '仅支持 Apple Silicon 原生终端。请关闭 Rosetta 模式。'
    [[ $(sw_vers -productVersion | cut -d. -f1) -ge 14 ]] || die '请使用 macOS 14 或更高版本，并确认 Homebrew 支持该系统。'
    [[ $EUID -ne 0 ]] || die '请勿使用 sudo 运行整个脚本。'
}
conflicts() {
    local f
    for f in /Applications/Tailscale.app "$HOME/Applications/Tailscale.app" \
        /Library/LaunchDaemons/*tailscal*.plist "$HOME"/Library/LaunchAgents/*tailscal*.plist \
        /var/run/tailscaled.socket /var/lib/tailscale/tailscaled.state \
        /opt/homebrew/var/lib/tailscale/tailscaled.state "$HOME/.local/share/tailscale/tailscaled.state"; do
        [[ $f == "$PLIST" ]] && continue
        if [[ -e $f || -L $f ]]; then die '检测到另一套 Tailscale 安装、服务或状态，未更改它。'; fi
    done
    if ! loaded && pgrep -x tailscaled >/dev/null; then die '已有其他 tailscaled 在运行。'; fi
}
loaded() { launchctl print "system/$LABEL" >/dev/null 2>&1; }
owned() {
    [[ ! -L $1 && -e $1 && $(stat -f %u "$1") == 0 ]] || die "未找到受信任的安装路径：$1"
    local bits
    bits=$(stat -f %Lp "$1")
    (( (8#$bits & 022) == 0 )) || die "路径可由其他用户修改：$1"
}
managed() {
    owned "$ROOT"; owned "$ROOT/owner"; owned "$ROOT/tailscaled"; owned "$ROOT/tailscale"; owned "$PLIST"
    [[ $(cat "$ROOT/owner") == "$LABEL" && $(plutil -extract Label raw -o - "$PLIST") == "$LABEL" ]] || die '安装标记不匹配。'
}
plist() {
    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
 <key>Label</key><string>$LABEL</string>
 <key>ProgramArguments</key><array>
  <string>$ROOT/tailscaled</string>
  <string>--statedir=$ROOT/state</string>
  <string>--socket=$SOCKET</string>
  <string>--port=0</string>
  <string>--no-logs-no-support</string>
 </array>
 <key>RunAtLoad</key><true/>
 <key>KeepAlive</key><true/>
 <key>ThrottleInterval</key><integer>15</integer>
</dict></plist>
EOF
}
brew_tailscale() {
    if [[ ! -x $BREW ]]; then
        ask '未安装 Homebrew。是否运行已固定版本并校验的官方安装器？可能需要安装命令行工具。' || die '未安装 Homebrew。'
        download "https://raw.githubusercontent.com/Homebrew/install/$BREW_REV/install.sh" "$TMP/brew.sh" "$BREW_SHA"
        /bin/bash "$TMP/brew.sh" </dev/tty
    fi
    [[ -x $BREW ]] || die '未找到 Apple Silicon Homebrew。'
    if ! "$BREW" list --formula --versions tailscale >/dev/null 2>&1; then
        HOMEBREW_NO_INSTALL_CLEANUP=1 "$BREW" install --formula tailscale
    fi
}
copy_tools() {
    local prefix tool
    prefix=$("$BREW" --prefix tailscale)
    [[ $prefix == /opt/homebrew/opt/tailscale ]] || die '非标准 Homebrew 路径。'
    for tool in tailscale tailscaled; do
        [[ -x $prefix/bin/$tool ]] || die "缺少 $tool"
        "$prefix/bin/$tool" --version >/dev/null
    done
    # Never point a system daemon at a writable Homebrew symlink.
    for tool in tailscale tailscaled; do
        sudo install -o root -g wheel -m 0755 "$prefix/bin/$tool" "$ROOT/$tool.new"
        sudo mv -f "$ROOT/$tool.new" "$ROOT/$tool"
    done
}
install_service() {
    [[ ! -e $ROOT && ! -L $ROOT && ! -e $PLIST && ! -L $PLIST && ! -e $SOCKET && ! -L $SOCKET ]] || die '发现残留安装；拒绝覆盖，请查看 README。'
    brew_tailscale
    conflicts
    plist >"$TMP/service.plist"
    plutil -lint "$TMP/service.plist" >/dev/null
    printf '%s\n' "$LABEL" >"$TMP/owner"
    sudo mkdir -m 0755 "$ROOT"
    owned "$ROOT"
    sudo install -o root -g wheel -m 0644 "$TMP/owner" "$ROOT/owner"
    sudo install -d -o root -g wheel -m 0700 "$ROOT/state"
    copy_tools
    sudo install -o root -g wheel -m 0644 "$TMP/service.plist" "$PLIST"
}
ts() { sudo "$ROOT/tailscale" "--socket=$SOCKET" "$@"; }
state() { ts status --json | plutil -extract BackendState raw -o - -; }
start_service() {
    managed
    if ! loaded; then sudo launchctl bootstrap system "$PLIST"; fi
    local i
    for ((i=0;i<30;i++)); do
        if [[ -S $SOCKET ]] && state >/dev/null 2>&1; then return; fi
        sleep 1
    done
    die '服务未就绪。请保留远程桌面，检查 sudo launchctl print system/org.mactailnetjoin.tailscaled。'
}
stop_service() {
    managed
    if loaded; then sudo launchctl bootout "system/$LABEL"; fi
}
show_status() {
    managed
    if ! loaded; then printf '服务已停止。\n'; return; fi
    local current
    current=$(state)
    printf '服务状态：%s\n' "$current"
    if [[ $current == Running ]]; then
        printf '组网 IPv4：'; ts ip -4
        printf '本机用户：%s\n' "$(id -un)"
    fi
}
check_prefs() {
    local prefs field value
    prefs=$(ts debug prefs)
    for field in CorpDNS RouteAll RunSSH; do
        value=$(printf '%s' "$prefs" | plutil -extract "$field" raw -o - -)
        [[ $value == false ]] || die "检测到已有配置 $field，未继续。"
    done
    for field in ExitNodeID ExitNodeIP; do
        value=$(printf '%s' "$prefs" | plutil -extract "$field" raw -o - -)
        [[ -z $value ]] || die '检测到出口节点，未继续。'
    done
    value=$(printf '%s' "$prefs" | plutil -extract ControlURL raw -o - -)
    [[ ${value%/} == "$SERVER" ]] || die '控制服务器与指定地址不符，拒绝切换。'
}
add_key() {
    local dir=$HOME/.ssh file=$HOME/.ssh/authorized_keys blob=${KEY#* } line
    if ! valid_ip "$FROM" || ! valid_key "$KEY"; then die 'SSH 参数无效。'; fi
    [[ ! -L $dir && ! -L $file ]] || die 'SSH 文件为符号链接，已跳过。'
    if [[ ! -d $dir ]]; then mkdir -m 700 "$dir"; fi
    [[ -O $dir && ( ! -e $file || ( -f $file && -O $file && $(stat -f %l "$file") == 1 ) ) ]] || die '请手动检查 SSH 目录权限。'
    line="from=\"$FROM\",no-agent-forwarding,no-X11-forwarding $KEY"
    if [[ -f $file ]] && grep -Fq -- "$blob" "$file"; then
        if grep -Fxq -- "$line" "$file"; then printf '已存在相同的受限公钥。\n'; return; fi
        die '同一公钥已有其他授权规则；请手动检查，未重复添加。'
    fi
    chmod 700 "$dir"
    printf '\n%s\n' "$line" >>"$file"
    chmod 600 "$file"
    printf '已将公钥添加到当前用户，来源限于 %s。\n' "$FROM"
}
join_network() {
    local current before after
    conflicts
    if [[ -z $SERVER ]]; then
        printf '输入可信的 HTTPS 控制服务器地址（无需注册密钥）：' >/dev/tty
        IFS= read -r SERVER </dev/tty
    fi
    SERVER=${SERVER%/}
    valid_server "$SERVER" || die '仅接受 https://域名[:端口]，不能包含凭据、路径或查询参数。'
    valid_name "$NAME" || die '设备名需为 1–63 位英文字母、数字或短横线，首尾不能是短横线。'
    if [[ -n $KEY || -n $FROM ]]; then
        if ! valid_ip "$FROM" || ! valid_key "$KEY"; then die '需要 100.64.0.0/10 内的管理端地址和有效的 Ed25519 公钥（无注释）。'; fi
    fi
    printf '控制服务器：%s\n设备名：%s\n使用系统级 Tailscale 服务；不接管 DNS、子网路由或出口节点。请保持现有远程桌面连接。\n' "$SERVER" "$NAME"
    ask '确认信任该服务器并继续？' || die '已取消。'
    before=$(route -n get default 2>/dev/null | awk '/gateway:|interface:/ {print $2}' || true)
    if [[ ! -e $ROOT ]]; then install_service; fi
    start_service
    current=$(state)
    case $current in
        Running) check_prefs ;;
        NeedsLogin|NoState)
            printf '在终端显示的登录链接完成认证；自建服务器可能还需管理员批准。不要公开该链接。\n'
            ts up "--login-server=$SERVER" "--hostname=$NAME" --accept-dns=false --accept-routes=false --ssh=false --timeout=10m ||
                die '接入未完成；保留 UU 会话。完成审批后可重新运行原命令。'
            ;;
        NeedsMachineAuth) die '请先由管理员批准该设备，然后重新运行。' ;;
        Stopped) check_prefs; ts up --timeout=2m ;;
        *) die "当前状态 $current，请稍后重新运行。" ;;
    esac
    [[ $(state) == Running ]] || die '仍未上线，请保留远程桌面。'
    check_prefs
    show_status
    after=$(route -n get default 2>/dev/null | awk '/gateway:|interface:/ {print $2}' || true)
    [[ -n $before && $before == "$after" ]] || die '默认网关或接口发生变化，暂停配置 SSH，请检查现有 VPN。'
    if [[ -n $KEY ]]; then
        printf '可选 SSH 公钥，仅允许来源 %s。请与管理端核对指纹：\n' "$FROM"
        printf '%s\n' "$KEY" | ssh-keygen -lf -
        if ask '确认将此公钥添加到当前用户？'; then
            add_key
            printf '如需 SSH，请在 系统设置 → 通用 → 共享 → 远程登录 中只允许当前用户。开启后其他网络也可能访问该服务。请勿开启完全磁盘访问权限。\n'
        fi
    fi
}
main() {
    local action=${1:-help}
    case $action in help|-h|--help) usage; return ;; join|status|stop|start|update|check) ;; *) usage; exit 2 ;; esac
    shift
    NAME=remote-mac; SERVER=; KEY=; FROM=
    while (( $# )); do
        [[ $action == join && $# -ge 2 ]] || die '参数不完整。'
        case $1 in
            --server) SERVER=$2 ;; --name) NAME=$2 ;;
            --ssh-from) FROM=$2 ;; --public-key) KEY=$2 ;;
            *) die '未知选项。' ;;
        esac
        shift 2
    done
    platform
    if [[ $action == check ]]; then conflicts; printf '未检测到冲突的 Tailscale 服务。\n'; return; fi
    [[ -t 0 && -t 1 ]] || die '请在目标电脑的交互式终端运行，勿使用 curl | bash。'
    TMP=$(mktemp -d /private/tmp/mac-tailnet-join.XXXXXXXX)
    trap 'rm -f "$TMP/brew.sh" "$TMP/service.plist" "$TMP/owner"; rmdir "$TMP"' EXIT
    case $action in
        join) join_network ;;
        status) show_status ;;
        stop) stop_service; printf '已停止服务；系统重启后会自动加载。\n' ;;
        start) conflicts; start_service; show_status ;;
        update)
            managed; conflicts
            ask '更新并重启此 Tailscale 服务会短暂中断组网，已保留其他远程连接？' || die '已取消。'
            HOMEBREW_NO_INSTALL_CLEANUP=1 "$BREW" upgrade --formula tailscale
            copy_tools; stop_service; start_service; show_status ;;
    esac
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
