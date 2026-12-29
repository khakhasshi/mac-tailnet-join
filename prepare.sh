#!/bin/bash
# On the management Mac, print one private, version-pinned command for the remote terminal.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
client=$(command -v tailscale) || { echo '需要可用的 tailscale CLI。' >&2; exit 1; }
# shellcheck source=join.sh
source ./join.sh
[[ $# -ge 1 && $# -le 2 ]] || die '用法：/bin/bash prepare.sh 目标设备名 [Ed25519公钥.pub]'
valid_name "$1" || die '设备名无效。'
[[ $("$client" status --json | plutil -extract BackendState raw -o - -) == Running ]] || die '管理端未联网。'
server=$("$client" debug prefs | plutil -extract ControlURL raw -o - -)
server=${server%/}
valid_server "$server" || die '无法读取有效的 HTTPS 控制服务器。'
rev=$(git rev-parse HEAD)
[[ $rev =~ ^[0-9a-f]{40}$ ]] || die '无法确定 Git 提交。'
git diff --quiet HEAD -- join.sh prepare.sh || die '工作区修改尚未提交，无法生成固定版本命令。'
sum=$(shasum -a 256 join.sh)
url="https://raw.githubusercontent.com/khakhasshi/mac-tailnet-join/$rev/join.sh"
options="--server '$server' --name '$1'"
if [[ $# -eq 2 ]]; then
    [[ $2 == *.pub && -f $2 ]] || die '只接受 .pub 公钥文件。'
    public=$(awk 'NR==1 {print $1 " " $2} END {if (NR!=1) exit 1}' "$2")
    valid_key "$public" || die '请提供单行 Ed25519 公钥。'
    ip=$("$client" ip -4)
    valid_ip "$ip" || die '未取得 100.64.0.0/10 范围的管理端地址。'
    options="$options --ssh-from '$ip' --public-key '$public'"
    printf '管理端公钥指纹（在远端确认前核对）：\n' >&2
    printf '%s\n' "$public" | ssh-keygen -lf - >&2
fi
printf '下一行包含组网信息，仅可粘贴到你管理的 Mac 终端。不要公开。\n' >&2
cat <<EOF
(d=\$(/usr/bin/mktemp -d /private/tmp/tailnet.XXXXXXXX) && cd "\$d" && /usr/bin/curl -qfsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 120 '$url' -o join.sh && printf '%s  join.sh\\n' '${sum%% *}' | /usr/bin/shasum -a 256 -c - && /bin/bash join.sh join $options)
EOF
