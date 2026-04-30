#!/usr/bin/env python3
"""DHCP traffic simulator using scapy.
Sends DISCOVER->OFFER->REQUEST->ACK->RELEASE cycles to Kea DHCP server.
Reports DogStatsD metrics to the local Datadog agent.
"""

import socket
import struct
import time
import random
import sys
import os

STATSD_HOST = "127.0.0.1"
STATSD_PORT = 8125
KEA_SERVER = os.environ.get("KEA_SERVER", "192.168.88.87")
IFACE = os.environ.get("IFACE", "ens192")
CYCLE_INTERVAL = int(os.environ.get("CYCLE_INTERVAL", "5"))
HOLD_TIME = int(os.environ.get("HOLD_TIME", "1"))
WORKER_ID = os.environ.get("WORKER_ID", os.environ.get("HOSTNAME", "dhcp-0"))
TAGS = f"service:iot-gateway,env:production,location:asheville,source_host:basler-container,target_host:core1plus,app:kea-dhcp,worker_id:{WORKER_ID}"

def send_statsd(name, value, mtype, extra_tags=""):
    tags = TAGS
    if extra_tags:
        tags += "," + extra_tags
    msg = f"{name}:{value}|{mtype}|#{tags}"
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.sendto(msg.encode(), (STATSD_HOST, STATSD_PORT))
        sock.close()
    except Exception:
        pass

def random_mac():
    return bytes([0x02, 0x42] + [random.randint(0, 255) for _ in range(4)])

def build_dhcp_discover(xid, chaddr):
    """Build a raw DHCP DISCOVER packet."""
    packet = bytearray(300)
    packet[0] = 1            # op: BOOTREQUEST
    packet[1] = 1            # htype: Ethernet
    packet[2] = 6            # hlen: MAC length
    packet[3] = 0            # hops
    struct.pack_into('!I', packet, 4, xid)  # xid
    struct.pack_into('!H', packet, 8, 0)    # secs
    struct.pack_into('!H', packet, 10, 0x8000)  # flags: broadcast
    # ciaddr, yiaddr, siaddr, giaddr = 0
    packet[28:28+6] = chaddr  # chaddr

    # Magic cookie
    offset = 236
    struct.pack_into('!I', packet, offset, 0x63825363)
    offset += 4

    # Option 53: DHCP Message Type = DISCOVER (1)
    packet[offset] = 53; packet[offset+1] = 1; packet[offset+2] = 1
    offset += 3

    # Option 55: Parameter Request List
    params = [1, 3, 6, 15, 28, 51]
    packet[offset] = 55; packet[offset+1] = len(params)
    offset += 2
    for p in params:
        packet[offset] = p; offset += 1

    # Option 255: End
    packet[offset] = 255
    offset += 1

    return bytes(packet[:offset])

def build_dhcp_request(xid, chaddr, offered_ip, server_ip):
    """Build a raw DHCP REQUEST packet."""
    packet = bytearray(300)
    packet[0] = 1; packet[1] = 1; packet[2] = 6; packet[3] = 0
    struct.pack_into('!I', packet, 4, xid)
    struct.pack_into('!H', packet, 10, 0x8000)  # broadcast
    packet[28:28+6] = chaddr

    offset = 236
    struct.pack_into('!I', packet, offset, 0x63825363)
    offset += 4

    # Option 53: DHCP Message Type = REQUEST (3)
    packet[offset] = 53; packet[offset+1] = 1; packet[offset+2] = 3
    offset += 3

    # Option 50: Requested IP
    packet[offset] = 50; packet[offset+1] = 4
    offset += 2
    packet[offset:offset+4] = socket.inet_aton(offered_ip)
    offset += 4

    # Option 54: Server Identifier
    packet[offset] = 54; packet[offset+1] = 4
    offset += 2
    packet[offset:offset+4] = socket.inet_aton(server_ip)
    offset += 4

    # Option 255: End
    packet[offset] = 255
    offset += 1

    return bytes(packet[:offset])

def build_dhcp_release(xid, chaddr, client_ip, server_ip):
    """Build a raw DHCP RELEASE packet."""
    packet = bytearray(300)
    packet[0] = 1; packet[1] = 1; packet[2] = 6; packet[3] = 0
    struct.pack_into('!I', packet, 4, xid)
    # ciaddr = client IP
    packet[12:16] = socket.inet_aton(client_ip)
    packet[28:28+6] = chaddr

    offset = 236
    struct.pack_into('!I', packet, offset, 0x63825363)
    offset += 4

    # Option 53: DHCP Message Type = RELEASE (7)
    packet[offset] = 53; packet[offset+1] = 1; packet[offset+2] = 7
    offset += 3

    # Option 54: Server Identifier
    packet[offset] = 54; packet[offset+1] = 4
    offset += 2
    packet[offset:offset+4] = socket.inet_aton(server_ip)
    offset += 4

    # Option 255: End
    packet[offset] = 255
    offset += 1

    return bytes(packet[:offset])

def parse_dhcp_reply(data):
    """Parse DHCP reply, return (message_type, yiaddr, server_id)."""
    if len(data) < 240:
        return None, None, None

    yiaddr = socket.inet_ntoa(data[16:20])

    # Parse options after magic cookie
    i = 240
    msg_type = None
    server_id = None
    while i < len(data):
        opt = data[i]
        if opt == 255:
            break
        if opt == 0:
            i += 1
            continue
        length = data[i+1]
        if opt == 53 and length == 1:
            msg_type = data[i+2]
        elif opt == 54 and length == 4:
            server_id = socket.inet_ntoa(data[i+2:i+6])
        i += 2 + length

    return msg_type, yiaddr, server_id

def dhcp_cycle(cycle_num):
    """Run one full DISCOVER->REQUEST->RELEASE cycle targeting Kea."""
    xid = random.randint(1, 0xFFFFFFFF)
    chaddr = random_mac()
    mac_str = ':'.join(f'{b:02x}' for b in chaddr)
    print(f"\n=== DHCP Cycle #{cycle_num} | XID={xid:#010x} | MAC={mac_str} | {time.strftime('%Y-%m-%d %H:%M:%S')} ===")

    # Receive socket: listen on port 68 for broadcast responses
    recv_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    recv_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    recv_sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    recv_sock.settimeout(5)
    try:
        recv_sock.bind(('', 68))
    except OSError as e:
        print(f"  Cannot bind port 68: {e}, using ephemeral port")
        recv_sock.close()
        recv_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        recv_sock.settimeout(5)

    # Send socket: unicast to Kea
    send_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

    t0 = time.time()

    # DISCOVER (unicast to Kea server)
    discover_pkt = build_dhcp_discover(xid, chaddr)
    send_sock.sendto(discover_pkt, (KEA_SERVER, 67))
    print(f"  DHCPDISCOVER sent (unicast to {KEA_SERVER})")

    offered_ip = None
    server_id = None
    try:
        while True:
            data, addr = recv_sock.recvfrom(1500)
            msg_type, yiaddr, sid = parse_dhcp_reply(data)
            reply_xid = struct.unpack('!I', data[4:8])[0]
            if reply_xid != xid:
                continue
            if msg_type == 2:
                offered_ip = yiaddr
                server_id = sid or addr[0]
                offer_time = (time.time() - t0) * 1000
                print(f"  DHCPOFFER received: {offered_ip} from {server_id} ({offer_time:.0f}ms)")
                break
    except socket.timeout:
        elapsed = (time.time() - t0) * 1000
        print(f"  TIMEOUT waiting for DHCPOFFER ({elapsed:.0f}ms)")
        send_statsd("dhcp.test.failure", "1", "c")
        send_statsd("dhcp.test.lease_acquired", "0", "g")
        recv_sock.close()
        send_sock.close()
        return

    # REQUEST (unicast to Kea)
    request_pkt = build_dhcp_request(xid, chaddr, offered_ip, server_id)
    send_sock.sendto(request_pkt, (KEA_SERVER, 67))
    print(f"  DHCPREQUEST sent for {offered_ip}")

    try:
        while True:
            data, addr = recv_sock.recvfrom(1500)
            msg_type, yiaddr, sid = parse_dhcp_reply(data)
            reply_xid = struct.unpack('!I', data[4:8])[0]
            if reply_xid != xid:
                continue
            if msg_type == 5:
                ack_time = (time.time() - t0) * 1000
                print(f"  DHCPACK received: {yiaddr} ({ack_time:.0f}ms total)")
                send_statsd("dhcp.test.discover_to_ack_ms", f"{ack_time:.0f}", "g")
                send_statsd("dhcp.test.lease_acquired", "1", "g")
                send_statsd("dhcp.test.success", "1", "c")
                break
            elif msg_type == 6:
                print(f"  DHCPNAK received!")
                send_statsd("dhcp.test.failure", "1", "c")
                send_statsd("dhcp.test.nak", "1", "c")
                recv_sock.close()
                send_sock.close()
                return
    except socket.timeout:
        elapsed = (time.time() - t0) * 1000
        print(f"  TIMEOUT waiting for DHCPACK ({elapsed:.0f}ms)")
        send_statsd("dhcp.test.failure", "1", "c")
        recv_sock.close()
        send_sock.close()
        return

    print(f"  Holding lease for {HOLD_TIME}s...")
    time.sleep(HOLD_TIME)

    # RELEASE (unicast to Kea)
    t2 = time.time()
    release_pkt = build_dhcp_release(xid, chaddr, offered_ip, server_id)
    send_sock.sendto(release_pkt, (KEA_SERVER, 67))
    release_ms = (time.time() - t2) * 1000
    print(f"  DHCPRELEASE sent for {offered_ip} ({release_ms:.0f}ms)")
    send_statsd("dhcp.test.release_ms", f"{release_ms:.0f}", "g")
    send_statsd("dhcp.test.release_success", "1", "c")

    total_ms = (time.time() - t0) * 1000
    send_statsd("dhcp.test.cycle_ms", f"{total_ms:.0f}", "g")
    print(f"  Cycle complete: {total_ms:.0f}ms total")

    recv_sock.close()
    send_sock.close()

if __name__ == "__main__":
    print(f"DHCP Traffic Simulator  [worker={WORKER_ID}]")
    print(f"  Target: {KEA_SERVER}  Interval: {CYCLE_INTERVAL}s  Hold: {HOLD_TIME}s")
    print(f"  DogStatsD: {STATSD_HOST}:{STATSD_PORT}")
    random.seed()
    time.sleep(random.uniform(0, min(CYCLE_INTERVAL, 3)))

    cycle = 0
    while True:
        cycle += 1
        try:
            dhcp_cycle(cycle)
        except Exception as e:
            print(f"  ERROR in cycle {cycle}: {e}")
            send_statsd("dhcp.test.error", "1", "c")
        time.sleep(CYCLE_INTERVAL)
