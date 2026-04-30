# IoT Edge Gateway Monitoring with Datadog

End-to-end observability for an IoT edge gateway running Eclipse Kura, Kea DHCP, Samba, and Mosquitto MQTT — monitored with Datadog across three cooperating hosts.

## Architecture

```
 ┌──────────────────────────────────────────────────────────────────────────┐
 │                         LAN  192.168.88.0/24                            │
 │                                                                         │
 │  ┌─────────────────────┐   ┌───────────────────┐   ┌────────────────┐  │
 │  │  IoT Gateway (RPi4) │   │  Traffic Generator │   │  Remote Agent  │  │
 │  │   192.168.88.87      │   │   192.168.88.215   │   │  192.168.88.204│  │
 │  │                      │   │                    │   │  (Windows)     │  │
 │  │  Eclipse Kura        │◄──│  MQTT pub/sub      │   │                │  │
 │  │  Kea DHCP Server     │◄──│  DHCP DORA cycles  │   │  JMX ─────────┤──┤►:9010
 │  │  Samba (kura-share)  │◄──│  SMB R/W workloads │   │  HTTP ────────┤──┤►:443
 │  │  Mosquitto MQTT      │   │                    │   │  TCP checks ──┤──┤►:445,:1883,:5002
 │  │  DD IoT Agent        │   │  DD Full Agent     │   │  DD Full Agent│  │
 │  │                      │   │  (DogStatsD :8125) │   │               │  │
 │  └──────────┬───────────┘   └────────────────────┘   └───────────────┘  │
 │             │ CIFS mount                                                │
 │  ┌──────────▼───────────┐                                               │
 │  │  TrueNAS             │                                               │
 │  │  192.168.88.10       │                                               │
 │  │  SMB share: kura-data│                                               │
 │  └──────────────────────┘                                               │
 └──────────────────────────────────────────────────────────────────────────┘
```

### Why three hosts?

| Host | Role | Agent Type | Why |
|------|------|-----------|-----|
| **IoT Gateway** (RPi4) | Runs all services | Datadog **IoT Agent** | Lightweight agent for ARM64 / resource-constrained devices. Cannot run JMX, HTTP, or TCP integrations. |
| **Traffic Generator** | Simulates client load | Datadog **Full Agent** | Generates MQTT, SMB, and DHCP traffic against the gateway. Receives DogStatsD custom metrics from the traffic scripts. |
| **Remote Agent** (Windows) | Advanced checks | Datadog **Full Agent** | Runs JMX (Java), HTTP, and TCP checks against the gateway over the network — checks the IoT Agent cannot perform. |

## What Gets Monitored

### Eclipse Kura (IoT Edge Framework)

| Metric Source | What | How |
|--------------|------|-----|
| JMX (remote) | Heap/non-heap memory, GC counts/times, threads, CPU load, file descriptors, class loading, buffer pools, memory pools | Full agent connects to `:9010` on the gateway |
| HTTP (remote) | Web UI availability, response time, TLS cert expiration | Full agent polls `https://gateway:443` |
| TCP (remote) | OSGi console `:5002`, JMX `:9010` port reachability | Full agent TCP checks |
| Logs (local) | `/var/log/kura.log`, `/var/log/kura-audit.log` | IoT agent tails with multiline Java stack-trace grouping |
| DogStatsD (local) | `kura.web_ui.up`, `kura.process.up`, `kura.osgi.bundles.*` | `kura-monitor.sh` cron script → DogStatsD |

### Kea DHCP Server

| Metric Source | What | How |
|--------------|------|-----|
| Control socket (local) | `kea.dhcp4.leases.active`, `kea.dhcp4.packets.*`, subnet utilization | `kura-monitor.sh` queries `/run/kea/kea4-ctrl-socket` |
| Logs (local) | DISCOVER, OFFER, ACK, RELEASE, NAK events | IoT agent reads from journald |
| DHCP test (remote) | `dhcp.test.discover_to_ack_ms`, `dhcp.test.success/failure`, `dhcp.test.release_ms`, `dhcp.test.cycle_ms` | Python DHCP simulator in Docker on the traffic generator |

### Samba File Sharing

| Metric Source | What | How |
|--------------|------|-----|
| `smbstatus` / `smbcontrol` (local) | VFS syscall counts (pread/pwrite/fsync/open/close/stat/...), SMB2 protocol ops (read/write/create/find/lock/...), smbd loop metrics, share disk usage, file counts, 1MB R/W throughput | `kura-monitor.sh` via DogStatsD |
| TCP (remote) | Port 445 reachability and response time | Full agent TCP check |
| Logs (local) | smbd, nmbd, per-client logs | IoT agent tails `/var/log/samba/log.*` |
| SMB test (remote) | `smb.test.write_ms`, `smb.test.read_ms`, `smb.test.connect_ms`, throughput (KB/s) | `smb-traffic-gen.sh` on the traffic generator |

### Mosquitto MQTT Broker

| Metric Source | What | How |
|--------------|------|-----|
| Health check (local) | `kura.mqtt.broker.up`, `kura.mqtt.broker.response_time_ms` | `kura-monitor.sh` publishes a test message |
| TCP (remote) | Port 1883 reachability | Full agent TCP check |
| MQTT test (remote) | `mqtt.publish.success/failure`, `mqtt.publish.latency_ms`, `mqtt.subscribe.messages_received` | `mqtt-traffic-gen.sh` on the traffic generator publishes telemetry from 5 virtual IoT devices |

### System & Connectivity

| Metric Source | What | How |
|--------------|------|-----|
| System (local) | CPU, memory, disk, network (built-in IoT agent metrics) | Automatic |
| Connectivity (local) | `connectivity.aws`, `connectivity.dns`, `connectivity.gateway` | `kura-monitor.sh` checks |

## Repository Structure

```
.
├── README.md
├── iot-gateway-node/                      # RPi4 running the IoT services
│   ├── datadog-agent/
│   │   ├── datadog.yaml                   # IoT agent main config
│   │   └── conf.d/
│   │       ├── kura_logs.d/conf.yaml      # Kura log collection
│   │       ├── kea_logs.d/conf.yaml       # Kea DHCP log collection
│   │       └── samba_logs.d/conf.yaml     # Samba log collection
│   ├── kea/
│   │   └── kea-dhcp4.conf                 # Kea DHCP server config
│   ├── samba/
│   │   └── smb.conf                       # Samba share config
│   ├── mosquitto/
│   │   └── remote.conf                    # Mosquitto remote listener
│   ├── kura/
│   │   ├── jmx-args.txt                   # JVM args for remote JMX
│   │   └── fstab-cifs-mount.txt           # TrueNAS CIFS mount
│   ├── systemd/
│   │   └── kea-dhcp4-override.conf        # Run Kea as root for broadcast
│   └── scripts/
│       └── kura-monitor.sh                # DogStatsD bridge (cron every 30s)
│
├── traffic-generator-node/                # Host generating synthetic traffic
│   ├── datadog-agent/
│   │   └── datadog.yaml                   # Full agent config
│   ├── scripts/
│   │   ├── mqtt-traffic-gen.sh            # MQTT telemetry publisher
│   │   ├── smb-traffic-gen.sh             # SMB R/W workload generator
│   │   ├── dhcp-traffic-gen.py            # DHCP DORA cycle simulator
│   │   └── Dockerfile                     # Container for DHCP simulator
│   └── crontab.txt                        # Cron schedule for scripts
│
└── remote-agent-node/                     # Host running advanced DD checks
    └── datadog-agent/
        └── conf.d/
            ├── jmx.d/conf.yaml            # Eclipse Kura JVM metrics
            ├── tcp_check.d/conf.yaml      # Port reachability checks
            └── http_check.d/conf.yaml     # Kura web UI availability
```

## Setup Guide

### 1. IoT Gateway Node (Raspberry Pi 4 / ARM64 Linux)

**Install Eclipse Kura** (native ARM64 installer):

```bash
wget https://github.com/eclipse-kura/kura/releases/download/v5.5.1/kura_5.5.1_raspberry-pi-nn_installer.deb
sudo dpkg -i kura_*.deb
sudo apt-get install -f -y
```

**Enable remote JMX** — add the flags from `kura/jmx-args.txt` to `/opt/eclipse/kura/bin/start_kura_background.sh` inside the `java` launch command.

**Install and configure Kea DHCP**:

```bash
sudo apt-get install -y kea-dhcp4-server
sudo cp kea/kea-dhcp4.conf /etc/kea/kea-dhcp4.conf
sudo mkdir -p /etc/systemd/system/kea-dhcp4-server.service.d
sudo cp systemd/kea-dhcp4-override.conf /etc/systemd/system/kea-dhcp4-server.service.d/override.conf
sudo systemctl daemon-reload
sudo systemctl enable --now kea-dhcp4-server
```

> **Note:** Kea must run as root (via the systemd override) to send broadcast DHCP responses using raw sockets. The default `_kea` user cannot call `sendmsg()` to `255.255.255.255` even with `CAP_NET_RAW`.

**Install and configure Samba**:

```bash
sudo apt-get install -y samba
sudo cp samba/smb.conf /etc/samba/smb.conf
sudo mkdir -p /srv/samba/share
sudo smbpasswd -a sysadmin
sudo systemctl enable --now smbd nmbd
```

**Mount TrueNAS storage** (optional — avoids SD card wear):

```bash
# Create credentials file
echo -e "username=sysadmin\npassword=<NAS_PASSWORD>" | sudo tee /root/.smb_truenas
sudo chmod 600 /root/.smb_truenas

# Add to /etc/fstab (see kura/fstab-cifs-mount.txt)
sudo mount -a
```

**Install Mosquitto MQTT broker**:

```bash
sudo apt-get install -y mosquitto mosquitto-clients
sudo cp mosquitto/remote.conf /etc/mosquitto/conf.d/remote.conf
sudo systemctl restart mosquitto
```

**Install Datadog IoT Agent**:

```bash
DD_API_KEY=<key> DD_SITE=datadoghq.com \
  bash -c "$(curl -sL https://install.datadoghq.com/scripts/install_script_agent7.sh)" -- --iot
```

Copy the log collection configs:

```bash
sudo cp -r datadog-agent/conf.d/* /etc/datadog-agent/conf.d/
sudo systemctl restart datadog-agent
```

**Install the monitoring bridge script**:

```bash
sudo cp scripts/kura-monitor.sh /usr/local/bin/
sudo chmod +x /usr/local/bin/kura-monitor.sh
# Add to root crontab:
#   * * * * * /usr/local/bin/kura-monitor.sh
#   * * * * * sleep 30 && /usr/local/bin/kura-monitor.sh
```

**Open firewall ports** (Kura manages iptables with a default DROP policy):

```bash
sudo iptables -I INPUT 1 -p udp --dport 67 -j ACCEPT   # DHCP
sudo iptables -I INPUT 2 -p udp --dport 68 -j ACCEPT   # DHCP
sudo iptables -I INPUT 3 -p tcp --dport 1883 -j ACCEPT  # MQTT
sudo iptables -I INPUT 4 -p tcp --dport 445 -j ACCEPT   # Samba
sudo iptables -I INPUT 5 -p tcp --dport 9010 -j ACCEPT  # JMX
```

### 2. Traffic Generator Node (Linux x86_64)

This host simulates IoT client traffic — MQTT telemetry, SMB file operations, and DHCP lease cycles.

**Prerequisites**:

```bash
sudo apt-get install -y mosquitto-clients smbclient docker.io
```

**Install Datadog Full Agent**:

```bash
DD_API_KEY=<key> DD_SITE=datadoghq.com \
  bash -c "$(curl -sL https://install.datadoghq.com/scripts/install_script_agent7.sh)"
```

**Deploy traffic scripts**:

```bash
sudo cp scripts/mqtt-traffic-gen.sh /usr/local/bin/
sudo cp scripts/smb-traffic-gen.sh /usr/local/bin/
sudo chmod +x /usr/local/bin/mqtt-traffic-gen.sh /usr/local/bin/smb-traffic-gen.sh
# Install crontab from crontab.txt
```

**Deploy DHCP simulator container**:

```bash
cd scripts/
sudo docker build -t dhcp-tester .
sudo docker run -d --name dhcp-tester \
  --network=host \
  --restart=unless-stopped \
  -e KEA_SERVER=192.168.88.87 \
  -e CYCLE_INTERVAL=30 \
  dhcp-tester
```

> The container uses `--network=host` so it can send/receive DHCP packets on the LAN. It crafts raw DHCP packets (DISCOVER, REQUEST, RELEASE) using Python's `socket` module — no `scapy` dependency needed.

### 3. Remote Agent Node (Windows or Linux)

This host runs a full Datadog agent with JMX, HTTP, and TCP check integrations against the gateway.

**Prerequisites**: Java 11+ (required for JMX Fetch).

**Copy check configs** to the agent's `conf.d/` directory:

| OS | Config path |
|----|------------|
| Windows | `C:\ProgramData\Datadog\conf.d\` |
| Linux | `/etc/datadog-agent/conf.d/` |

```
conf.d/
├── jmx.d/conf.yaml
├── tcp_check.d/conf.yaml
└── http_check.d/conf.yaml
```

Restart the Datadog agent after copying.

## How the DogStatsD Bridge Works

The IoT agent cannot run Python-based integrations, so `kura-monitor.sh` acts as a bridge. It runs every 30 seconds via cron and:

1. **Checks Kura** — web UI HTTPS response, process existence, OSGi bundle count via the console
2. **Queries Kea** — `statistic-get-all` and `lease4-get-all` via the Unix control socket
3. **Profiles Samba** — `smbcontrol` profiling data for VFS and SMB2 protocol operations
4. **Tests MQTT** — publishes a ping message to verify the Mosquitto broker
5. **Checks connectivity** — AWS, DNS resolution, gateway ping

All metrics are emitted as DogStatsD UDP packets to `localhost:8125`, where the IoT agent picks them up and forwards to Datadog.

## Datadog Dashboard

A pre-built dashboard is available at:

**[IoT Gateway - RPi4 & Traffic Monitor](https://app.datadoghq.com/dashboard/w8y-c2p-acj)**

Sections:
- **Service Health** — single-row table with green/red indicators for all services
- **Eclipse Kura** — JVM heap, GC, threads, CPU, web UI response time
- **MQTT Broker & Traffic** — broker health, publish success/failure, latency, subscriber counts
- **Samba Performance & SMB Traffic** — VFS syscalls, SMB2 ops, R/W throughput, share usage
- **Kea DHCP Server** — active leases, packets, discover/ACK counts, DHCP test latency
- **RPi4 System Metrics** — CPU, memory, disk, network
- **Remote Checks** — TCP/HTTP response times from the remote agent
- **Logs** — live streams for Kura, Kea, and Samba

## Key Design Decisions

| Decision | Rationale |
|----------|-----------|
| **IoT Agent on gateway** | Full agent is too heavy for RPi4. IoT agent handles system metrics + log collection. |
| **Remote JMX from a separate host** | IoT agent lacks JMXFetch. A full agent on another host connects to the gateway's JMX port over the network. |
| **Standalone Mosquitto** | Kura's built-in Artemis MQTT broker is difficult to configure programmatically. A standalone Mosquitto on port 1883 is simpler and immediately functional. |
| **TrueNAS-backed Samba share** | RPi4 uses an SD card. Constant R/W from Samba and traffic tests would cause wear. CIFS-mounting a TrueNAS SSD share solves this. |
| **Kea in raw socket mode** | UDP socket mode cannot broadcast DHCPOFFER responses (`sendmsg()` returns EACCES). Raw socket mode handles broadcast correctly. |
| **DHCP simulator in Docker** | Isolates the Python DHCP client. Uses `--network=host` to stay on the LAN L2 segment for broadcast reception. |
| **DogStatsD bridge script** | Converts shell-accessible service data (curl, smbcontrol, socket queries) into Datadog metrics without needing custom Agent integrations. |

## Customization

- **IP addresses** — replace `192.168.88.87` (gateway), `192.168.88.215` (traffic gen), `192.168.88.204` (remote agent), `192.168.88.10` (TrueNAS) with your network's addresses.
- **DHCP pool** — adjust the `pools` range in `kea-dhcp4.conf` to a range that does not conflict with your existing DHCP server.
- **Virtual devices** — edit `mqtt-traffic-gen.sh` to change the number or type of simulated IoT sensors.
- **Traffic frequency** — adjust `CYCLE_INTERVAL` for DHCP and the cron intervals for MQTT/SMB.

## License

MIT
