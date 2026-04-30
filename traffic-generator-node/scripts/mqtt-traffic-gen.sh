#!/bin/bash
# mqtt-traffic-gen.sh - Simulates IoT device telemetry to Kura MQTT broker
# Runs on Basler, targets RPi4 at 192.168.88.87:1883
# Sends DogStatsD metrics to local DD agent on UDP 8125

BROKER="192.168.88.87"
PORT="1883"
STATSD_HOST="127.0.0.1"
STATSD_PORT="8125"
TAGS="service:iot-gateway,env:production,location:asheville,source_host:basler,target_host:core1plus"

send_metric() {
    local name="$1" value="$2" type="$3" extra_tags="$4"
    local all_tags="$TAGS"
    [ -n "$extra_tags" ] && all_tags="$all_tags,$extra_tags"
    echo "${name}:${value}|${type}|#${all_tags}" > /dev/udp/${STATSD_HOST}/${STATSD_PORT} 2>/dev/null
}

rand_float() {
    local base=$1 range=$2
    awk -v b="$base" -v r="$range" -v s="$RANDOM" 'BEGIN{printf "%.2f", b + (s/32768.0 - 0.5) * r}'
}

# Check broker reachability
broker_start=$(date +%s%N)
if timeout 3 mosquitto_pub -h "$BROKER" -p "$PORT" -t "iot/health/ping" -m "ping" -q 0 2>/dev/null; then
    broker_end=$(date +%s%N)
    broker_ms=$(( (broker_end - broker_start) / 1000000 ))
    send_metric "mqtt.broker.up" "1" "g"
    send_metric "mqtt.broker.connect_ms" "$broker_ms" "g"
else
    send_metric "mqtt.broker.up" "0" "g"
    exit 0
fi

pub_ok=0
pub_fail=0
ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)

# Device 1: Temperature/Humidity sensor
temp=$(rand_float 22.5 5)
humidity=$(rand_float 55 20)
payload="{\"device\":\"temp-sensor-01\",\"timestamp\":\"$ts\",\"temperature\":$temp,\"humidity\":$humidity,\"unit_temp\":\"C\",\"unit_humidity\":\"%RH\"}"
pub_start=$(date +%s%N)
if mosquitto_pub -h "$BROKER" -p "$PORT" -t "iot/devices/temp-sensor-01/telemetry" -m "$payload" -q 0 2>/dev/null; then
    pub_ok=$((pub_ok + 1))
else
    pub_fail=$((pub_fail + 1))
fi
pub_end=$(date +%s%N)

# Device 2: Pressure sensor
pressure=$(rand_float 1013.25 10)
altitude=$(rand_float 650 5)
payload="{\"device\":\"pressure-sensor-01\",\"timestamp\":\"$ts\",\"pressure_hpa\":$pressure,\"altitude_m\":$altitude}"
if mosquitto_pub -h "$BROKER" -p "$PORT" -t "iot/devices/pressure-sensor-01/telemetry" -m "$payload" -q 0 2>/dev/null; then
    pub_ok=$((pub_ok + 1))
else
    pub_fail=$((pub_fail + 1))
fi

# Device 3: Power meter
voltage=$(rand_float 120 3)
current=$(rand_float 15.5 5)
watts=$(awk -v v="$voltage" -v c="$current" 'BEGIN{printf "%.1f", v*c}')
payload="{\"device\":\"power-meter-01\",\"timestamp\":\"$ts\",\"voltage\":$voltage,\"current_a\":$current,\"power_w\":$watts,\"frequency_hz\":60.0}"
if mosquitto_pub -h "$BROKER" -p "$PORT" -t "iot/devices/power-meter-01/telemetry" -m "$payload" -q 0 2>/dev/null; then
    pub_ok=$((pub_ok + 1))
else
    pub_fail=$((pub_fail + 1))
fi

# Device 4: Environmental monitor
co2=$(rand_float 420 50)
pm25=$(rand_float 12 8)
noise=$(rand_float 45 15)
payload="{\"device\":\"env-monitor-01\",\"timestamp\":\"$ts\",\"co2_ppm\":$co2,\"pm25_ugm3\":$pm25,\"noise_db\":$noise}"
if mosquitto_pub -h "$BROKER" -p "$PORT" -t "iot/devices/env-monitor-01/telemetry" -m "$payload" -q 0 2>/dev/null; then
    pub_ok=$((pub_ok + 1))
else
    pub_fail=$((pub_fail + 1))
fi

# Device 5: Gateway status (QoS 1 for reliability)
uptime_s=$((RANDOM * 100))
gw_cpu=$(rand_float 35 30)
gw_mem=$(rand_float 60 20)
payload="{\"device\":\"gateway-01\",\"timestamp\":\"$ts\",\"uptime_s\":$uptime_s,\"cpu_pct\":$gw_cpu,\"memory_pct\":$gw_mem,\"mqtt_connected\":true,\"devices_seen\":4}"
if mosquitto_pub -h "$BROKER" -p "$PORT" -t "iot/devices/gateway-01/status" -m "$payload" -q 1 2>/dev/null; then
    pub_ok=$((pub_ok + 1))
else
    pub_fail=$((pub_fail + 1))
fi

pub_latency_ms=$(( ($(date +%s%N) - pub_start) / 1000000 ))

# Subscribe test: listen for 3 seconds, count messages
sub_count=$(timeout 3 mosquitto_sub -h "$BROKER" -p "$PORT" -t "iot/#" -q 0 -C 10 2>/dev/null | wc -l)

# Send DogStatsD metrics
send_metric "mqtt.publish.success" "$pub_ok" "c"
send_metric "mqtt.publish.failure" "$pub_fail" "c"
send_metric "mqtt.publish.latency_ms" "$pub_latency_ms" "g"
send_metric "mqtt.publish.messages" "$pub_ok" "g"
send_metric "mqtt.subscribe.messages_received" "$sub_count" "g"
