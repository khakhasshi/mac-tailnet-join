#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=join.sh
source ./join.sh
testdir=$(mktemp -d)
trap 'rm -rf "$testdir"' EXIT
export HOME="$testdir/home"
mkdir "$HOME"
fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
for value in https://example.org https://host.example:443 https://localhost:8443; do
    valid_server "$value" || fail "$value"
done
for value in http://example.org https://bad..example https://-bad.example https://x:0 \
    https://a:65536 'https://example.org?secret' 'https://user@example.org' 'https://a/b' \
    'https://a;touch something' $'https://a\nb'; do
    if valid_server "$value"; then fail "$value"; fi
done
valid_name 'lab-01' || fail name
for value in 'x y' '-x' 'a;' 'a.' "x'y"; do
    if valid_name "$value"; then fail "$value"; fi
done
valid_ip 100.64.238.25 || fail IP
valid_ip 100.127.255.255 || fail IP
for value in 100.63.0.1 100.128.0.1 100.64.1.256 100.64.1.01 100.64.1.1/32 '100.64.1.1,1.2.3.4'; do
    if valid_ip "$value"; then fail "$value"; fi
done
plist | plutil -lint - >/dev/null
ssh-keygen -t ed25519 -N '' -q -f "$testdir/key"
FROM=100.100.20.1
KEY=$(cut -d' ' -f1,2 "$testdir/key.pub")
valid_key "$KEY" || fail pubkey
if valid_key "$KEY comment"; then fail 'pubkey comment'; fi
if valid_key 'ssh-ed25519 invalid'; then fail 'pubkey type'; fi
add_key
add_key
auth=$HOME/.ssh/authorized_keys
[[ $(grep -Fc "from=\"$FROM\",no-agent-forwarding,no-X11-forwarding $KEY" "$auth") == 1 ]] || fail 'duplicate key'
[[ $(stat -f %Lp "$auth") == 600 ]] || fail 'key permissions'
mv "$auth" "$testdir/original"
ln -s "$testdir/original" "$auth"
if (add_key) 2>/dev/null; then fail 'symlink'; fi
rm "$auth"
mkdir -p "$HOME/Applications/Tailscale.app"
if (conflicts) 2>/dev/null; then fail 'existing app'; fi

# Simulate a fresh enrollment, repeat enrollment, and a different control server.
# All privileged and network operations are replaced with shell functions.
SERVER=https://example.org
NAME=lab-mac
ROOT=$testdir
KEY=; FROM=
conflicts() { :; }
start_service() { :; }
ask() { return 0; }
show_status() { :; }
route() { echo 'interface: en0'; }
state() { if [[ -e $testdir/running ]]; then echo Running; else echo NeedsLogin; fi; }
ts() {
    case $1 in
        up) printf '%s\n' "$@" >>"$testdir/args"; touch "$testdir/running" ;;
        debug) printf '{"CorpDNS":false,"RouteAll":false,"RunSSH":false,"ExitNodeID":"","ExitNodeIP":"","ControlURL":"https://example.org"}\n' ;;
        *) fail 'unexpected CLI operation' ;;
    esac
}
join_network
join_network
[[ $(grep -xc up "$testdir/args") == 1 ]] || fail 'duplicate up'
for arg in --accept-dns=false --accept-routes=false --ssh=false --login-server=https://example.org --hostname=lab-mac; do
    grep -Fxq -- "$arg" "$testdir/args" || fail "$arg"
done
SERVER=https://other.example.org
if (join_network) >/dev/null 2>&1; then fail 'unexpected switch'; fi
echo 'PASS: input validation, plist, restricted SSH key, conflicts, enrollment, repeat runs'
