# IoT Edge Gateway Monitoring with Datadog

End-to-end observability for an IoT edge gateway running Eclipse Kura (with its built-in Artemis MQTT broker), Kea DHCP, and Samba — monitored with Datadog across three cooperating hosts.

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
 │  │   + Artemis MQTT     │◄──│  DHCP DORA cycles  │   │  JMX ─────────┤──┤►:9010
 │  │  Kea DHCP Server     │◄──│  SMB R/W workloads │   │  HTTP ────────┤──┤►:443
 │  │  Samba (kura-share)  │   │                    │   │  TCP checks ──┤──┤►:445,:1883,:5002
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
| Directory check (local) | `system.disk.directory.files`, `system.disk.directory.bytes`, `system.disk.directory.folders`, file ages (`modified_sec_ago`, `oldest_modified_sec_ago`), largest file size, directory existence | `kura-monitor.sh` monitors `/srv/samba/share` |
| TCP (remote) | Port 445 reachability and response time | Full agent TCP check |
| Logs (local) | smbd, nmbd, per-client logs | IoT agent tails `/var/log/samba/log.*` |
| SMB test (remote) | `smb.test.write_ms`, `smb.test.read_ms`, `smb.test.connect_ms`, throughput (KB/s) | `smb-traffic-gen.sh` on the traffic generator |

### Kura Artemis MQTT Broker

| Metric Source | What | How |
|--------------|------|-----|
| Health check (local) | `kura.mqtt.broker.up`, `kura.mqtt.broker.response_time_ms` | `kura-monitor.sh` sends MQTT CONNECT/CONNACK handshake |
| TCP (remote) | Port 1883 reachability | Full agent TCP check |
| MQTT test (remote) | `mqtt.publish.success/failure`, `mqtt.publish.latency_ms`, `mqtt.subscribe.messages_received` | `mqtt-traffic-gen.sh` on the traffic generator publishes telemetry from 5 virtual IoT devices |
| Kura data pipeline | Messages routed through CloudService, DataService store-and-forward | Built-in Kura processing visible in `/var/log/kura.log` |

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
│   │       ├── directory.d/conf.yaml      # Samba share file/directory monitoring
│   │       ├── kura_logs.d/conf.yaml      # Kura log collection
│   │       ├── kea_logs.d/conf.yaml       # Kea DHCP log collection
│   │       └── samba_logs.d/conf.yaml     # Samba log collection
│   ├── kea/
│   │   └── kea-dhcp4.conf                 # Kea DHCP server config
│   ├── samba/
│   │   └── smb.conf                       # Samba share config
│   ├── kura/
│   │   ├── artemis-broker-config.md       # Kura Artemis broker REST API setup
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
│   │   ├── mqtt-traffic-gen.sh            # MQTT telemetry publisher (cron)
│   │   ├── smb-traffic-gen.sh             # SMB R/W workload generator (containerized)
│   │   ├── dhcp-traffic-gen.py            # DHCP DORA cycle simulator (containerized)
│   │   ├── Dockerfile                     # Container image for DHCP simulator
│   │   └── Dockerfile.smb                 # Container image for SMB simulator
│   ├── docker-compose.yml                 # One-command scaling for DHCP + SMB
│   └── crontab.txt                        # Cron schedule for MQTT script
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

**Enable Kura's built-in Artemis MQTT broker** (via REST API after first login):

```bash
# 1. Login (first time requires password change)
curl -ks -c cookies -X POST "https://localhost/services/session/v1/login/password" \
  -H "Content-Type: application/json" \
  -d '{"username":"admin","password":"admin"}'

# 2. Get XSRF token
XSRF=$(curl -ks -b cookies "https://localhost/services/session/v1/xsrfToken" | python3 -c "import json,sys;print(json.load(sys.stdin)['xsrfToken'])")

# 3. Enable Artemis on 0.0.0.0:1883
curl -ks -b cookies -X PUT \
  "https://localhost/services/configuration/v2/configurableComponents/configurations/_update" \
  -H "Content-Type: application/json" -H "X-XSRF-Token: $XSRF" \
  -d '{"configs":[{"pid":"org.eclipse.kura.broker.artemis.simple.mqtt.BrokerInstance","properties":{"enabled":{"value":true,"type":"BOOLEAN"},"address":{"value":"0.0.0.0","type":"STRING"},"port":{"value":1883,"type":"INTEGER"},"user":{"value":"","type":"STRING"},"password":{"value":"","type":"PASSWORD"}}}]}'
```

See `kura/artemis-broker-config.md` for the full REST API configuration steps including MqttDataTransport and CloudService.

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

> The monitoring script includes a **directory check** section that reports file/directory stats for `/srv/samba/share` using the same metric names as the official Datadog Directory integration (`system.disk.directory.*`). Since the IoT Agent doesn't support Python-based integrations, metrics are sent via DogStatsD. The `directory.d/conf.yaml` in this repo documents the intended configuration.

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

**Deploy MQTT traffic script** (stays as cron — lightweight, doesn't need scaling):

```bash
sudo cp scripts/mqtt-traffic-gen.sh /usr/local/bin/
sudo chmod +x /usr/local/bin/mqtt-traffic-gen.sh
# Install crontab from crontab.txt
```

**Deploy DHCP + SMB traffic containers** (Docker Compose):

```bash
cd traffic-generator-node/
sudo docker compose up -d --scale dhcp-tester=5 --scale smb-tester=3
```

This builds and starts 5 DHCP simulator workers and 3 SMB workload workers. All containers use `--network=host` so they can communicate directly on the LAN.

> The DHCP simulator crafts raw DHCP packets (DISCOVER, REQUEST, RELEASE) using Python's `socket` module — no `scapy` dependency needed. Each worker uses a staggered start and random MAC addresses to avoid collisions.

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
4. **Tests MQTT** — sends an MQTT CONNECT/CONNACK handshake to verify the Artemis broker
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
| **Kura's Artemis MQTT broker** | Kura's built-in Artemis broker handles all MQTT traffic. This means Kura actively processes messages through its CloudService and DataService pipeline (store-and-forward, birth certificates, control topic subscriptions), making the simulation realistic. Configured via Kura REST API. |
| **TrueNAS-backed Samba share** | RPi4 uses an SD card. Constant R/W from Samba and traffic tests would cause wear. CIFS-mounting a TrueNAS SSD share solves this. |
| **Kea in raw socket mode** | UDP socket mode cannot broadcast DHCPOFFER responses (`sendmsg()` returns EACCES). Raw socket mode handles broadcast correctly. |
| **DHCP simulator in Docker** | Isolates the Python DHCP client. Uses `--network=host` to stay on the LAN L2 segment for broadcast reception. |
| **Kea shared-network** | The physical interface is on `192.168.88.0/24` but the test pool is `10.99.0.0/16`. A shared-network links both subnets so Kea allocates from the test range without conflicting with real LAN addresses. |
| **Docker Compose scaling** | DHCP and SMB generators are containerized services that scale with `--scale`. Each replica auto-generates a unique worker ID and tags metrics accordingly. |
| **DogStatsD bridge script** | Converts shell-accessible service data (curl, smbcontrol, socket queries) into Datadog metrics without needing custom Agent integrations. |

## Customization

- **IP addresses** — replace `192.168.88.87` (gateway), `192.168.88.215` (traffic gen), `192.168.88.204` (remote agent), `192.168.88.10` (TrueNAS) with your network's addresses.
- **DHCP pool** — the Kea config uses a `shared-network` with an empty `192.168.88.0/24` subnet (to match the physical interface) and allocates from `10.99.0.0/16` (65,534 addresses). Adjust the pool CIDR if needed.
- **Virtual devices** — edit `mqtt-traffic-gen.sh` to change the number or type of simulated IoT sensors.
- **Traffic frequency** — adjust `CYCLE_INTERVAL` for DHCP (default 5s) and `SMB_INTERVAL` for SMB (default 10s) in `docker-compose.yml`.

## Scaling Traffic Generation

Both DHCP and SMB traffic generators run as Docker Compose services that can be scaled independently:

```bash
cd traffic-generator-node/

# Scale up: 10 DHCP workers + 5 SMB workers
sudo docker compose up -d --scale dhcp-tester=10 --scale smb-tester=5

# Scale down
sudo docker compose up -d --scale dhcp-tester=2 --scale smb-tester=1

# Stop all traffic
sudo docker compose down
```

Each worker automatically:
- Gets a unique `WORKER_ID` derived from its container hostname
- Tags all DogStatsD metrics with `worker_id:<id>` for per-replica visibility in Datadog
- Staggers its start time to avoid thundering-herd effects
- Uses unique temp file names (SMB) and random MAC addresses (DHCP) to avoid collisions

### Environment Variables

| Service | Variable | Default | Description |
|---------|----------|---------|-------------|
| dhcp-tester | `KEA_SERVER` | `192.168.88.87` | Kea DHCP server IP |
| dhcp-tester | `CYCLE_INTERVAL` | `5` | Seconds between DORA cycles |
| dhcp-tester | `HOLD_TIME` | `1` | Seconds to hold lease before releasing |
| smb-tester | `SMB_TARGET_1` | `//192.168.88.87/kura-share` | RPi4 Samba share |
| smb-tester | `SMB_TARGET_2` | `//192.168.88.10/kura-data` | TrueNAS direct share |
| smb-tester | `SMB_INTERVAL` | `10` | Seconds between R/W cycles |
| smb-tester | `SMB_USER` | `sysadmin` | SMB authentication user |
| smb-tester | `SMB_PASS` | — | SMB authentication password |

### DHCP Pool Capacity

The Kea DHCP pool is `10.99.0.0/16` (65,534 addresses) with a 60-second lease lifetime. Since each DHCP worker completes a full DORA+RELEASE cycle in ~1 second and holds the lease for only 1 second, the pool can sustain hundreds of concurrent workers without exhaustion.

## License

MIT
