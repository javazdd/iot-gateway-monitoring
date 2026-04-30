#!/bin/bash
# smb-traffic-gen.sh - SMB read/write workload generator
# Runs on Basler, targets RPi4 kura-share and TrueNAS kura-data
# Sends DogStatsD metrics to local DD agent on UDP 8125

STATSD_HOST="127.0.0.1"
STATSD_PORT="8125"
BASE_TAGS="service:iot-gateway,env:production,location:asheville,source_host:basler"
SMB_USER="sysadmin"
SMB_PASS='1234567890#@!'
TESTFILE="/tmp/.smb_traffic_test_1mb"

send_metric() {
    local name="$1" value="$2" type="$3" extra_tags="$4"
    local all_tags="$BASE_TAGS"
    [ -n "$extra_tags" ] && all_tags="$all_tags,$extra_tags"
    echo "${name}:${value}|${type}|#${all_tags}" > /dev/udp/${STATSD_HOST}/${STATSD_PORT} 2>/dev/null
}

# Generate 1MB test file if missing
[ ! -f "$TESTFILE" ] && dd if=/dev/urandom of="$TESTFILE" bs=1M count=1 2>/dev/null

test_smb_target() {
    local server="$1" share="$2" tag="$3"
    local target="//${server}/${share}"

    # Connection test
    conn_start=$(date +%s%N)
    if smbclient "$target" -U "${SMB_USER}%${SMB_PASS}" -c "ls" > /tmp/.smb_ls_out 2>&1; then
        conn_end=$(date +%s%N)
        conn_ms=$(( (conn_end - conn_start) / 1000000 ))
        send_metric "smb.test.accessible" "1" "g" "target:$tag"
        send_metric "smb.test.connect_ms" "$conn_ms" "g" "target:$tag"

        # Count files in listing
        file_count=$(grep -cE "^\s+" /tmp/.smb_ls_out 2>/dev/null)
        send_metric "smb.test.file_count" "${file_count:-0}" "g" "target:$tag"
    else
        send_metric "smb.test.accessible" "0" "g" "target:$tag"
        return 1
    fi

    # Write 1MB
    w_start=$(date +%s%N)
    if smbclient "$target" -U "${SMB_USER}%${SMB_PASS}" -c "put $TESTFILE dd_traffic_test.bin" 2>/dev/null; then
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
    if smbclient "$target" -U "${SMB_USER}%${SMB_PASS}" -c "get dd_traffic_test.bin /tmp/.smb_read_back" 2>/dev/null; then
        r_end=$(date +%s%N)
        r_ns=$((r_end - r_start))
        r_ms=$((r_ns / 1000000))
        r_kbps=0
        [ $r_ns -gt 0 ] && r_kbps=$(awk -v ns="$r_ns" 'BEGIN{printf "%.0f", (1048576 * 1000000000) / (ns * 1024)}')
        send_metric "smb.test.read_ms" "$r_ms" "g" "target:$tag"
        send_metric "smb.test.read_throughput_kbps" "$r_kbps" "g" "target:$tag"
        send_metric "smb.test.read_ok" "1" "g" "target:$tag"
        rm -f /tmp/.smb_read_back 2>/dev/null
    else
        send_metric "smb.test.read_ok" "0" "g" "target:$tag"
    fi

    # List directory (timing)
    l_start=$(date +%s%N)
    smbclient "$target" -U "${SMB_USER}%${SMB_PASS}" -c "ls" > /dev/null 2>&1
    l_end=$(date +%s%N)
    l_ms=$(( (l_end - l_start) / 1000000 ))
    send_metric "smb.test.list_ms" "$l_ms" "g" "target:$tag"

    # Delete test file
    d_start=$(date +%s%N)
    smbclient "$target" -U "${SMB_USER}%${SMB_PASS}" -c "del dd_traffic_test.bin" > /dev/null 2>&1
    d_end=$(date +%s%N)
    d_ms=$(( (d_end - d_start) / 1000000 ))
    send_metric "smb.test.delete_ms" "$d_ms" "g" "target:$tag"
}

# Target 1: RPi4 kura-share (backed by TrueNAS via CIFS mount)
test_smb_target "192.168.88.87" "kura-share" "rpi4-kura"

# Target 2: TrueNAS kura-data (direct)
test_smb_target "192.168.88.10" "kura-data" "truenas-direct"
