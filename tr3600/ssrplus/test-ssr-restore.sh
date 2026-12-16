#!/bin/sh
# Exercise the shipped -V path with no host firewall, service or UCI writes.
set -eu
rules=$1/usr/bin/ssr-rules
D=$(mktemp -d)
export D
trap 'rm -rf "$D"' EXIT
cat >"$D/stubs" <<'STUBS'
check_run_environment() { USE_TABLES=nftables; }
uci() { echo ignored; }
uci_get_by_type() { echo 1; }
echolog() { printf '%s\n' "$*" >>"$D/log"; }
logger() { :; }
flock() { [ "$MODE" != busy ]; }
nft_mock() {
    [ "$*" = "-f -" ] || return 88
    cat >"$D/transaction"
    if [ "$MODE" = reject ]; then
        echo 'stdin:5: Error: rejected input' >&2
        echo 'PRIVATE_RULE_CONTENT' >&2
        return 42
    fi
    return 0
}
TPROXY=0
STUBS
# Stop after the reload branch. No startup or flush code may be executed.
sed -e '/^\. .*shadowsocksr$/d' -e '/^\. .*ipv6.sh$/d' \
    -e '/^# Detect firewall version/r '"$D/stubs" \
    -e 's/NFT="nft"/NFT="nft_mock"/' \
    -e "s|/usr/share/nftables.d/ruleset-post|$D|g;s|/var/lock|$D|g" \
    -e '/^# Boot\/restart/,$d' "$rules" >"$D/test"
grep -q '^nft_mock()' "$D/test"
grep -q 'NFT="nft_mock"' "$D/test"
grep -Fq "NFTABLES_RULES_DIR=\"$D\"" "$D/test"
echo 'exit 89' >>"$D/test"
snapshot=$D/99-shadowsocksr.nft
cat >"$D/valid" <<'RULES'
table inet ss_spec {
    chain ss_spec_prerouting {
        type nat hook prerouting priority filter; policy accept;
    }
    chain ss_spec_output {
        type nat hook output priority filter; policy accept;
    }
    chain ss_spec_wan_ac {
    }
    chain ss_spec_wan_fw {
    }
}
RULES
run_case() {
    : >"$D/log"
    rm -f "$D/transaction"
    rc=0
    MODE=$1 sh "$D/test" -V || rc=$?
    [ "$rc" -eq "$2" ] || { cat "$D/log"; echo "$1: got $rc, expected $2"; exit 1; }
    if [ -n "$3" ]; then
        [ "$(wc -l <"$D/log")" -eq 1 ]
        grep -Fq "$3" "$D/log"
    else
        [ ! -s "$D/log" ]
    fi
}
run_case absent 0 '未找到规则快照'
[ ! -e "$D/transaction" ]
sed '/chain ss_spec_wan_ac/d' "$D/valid" >"$snapshot"
run_case partial 1 '快照缺少 ss_spec_wan_ac'
[ ! -e "$D/transaction" ]
cp "$D/valid" "$snapshot"
run_case busy 1 '获取规则锁失败'
[ ! -e "$D/transaction" ]
run_case reject 42 'nft 返回 42'
grep -Fq 'Error: rejected input' "$D/log"
if grep -q PRIVATE_RULE_CONTENT "$D/log"; then exit 1; fi
run_case restored 0 ''
[ "$(grep -c '^destroy table ' "$D/transaction")" -eq 3 ]
tail -n +4 "$D/transaction" >"$D/copied"
cmp "$D/copied" "$D/valid"
echo 'PASS fw4 restore: missing, invalid, busy, nft error, quiet success and single transaction'
