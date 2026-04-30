# Dockerfile for the DHCP traffic simulator container.
# Runs on --network=host to share the LAN segment with the Kea DHCP server.
#
# Build:  docker build -t dhcp-tester .
# Run:    docker run -d --name dhcp-tester --network=host --restart=unless-stopped \
#           -e KEA_SERVER=192.168.88.87 -e CYCLE_INTERVAL=30 dhcp-tester

FROM python:3.11-slim-bookworm
COPY dhcp-traffic-gen.py /opt/dhcp-traffic-gen.py
CMD ["python3", "-u", "/opt/dhcp-traffic-gen.py"]
