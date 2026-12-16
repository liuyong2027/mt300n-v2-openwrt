#!/bin/sh
# Run just the logging and selection functions. Never launch a service or touch UCI.
set -e
root=$1
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
init=$root/etc/init.d/shadowsocksr
rules=$root/usr/bin/ssr-rules
switch=$root/usr/bin/ssr-switch
sed -n '/^ssr_log_write() (/,/^del_cron() {/p' "$init" | sed '$d' |
    sed "s|/var/lock/ssrplus-log.lock|$stage/log.lock|" >"$stage/functions"
sed -n '/^probe_http_ok() {/,/^set_main_server() {/p' "$switch" | sed '$d' >>"$stage/functions"
sed -n '/^run_once() {/,/^}/p' "$switch" >>"$stage/functions"
. "$stage/functions"
logger() { exit 1; }
LOG_FILE=$stage/log
seq 1 1000 >"$LOG_FILE"
clean_log
[ "$(wc -l <"$LOG_FILE")" -eq 1000 ]
echolog latest
[ "$(wc -l <"$LOG_FILE")" -eq 800 ]
[ "$(head -1 "$LOG_FILE")" = 202 ]
tail -1 "$LOG_FILE" | grep -q ' latest$'
if grep -Fq 'Rules status OK, no update needed' "$rules"; then exit 1; fi
if grep -Fq 'ssr-rules: Using ' "$rules"; then exit 1; fi
grep -Fq '主节点 $(ssr_node_label "$GLOBAL_SERVER") 启动 Xray' "$init"
grep -Fq 'ssrplusupdate.sh >>$LOG_FILE' "$init"
if grep -Fq 'ssrplusupdate.sh >$LOG_FILE' "$init"; then exit 1; fi
grep -Fq 'if [ "${SSR_SWITCH_PROBE:-0}" != 1 ]; then' "$init"
LOG_FILE=$stage/probes
NAME=shadowsocksr
direct_fail_limit=3
direct_fail_count=0
ssr_pending_recovery=0
probe_socks_port=10800
switch_time=5
probe_url=https://example.invalid
uci_get_by_name() {
    case "$2" in type) echo v2ray ;; switch_enable) echo 1 ;; alias) echo "$1" ;; *) echo "$3" ;; esac
}
uci_get_by_type() {
    case "$2" in global_server) echo primary ;; switch_try_count) echo 3 ;; *) exit 1 ;; esac
}
sleep() { :; }
start_probe_socks() { sim_node=$1; }
cleanup_probe_socks() { :; }
curl() {
    case "$*" in
        *"127.0.0.1:"*)
            if [ "$sim_node" = "$good_node" ]; then echo 204; return 0; fi
            echo 000; return 35 ;;
        *) echo 000; return 7 ;;
    esac
}
check_direct_probe() { [ "$healthy" = yes ]; }
switch_proxy() { sim_switch="$1"; }
config_load() { :; }
config_foreach() { search_proxy first || :; search_proxy second || :; }
healthy=no
good_node=none
sim_switch=""
run_once; run_once
[ ! -f "$LOG_FILE" ]
run_once
[ "$sim_switch" = primary ]
[ "$ssr_tested" = 2 ]
healthy=yes
run_once; run_once
[ "$(grep -c '检测恢复' "$LOG_FILE")" = 1 ]
healthy=no
good_node=first
run_once; run_once; run_once
[ "$sim_switch" = first ]
[ "$ssr_tested" = 1 ]
grep -q 'curl 35' "$LOG_FILE"
grep -q 'HTTP 204' "$LOG_FILE"
uci_get_by_name() {
    case "$1" in
        named) printf '🇯🇵 日本01 CloudFront\r\n' ;;
        empty) printf '\n' ;;
        *) printf '%s' "$1" ;;
    esac
}
[ "$(ssr_node_label named)" = '🇯🇵 日本01 CloudFront [named]' ]
[ "$(ssr_node_label empty)" = empty ]
[ "$(ssr_node_label same)" = same ]
echo 'PASS SSR log rotation, quiet checks, all failed, recovery and first working backup'
