#!/bin/bash
# kura-monitor.sh - DogStatsD bridge for IoT gateway monitoring
# Pushes custom metrics to the local DD IoT agent via DogStatsD (UDP 8125)

STATSD_HOST="127.0.0.1"
STATSD_PORT="8125"
TAGS="service:iot-gateway,env:production,location:asheville,host:core1plus"

send_metric() {
    local name="$1" value="$2" type="$3" extra_tags="$4"
    local all_tags="$TAGS"
    [ -n "$extra_tags" ] && all_tags="$all_tags,$extra_tags"
    echo "${name}:${value}|${type}|#${all_tags}" > /dev/udp/${STATSD_HOST}/${STATSD_PORT} 2>/dev/null
}

# --- Eclipse Kura ---

kura_start=$(date +%s%N)
kura_http=$(curl -sk --connect-timeout 5 -o /dev/null -w "%{http_code}" https://localhost:443/ 2>/dev/null)
kura_end=$(date +%s%N)
kura_ms=$(( (kura_end - kura_start) / 1000000 ))

if [ "$kura_http" = "302" ] || [ "$kura_http" = "200" ]; then
    send_metric "kura.web_ui.up" "1" "g" "app:eclipse-kura"
else
    send_metric "kura.web_ui.up" "0" "g" "app:eclipse-kura"
fi
send_metric "kura.web_ui.response_time_ms" "$kura_ms" "g" "app:eclipse-kura"

kura_pid=$(pgrep -f "org.eclipse.equinox" 2>/dev/null | head -1)
if [ -n "$kura_pid" ]; then
    send_metric "kura.process.running" "1" "g" "app:eclipse-kura"
    kura_cpu=$(ps -p "$kura_pid" -o %cpu= 2>/dev/null | tr -d ' ')
    kura_mem=$(ps -p "$kura_pid" -o rss= 2>/dev/null | tr -d ' ')
    kura_mem_mb=$(echo "scale=1; ${kura_mem:-0} / 1024" | bc 2>/dev/null)
    kura_threads=$(ls /proc/"$kura_pid"/task 2>/dev/null | wc -l)
    send_metric "kura.process.cpu_percent" "${kura_cpu:-0}" "g" "app:eclipse-kura"
    send_metric "kura.process.memory_mb" "${kura_mem_mb:-0}" "g" "app:eclipse-kura"
    send_metric "kura.process.threads" "${kura_threads:-0}" "g" "app:eclipse-kura"
else
    send_metric "kura.process.running" "0" "g" "app:eclipse-kura"
fi

bundle_output=$(echo "ss" | timeout 3 nc -q1 localhost 5002 2>/dev/null)
if [ -n "$bundle_output" ]; then
    active_bundles=$(echo "$bundle_output" | grep -c "ACTIVE")
    resolved_bundles=$(echo "$bundle_output" | grep -c "RESOLVED")
    installed_bundles=$(echo "$bundle_output" | grep -c "INSTALLED")
    total_bundles=$((active_bundles + resolved_bundles + installed_bundles))
    send_metric "kura.osgi.bundles.active" "$active_bundles" "g" "app:eclipse-kura"
    send_metric "kura.osgi.bundles.resolved" "$resolved_bundles" "g" "app:eclipse-kura"
    send_metric "kura.osgi.bundles.installed" "$installed_bundles" "g" "app:eclipse-kura"
    send_metric "kura.osgi.bundles.total" "$total_bundles" "g" "app:eclipse-kura"
fi

# --- Kea DHCP ---

kea_active=$(systemctl is-active kea-dhcp4-server 2>/dev/null)
if [ "$kea_active" = "active" ]; then
    send_metric "kea.dhcp4.service.up" "1" "g" "app:kea-dhcp"
else
    send_metric "kea.dhcp4.service.up" "0" "g" "app:kea-dhcp"
fi

kea_socket="/run/kea/kea4-ctrl-socket"
if [ -S "$kea_socket" ]; then
    kea_stats=$(echo '{ "command": "statistic-get-all", "arguments": {} }' | socat - UNIX-CONNECT:"$kea_socket" 2>/dev/null)
    if [ -n "$kea_stats" ]; then
        pkt_received=$(echo "$kea_stats" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('arguments',{}).get('pkt4-received',[[0]])[0][0])" 2>/dev/null)
        pkt_sent=$(echo "$kea_stats" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('arguments',{}).get('pkt4-sent',[[0]])[0][0])" 2>/dev/null)
        pkt_discover=$(echo "$kea_stats" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('arguments',{}).get('pkt4-discover-received',[[0]])[0][0])" 2>/dev/null)
        pkt_ack=$(echo "$kea_stats" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('arguments',{}).get('pkt4-ack-sent',[[0]])[0][0])" 2>/dev/null)

        send_metric "kea.dhcp4.packets.received" "${pkt_received:-0}" "c" "app:kea-dhcp"
        send_metric "kea.dhcp4.packets.sent" "${pkt_sent:-0}" "c" "app:kea-dhcp"
        send_metric "kea.dhcp4.packets.discover" "${pkt_discover:-0}" "c" "app:kea-dhcp"
        send_metric "kea.dhcp4.packets.ack" "${pkt_ack:-0}" "c" "app:kea-dhcp"
    fi

    lease_stats=$(echo '{ "command": "lease4-get-all", "arguments": {} }' | socat - UNIX-CONNECT:"$kea_socket" 2>/dev/null)
    lease_count=$(echo "$lease_stats" | python3 -c "import sys,json; d=json.load(sys.stdin); print(len(d.get('arguments',{}).get('leases',[])))" 2>/dev/null)
    send_metric "kea.dhcp4.leases.active" "${lease_count:-0}" "g" "app:kea-dhcp"
fi

# --- Samba ---

smbd_active=$(systemctl is-active smbd 2>/dev/null)
nmbd_active=$(systemctl is-active nmbd 2>/dev/null)
[ "$smbd_active" = "active" ] && send_metric "samba.smbd.up" "1" "g" "app:samba" || send_metric "samba.smbd.up" "0" "g" "app:samba"
[ "$nmbd_active" = "active" ] && send_metric "samba.nmbd.up" "1" "g" "app:samba" || send_metric "samba.nmbd.up" "0" "g" "app:samba"

# Active connections and shares (JSON)
smb_json=$(smbstatus -j 2>/dev/null)
if [ -n "$smb_json" ]; then
    sess_count=$(echo "$smb_json" | python3 -c "import sys,json; d=json.load(sys.stdin); print(len(d.get('sessions',{})))" 2>/dev/null)
    tcon_count=$(echo "$smb_json" | python3 -c "import sys,json; d=json.load(sys.stdin); print(len(d.get('tcons',{})))" 2>/dev/null)
    open_files=$(echo "$smb_json" | python3 -c "import sys,json; d=json.load(sys.stdin); print(len(d.get('open_files',{})))" 2>/dev/null)
    send_metric "samba.sessions.active" "${sess_count:-0}" "g" "app:samba"
    send_metric "samba.shares.connected" "${tcon_count:-0}" "g" "app:samba"
    send_metric "samba.files.open" "${open_files:-0}" "g" "app:samba"
fi

# Locked files
lock_count=$(smbstatus -L 2>/dev/null | grep -c "^[0-9]")
send_metric "samba.files.locked" "${lock_count:-0}" "g" "app:samba"

# Samba profiling counters (VFS syscalls and SMB2 ops)
smb_profile=$(smbstatus -P 2>/dev/null)
if [ -n "$smb_profile" ]; then
    extract_prof() { echo "$smb_profile" | awk -v key="$1" '$1 == key":" {print $2}'; }

    # VFS-level I/O syscall counters
    send_metric "samba.vfs.pread.count" "$(extract_prof syscall_pread_count)" "c" "app:samba"
    send_metric "samba.vfs.pread.time_us" "$(extract_prof syscall_pread_time)" "c" "app:samba"
    send_metric "samba.vfs.pread.bytes" "$(extract_prof syscall_pread_bytes)" "c" "app:samba"
    send_metric "samba.vfs.pwrite.count" "$(extract_prof syscall_pwrite_count)" "c" "app:samba"
    send_metric "samba.vfs.pwrite.time_us" "$(extract_prof syscall_pwrite_time)" "c" "app:samba"
    send_metric "samba.vfs.pwrite.bytes" "$(extract_prof syscall_pwrite_bytes)" "c" "app:samba"
    send_metric "samba.vfs.sendfile.count" "$(extract_prof syscall_sendfile_count)" "c" "app:samba"
    send_metric "samba.vfs.sendfile.bytes" "$(extract_prof syscall_sendfile_bytes)" "c" "app:samba"
    send_metric "samba.vfs.recvfile.count" "$(extract_prof syscall_recvfile_count)" "c" "app:samba"
    send_metric "samba.vfs.recvfile.bytes" "$(extract_prof syscall_recvfile_bytes)" "c" "app:samba"
    send_metric "samba.vfs.fsync.count" "$(extract_prof syscall_asys_fsync_count)" "c" "app:samba"
    send_metric "samba.vfs.open.count" "$(extract_prof syscall_openat_count)" "c" "app:samba"
    send_metric "samba.vfs.close.count" "$(extract_prof syscall_close_count)" "c" "app:samba"
    send_metric "samba.vfs.rename.count" "$(extract_prof syscall_renameat_count)" "c" "app:samba"
    send_metric "samba.vfs.unlink.count" "$(extract_prof syscall_unlinkat_count)" "c" "app:samba"
    send_metric "samba.vfs.mkdir.count" "$(extract_prof syscall_mkdirat_count)" "c" "app:samba"
    send_metric "samba.vfs.stat.count" "$(extract_prof syscall_stat_count)" "c" "app:samba"
    send_metric "samba.vfs.fstat.count" "$(extract_prof syscall_fstat_count)" "c" "app:samba"
    send_metric "samba.vfs.lock.count" "$(extract_prof syscall_fcntl_lock_count)" "c" "app:samba"

    # SMB2 protocol-level operation counters
    send_metric "samba.smb2.read.count" "$(extract_prof smb2_read_count)" "c" "app:samba"
    send_metric "samba.smb2.read.time_us" "$(extract_prof smb2_read_time)" "c" "app:samba"
    send_metric "samba.smb2.read.inbytes" "$(extract_prof smb2_read_inbytes)" "c" "app:samba"
    send_metric "samba.smb2.read.outbytes" "$(extract_prof smb2_read_outbytes)" "c" "app:samba"
    send_metric "samba.smb2.write.count" "$(extract_prof smb2_write_count)" "c" "app:samba"
    send_metric "samba.smb2.write.time_us" "$(extract_prof smb2_write_time)" "c" "app:samba"
    send_metric "samba.smb2.write.inbytes" "$(extract_prof smb2_write_inbytes)" "c" "app:samba"
    send_metric "samba.smb2.write.outbytes" "$(extract_prof smb2_write_outbytes)" "c" "app:samba"
    send_metric "samba.smb2.create.count" "$(extract_prof smb2_create_count)" "c" "app:samba"
    send_metric "samba.smb2.create.time_us" "$(extract_prof smb2_create_time)" "c" "app:samba"
    send_metric "samba.smb2.close.count" "$(extract_prof smb2_close_count)" "c" "app:samba"
    send_metric "samba.smb2.flush.count" "$(extract_prof smb2_flush_count)" "c" "app:samba"
    send_metric "samba.smb2.lock.count" "$(extract_prof smb2_lock_count)" "c" "app:samba"
    send_metric "samba.smb2.find.count" "$(extract_prof smb2_find_count)" "c" "app:samba"
    send_metric "samba.smb2.notify.count" "$(extract_prof smb2_notify_count)" "c" "app:samba"
    send_metric "samba.smb2.negprot.count" "$(extract_prof smb2_negprot_count)" "c" "app:samba"
    send_metric "samba.smb2.sesssetup.count" "$(extract_prof smb2_sesssetup_count)" "c" "app:samba"
    send_metric "samba.smb2.tcon.count" "$(extract_prof smb2_tcon_count)" "c" "app:samba"
    send_metric "samba.smb2.ioctl.count" "$(extract_prof smb2_ioctl_count)" "c" "app:samba"

    # SMBD loop-level
    send_metric "samba.loop.connect_count" "$(extract_prof connect_count)" "c" "app:samba"
    send_metric "samba.loop.disconnect_count" "$(extract_prof disconnect_count)" "c" "app:samba"
    send_metric "samba.loop.request_count" "$(extract_prof request_count)" "c" "app:samba"
    send_metric "samba.loop.cpu_user_time" "$(extract_prof cpu_user_time)" "c" "app:samba"
    send_metric "samba.loop.cpu_system_time" "$(extract_prof cpu_system_time)" "c" "app:samba"
    send_metric "samba.loop.idle_count" "$(extract_prof idle_count)" "c" "app:samba"
fi

# Share disk space
share_path="/srv/samba/share"
if [ -d "$share_path" ]; then
    disk_info=$(df -B1 "$share_path" | tail -1)
    disk_total=$(echo "$disk_info" | awk '{print $2}')
    disk_used=$(echo "$disk_info" | awk '{print $3}')
    disk_avail=$(echo "$disk_info" | awk '{print $4}')
    disk_pct=$(echo "$disk_info" | awk '{gsub(/%/,"",$5); print $5}')
    send_metric "samba.share.disk.total_bytes" "$disk_total" "g" "app:samba,share:kura-share"
    send_metric "samba.share.disk.used_bytes" "$disk_used" "g" "app:samba,share:kura-share"
    send_metric "samba.share.disk.available_bytes" "$disk_avail" "g" "app:samba,share:kura-share"
    send_metric "samba.share.disk.used_pct" "$disk_pct" "g" "app:samba,share:kura-share"

    file_count=$(find "$share_path" -type f 2>/dev/null | wc -l)
    send_metric "samba.share.file_count" "$file_count" "g" "app:samba,share:kura-share"

    # Throughput test: 1MB write/read
    test_file="${share_path}/.dd_throughput_test"
    w_start=$(date +%s%N)
    dd if=/dev/zero of="$test_file" bs=1M count=1 conv=fdatasync 2>/dev/null
    w_end=$(date +%s%N)
    w_ns=$((w_end - w_start))
    w_ms=$((w_ns / 1000000))
    if [ $w_ns -gt 0 ]; then
        w_mbps=$(echo "scale=2; 1000000000 / $w_ns" | bc 2>/dev/null)
        send_metric "samba.share.write_throughput_mbps" "${w_mbps:-0}" "g" "app:samba,share:kura-share"
    fi
    send_metric "samba.share.write_1mb_ms" "$w_ms" "g" "app:samba,share:kura-share"

    if [ -f "$test_file" ]; then
        echo 3 > /proc/sys/vm/drop_caches 2>/dev/null
        r_start=$(date +%s%N)
        dd if="$test_file" of=/dev/null bs=1M 2>/dev/null
        r_end=$(date +%s%N)
        r_ns=$((r_end - r_start))
        r_ms=$((r_ns / 1000000))
        if [ $r_ns -gt 0 ]; then
            r_mbps=$(echo "scale=2; 1000000000 / $r_ns" | bc 2>/dev/null)
            send_metric "samba.share.read_throughput_mbps" "${r_mbps:-0}" "g" "app:samba,share:kura-share"
        fi
        send_metric "samba.share.read_1mb_ms" "$r_ms" "g" "app:samba,share:kura-share"
        rm -f "$test_file" 2>/dev/null
    fi
fi

# Underlying block device I/O (mmcblk0p2 hosts /srv/samba/share)
DISK_DEV="mmcblk0p2"
diskstats_line=$(grep " ${DISK_DEV} " /proc/diskstats 2>/dev/null)
if [ -n "$diskstats_line" ]; then
    ds_reads=$(echo "$diskstats_line" | awk '{print $4}')
    ds_reads_merged=$(echo "$diskstats_line" | awk '{print $5}')
    ds_sectors_read=$(echo "$diskstats_line" | awk '{print $6}')
    ds_read_ms=$(echo "$diskstats_line" | awk '{print $7}')
    ds_writes=$(echo "$diskstats_line" | awk '{print $8}')
    ds_writes_merged=$(echo "$diskstats_line" | awk '{print $9}')
    ds_sectors_written=$(echo "$diskstats_line" | awk '{print $10}')
    ds_write_ms=$(echo "$diskstats_line" | awk '{print $11}')
    ds_io_in_progress=$(echo "$diskstats_line" | awk '{print $12}')
    ds_io_ms=$(echo "$diskstats_line" | awk '{print $13}')

    send_metric "samba.disk.reads" "$ds_reads" "c" "app:samba,device:$DISK_DEV"
    send_metric "samba.disk.reads_merged" "$ds_reads_merged" "c" "app:samba,device:$DISK_DEV"
    send_metric "samba.disk.sectors_read" "$ds_sectors_read" "c" "app:samba,device:$DISK_DEV"
    send_metric "samba.disk.read_ms" "$ds_read_ms" "c" "app:samba,device:$DISK_DEV"
    send_metric "samba.disk.writes" "$ds_writes" "c" "app:samba,device:$DISK_DEV"
    send_metric "samba.disk.writes_merged" "$ds_writes_merged" "c" "app:samba,device:$DISK_DEV"
    send_metric "samba.disk.sectors_written" "$ds_sectors_written" "c" "app:samba,device:$DISK_DEV"
    send_metric "samba.disk.write_ms" "$ds_write_ms" "c" "app:samba,device:$DISK_DEV"
    send_metric "samba.disk.io_in_progress" "$ds_io_in_progress" "g" "app:samba,device:$DISK_DEV"
    send_metric "samba.disk.io_ms" "$ds_io_ms" "c" "app:samba,device:$DISK_DEV"
fi

# --- Directory Check (Samba shares) ---

SHARE_DIR="/srv/samba/share"
if [ -d "$SHARE_DIR" ]; then
    dir_files=$(find "$SHARE_DIR" -type f 2>/dev/null | wc -l)
    dir_folders=$(find "$SHARE_DIR" -type d 2>/dev/null | wc -l)
    dir_bytes=$(du -sb "$SHARE_DIR" 2>/dev/null | awk '{print $1}')
    send_metric "system.disk.directory.files" "$dir_files" "g" "directory:$SHARE_DIR"
    send_metric "system.disk.directory.folders" "$dir_folders" "g" "directory:$SHARE_DIR"
    send_metric "system.disk.directory.bytes" "${dir_bytes:-0}" "g" "directory:$SHARE_DIR"

    # Most recently modified file age
    newest_file=$(find "$SHARE_DIR" -type f -printf "%T@\n" 2>/dev/null | sort -rn | head -1)
    if [ -n "$newest_file" ]; then
        now_epoch=$(date +%s)
        newest_epoch=$(printf "%.0f" "$newest_file")
        modified_ago=$((now_epoch - newest_epoch))
        send_metric "system.disk.directory.file.modified_sec_ago" "$modified_ago" "g" "directory:$SHARE_DIR"
    fi

    # Oldest file age
    oldest_file=$(find "$SHARE_DIR" -type f -printf "%T@\n" 2>/dev/null | sort -n | head -1)
    if [ -n "$oldest_file" ]; then
        oldest_epoch=$(printf "%.0f" "$oldest_file")
        oldest_ago=$((now_epoch - oldest_epoch))
        send_metric "system.disk.directory.file.oldest_modified_sec_ago" "$oldest_ago" "g" "directory:$SHARE_DIR"
    fi

    # Largest file size
    largest_file_bytes=$(find "$SHARE_DIR" -type f -printf "%s\n" 2>/dev/null | sort -rn | head -1)
    send_metric "system.disk.directory.file.bytes" "${largest_file_bytes:-0}" "g" "directory:$SHARE_DIR"

    # Service check: directory exists
    send_metric "system.disk.directory.exists" "1" "g" "directory:$SHARE_DIR"
else
    send_metric "system.disk.directory.exists" "0" "g" "directory:$SHARE_DIR"
fi

# --- MQTT Broker ---
mqtt_start=$(date +%s%N)
if timeout 3 python3 -c "
import socket,struct,time
s=socket.socket(socket.AF_INET,socket.SOCK_STREAM)
s.settimeout(2)
s.connect(("localhost",1883))
# MQTT CONNECT packet (minimal)
pkt=b"\x10\x0f\x00\x04MQTT\x04\x02\x00\x1e\x00\x03mon"
s.send(pkt)
r=s.recv(4)
s.close()
exit(0 if r[0:1]==b"\x20" else 1)
" 2>/dev/null; then
    mqtt_end=$(date +%s%N)
    mqtt_ms=$(( (mqtt_end - mqtt_start) / 1000000 ))
    send_metric "kura.mqtt.broker.up" "1" "g" "app:kura-artemis"
    send_metric "kura.mqtt.broker.response_time_ms" "$mqtt_ms" "g" "app:kura-artemis"
else
    send_metric "kura.mqtt.broker.up" "0" "g" "app:kura-artemis"
fi
# --- Connectivity ---

aws_check=$(curl -so /dev/null --connect-timeout 3 -w "%{http_code}" https://sts.amazonaws.com/ 2>/dev/null)
if [ "$aws_check" = "200" ] || [ "$aws_check" = "403" ]; then
    send_metric "connectivity.aws" "1" "g"
else
    send_metric "connectivity.aws" "0" "g"
fi

dns_check=$(nslookup google.com 2>/dev/null | grep -c "Address")
if [ "$dns_check" -gt 1 ]; then
    send_metric "connectivity.dns" "1" "g"
else
    send_metric "connectivity.dns" "0" "g"
fi

gw_check=$(ping -c 1 -W 2 192.168.88.1 2>/dev/null | grep -c "1 received")
send_metric "connectivity.gateway" "${gw_check:-0}" "g"
