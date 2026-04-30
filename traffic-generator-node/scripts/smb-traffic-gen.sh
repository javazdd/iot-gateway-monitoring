#!/bin/bash
# smb-traffic-gen.sh - SMB read/write workload generator
# Containerized: runs in a loop, configurable via env vars, supports scaling.

STATSD_HOST="${STATSD_HOST:-127.0.0.1}"
STATSD_PORT="${STATSD_PORT:-8125}"
SMB_USER="${SMB_USER:-sysadmin}"
SMB_PASS="${SMB_PASS:-password}"
SMB_TARGET_1="${SMB_TARGET_1:-//192.168.88.87/kura-share}"
SMB_TARGET_2="${SMB_TARGET_2:-//192.168.88.10/kura-data}"
SMB_INTERVAL="${SMB_INTERVAL:-10}"
WORKER_ID="${WORKER_ID:-${HOSTNAME:-smb-0}}"

BASE_TAGS="service:iot-gateway,env:production,location:asheville,source_host:basler,worker_id:${WORKER_ID}"
TESTFILE="/tmp/.smb_test_${WORKER_ID}_1mb"

send_metric() {
    local name="$1" value="$2" type="$3" extra_tags="$4"
    local all_tags="$BASE_TAGS"
    [ -n "$extra_tags" ] && all_tags="$all_tags,$extra_tags"
    printf "%s:%s|%s|#%s" "$name" "$value" "$type" "$all_tags" | nc -u -w1 ${STATSD_HOST} ${STATSD_PORT} 2>/dev/null
}

dd if=/dev/urandom of="$TESTFILE" bs=1M count=1 2>/dev/null

test_smb_target() {
    local target="$1" tag="$2"
    local remote_file="dd_test_${WORKER_ID}.bin"

    conn_start=$(date +%s%N)
    if smbclient "$target" -U "${SMB_USER}%${SMB_PASS}" -c "ls" > /tmp/.smb_ls_${WORKER_ID} 2>&1; then
        conn_end=$(date +%s%N)
        conn_ms=$(( (conn_end - conn_start) / 1000000 ))
        send_metric "smb.test.accessible" "1" "g" "target:$tag"
        send_metric "smb.test.connect_ms" "$conn_ms" "g" "target:$tag"

        file_count=$(grep -cE "^\s+" /tmp/.smb_ls_${WORKER_ID} 2>/dev/null)
        send_metric "smb.test.file_count" "${file_count:-0}" "g" "target:$tag"
    else
        send_metric "smb.test.accessible" "0" "g" "target:$tag"
        return 1
    fi

    # Write 1MB
    w_start=$(date +%s%N)
    if smbclient "$target" -U "${SMB_USER}%${SMB_PASS}" -c "put $TESTFILE $remote_file" 2>/dev/null; then
        w_end=$(date +%s%N)
        w_ns=$((w_end - w_start))
        w_ms=$((w_ns / 1000000))
        w_kbps=0
        [ $w_ns -gt 0 ] && w_kbps=$(awk -v ns="$w_ns" 'BEGIN{printf "%.0f", (1048576 * 1000000000) / (ns * 1024)}')
        send_metric "smb.test.write_ms" "$w_ms" "g" "target:$tag"
        send_metric "smb.test.write_throughput_kbps" "$w_kbps" "g" "target:$tag"
        send_metric "smb.test.write_ok" "1" "g" "target:$tag"
    else
        send_metric "smb.test.write_ok" "0" "g" "target:$tag"
    fi

    # Read 1MB back
    r_start=$(date +%s%N)
    if smbclient "$target" -U "${SMB_USER}%${SMB_PASS}" -c "get $remote_file /tmp/.smb_read_${WORKER_ID}" 2>/dev/null; then
        r_end=$(date +%s%N)
        r_ns=$((r_end - r_start))
        r_ms=$((r_ns / 1000000))
        r_kbps=0
        [ $r_ns -gt 0 ] && r_kbps=$(awk -v ns="$r_ns" 'BEGIN{printf "%.0f", (1048576 * 1000000000) / (ns * 1024)}')
        send_metric "smb.test.read_ms" "$r_ms" "g" "target:$tag"
        send_metric "smb.test.read_throughput_kbps" "$r_kbps" "g" "target:$tag"
        send_metric "smb.test.read_ok" "1" "g" "target:$tag"
        rm -f /tmp/.smb_read_${WORKER_ID} 2>/dev/null
    else
        send_metric "smb.test.read_ok" "0" "g" "target:$tag"
    fi

    # List directory
    l_start=$(date +%s%N)
    smbclient "$target" -U "${SMB_USER}%${SMB_PASS}" -c "ls" > /dev/null 2>&1
    l_end=$(date +%s%N)
    l_ms=$(( (l_end - l_start) / 1000000 ))
    send_metric "smb.test.list_ms" "$l_ms" "g" "target:$tag"

    # Delete test file
    d_start=$(date +%s%N)
    smbclient "$target" -U "${SMB_USER}%${SMB_PASS}" -c "del $remote_file" > /dev/null 2>&1
    d_end=$(date +%s%N)
    d_ms=$(( (d_end - d_start) / 1000000 ))
    send_metric "smb.test.delete_ms" "$d_ms" "g" "target:$tag"
}

echo "SMB Traffic Generator  [worker=${WORKER_ID}]"
echo "  Targets: ${SMB_TARGET_1}  ${SMB_TARGET_2}"
echo "  Interval: ${SMB_INTERVAL}s"

# Stagger start to avoid thundering herd
sleep $(( RANDOM % SMB_INTERVAL ))

CYCLE=0
while true; do
    CYCLE=$((CYCLE + 1))
    echo "=== SMB Cycle #${CYCLE} | worker=${WORKER_ID} | $(date) ==="

    test_smb_target "$SMB_TARGET_1" "rpi4-kura"
    test_smb_target "$SMB_TARGET_2" "truenas-direct"

    sleep "$SMB_INTERVAL"
done
