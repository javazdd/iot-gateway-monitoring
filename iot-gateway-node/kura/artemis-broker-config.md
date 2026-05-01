# Kura Artemis MQTT Broker Configuration

Eclipse Kura includes a built-in Apache ActiveMQ Artemis MQTT broker that can be enabled
and configured via the Kura REST API. This replaces the need for a standalone Mosquitto broker.

## Prerequisites

- Kura must be running with its web UI accessible on HTTPS port 443
- The REST API uses session-based authentication with XSRF tokens

## Configuration via REST API

### Step 1: Login and get session

```bash
# Login (on first boot you must change the default "admin" password)
curl -ks -c /tmp/kura_cookies -X POST \
  "https://localhost/services/session/v1/login/password" \
  -H "Content-Type: application/json" \
  -d '{"username":"admin","password":"<password>"}'

# Get XSRF token
XSRF=$(curl -ks -b /tmp/kura_cookies \
  "https://localhost/services/session/v1/xsrfToken" | \
  python3 -c "import json,sys;print(json.load(sys.stdin)['xsrfToken'])")
```

### Step 2: Enable the Artemis MQTT broker

PID: `org.eclipse.kura.broker.artemis.simple.mqtt.BrokerInstance`

```bash
curl -ks -b /tmp/kura_cookies -X PUT \
  "https://localhost/services/configuration/v2/configurableComponents/configurations/_update" \
  -H "Content-Type: application/json" \
  -H "X-XSRF-Token: $XSRF" \
  -d '{
    "configs": [{
      "pid": "org.eclipse.kura.broker.artemis.simple.mqtt.BrokerInstance",
      "properties": {
        "enabled": {"value": true, "type": "BOOLEAN"},
        "address": {"value": "0.0.0.0", "type": "STRING"},
        "port": {"value": 1883, "type": "INTEGER"},
        "user": {"value": "", "type": "STRING"},
        "password": {"value": "", "type": "PASSWORD"}
      }
    }]
  }'
```

### Step 3: Connect Kura's data pipeline to the broker

PID: `org.eclipse.kura.core.data.transport.mqtt.MqttDataTransport`

```bash
curl -ks -b /tmp/kura_cookies -X PUT \
  "https://localhost/services/configuration/v2/configurableComponents/configurations/_update" \
  -H "Content-Type: application/json" \
  -H "X-XSRF-Token: $XSRF" \
  -d '{
    "configs": [{
      "pid": "org.eclipse.kura.core.data.transport.mqtt.MqttDataTransport",
      "properties": {
        "broker-url": {"value": "mqtt://localhost:1883/", "type": "STRING"},
        "username": {"value": "", "type": "STRING"},
        "password": {"value": "", "type": "PASSWORD"},
        "client-id": {"value": "kura-gateway", "type": "STRING"},
        "keep-alive": {"value": 30, "type": "INTEGER"},
        "timeout": {"value": 20, "type": "INTEGER"},
        "clean-session": {"value": true, "type": "BOOLEAN"}
      }
    }]
  }'
```

### Step 4: Enable auto-connect in DataService

PID: `org.eclipse.kura.data.DataService`

```bash
curl -ks -b /tmp/kura_cookies -X PUT \
  "https://localhost/services/configuration/v2/configurableComponents/configurations/_update" \
  -H "Content-Type: application/json" \
  -H "X-XSRF-Token: $XSRF" \
  -d '{
    "configs": [{
      "pid": "org.eclipse.kura.data.DataService",
      "properties": {
        "connect.auto-on-startup": {"value": true, "type": "BOOLEAN"},
        "connect.retry-interval": {"value": 10, "type": "INTEGER"},
        "store.capacity": {"value": 5000, "type": "INTEGER"}
      }
    }]
  }'
```

## What Kura does with the broker enabled

Once connected to its own Artemis broker, Kura:

1. **Publishes a BIRTH certificate** on `$EDC/<account>/<client-id>/MQTT/BIRTH`
2. **Subscribes to control topics** on `$EDC/<account>/<client-id>/#`
3. **Processes incoming messages** through CloudService (message routing, command handling)
4. **Stores and forwards** messages via DataService with H2 database backing
5. **Publishes APPS metadata** listing available cloud applications

External clients (traffic generators) can publish to any topic on port 1883, and Kura
processes messages that match its subscription patterns through the data pipeline.

## Verification

```bash
# Check Artemis is listening
ss -tlnp | grep 1883

# Check Kura connected to broker
grep "Connected!" /var/log/kura.log | tail -1

# Test MQTT connectivity from external host
mosquitto_pub -h 192.168.88.87 -p 1883 -t "iot/test" -m "hello"
```
