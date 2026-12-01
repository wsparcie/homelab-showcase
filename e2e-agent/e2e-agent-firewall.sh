#!/bin/sh
# Egress policy for the exploratory e2e agent's container (Docker networks "e2e-agent" and "e2e-agent-run").
# The agent reads untrusted page content, so it gets only what it needs. Two networks:
#   e2e-agent      (172.31.110.0/24, br-e2e)      install phase, no credentials inside: DNS (internal resolver), the LiteLLM
#                                                gateway on :4000 and the public internet (npm registry).
#   e2e-agent-run  (172.31.111.0/24, br-e2e-run)  agent phase, holds the agent's test-account passwords: DNS, the
#                                                gateway and HTTPS/HTTP to Cloudflare's published ranges only (the
#                                                apps are reached through their public hostnames), nothing else.
# Everything private (LAN, VPN, tailnet, other Docker networks, this host's own ports) is dropped on both.
# Idempotent; run by a systemd unit after Docker starts.
set -eu
NET=e2e-agent
SUBNET=172.31.110.0/24
BR=br-e2e
RUN_NET=e2e-agent-run
RUN_SUBNET=172.31.111.0/24
RUN_BR=br-e2e-run
CF_RANGES=/usr/local/etc/cloudflare-ips-v4.txt
DNS=192.0.2.2        # internal resolver
LITELLM=192.0.2.71    # LLM gateway

docker network inspect "$NET" >/dev/null 2>&1 ||
  docker network create --driver bridge --subnet "$SUBNET" -o com.docker.network.bridge.name="$BR" \
    --label managed-by=e2e-agent-firewall "$NET" >/dev/null

iptables -N E2E-AGENT 2>/dev/null || iptables -F E2E-AGENT
iptables -A E2E-AGENT -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
iptables -A E2E-AGENT -d "$SUBNET" -j DROP
iptables -A E2E-AGENT -p udp -d "$DNS" --dport 53 -j RETURN
iptables -A E2E-AGENT -p tcp -d "$DNS" --dport 53 -j RETURN
iptables -A E2E-AGENT -p tcp -d "$LITELLM" --dport 4000 -j RETURN
for n in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16; do
  iptables -A E2E-AGENT -d "$n" -j DROP
done
iptables -A E2E-AGENT -j RETURN
iptables -C DOCKER-USER -s "$SUBNET" -j E2E-AGENT 2>/dev/null || iptables -I DOCKER-USER -s "$SUBNET" -j E2E-AGENT

# this host's own services (sshd, agent API, exporters) from the agent bridge
iptables -N E2E-AGENT-IN 2>/dev/null || iptables -F E2E-AGENT-IN
iptables -A E2E-AGENT-IN -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
iptables -A E2E-AGENT-IN -j DROP
iptables -C INPUT -i "$BR" -j E2E-AGENT-IN 2>/dev/null || iptables -I INPUT -i "$BR" -j E2E-AGENT-IN

# strict network for the agent phase
docker network inspect "$RUN_NET" >/dev/null 2>&1 ||
  docker network create --driver bridge --subnet "$RUN_SUBNET" -o com.docker.network.bridge.name="$RUN_BR" \
    --label managed-by=e2e-agent-firewall "$RUN_NET" >/dev/null

iptables -N E2E-AGENT-RUN 2>/dev/null || iptables -F E2E-AGENT-RUN
iptables -A E2E-AGENT-RUN -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
iptables -A E2E-AGENT-RUN -d "$RUN_SUBNET" -j DROP
iptables -A E2E-AGENT-RUN -p udp -d "$DNS" --dport 53 -j RETURN
iptables -A E2E-AGENT-RUN -p tcp -d "$DNS" --dport 53 -j RETURN
iptables -A E2E-AGENT-RUN -p tcp -d "$LITELLM" --dport 4000 -j RETURN
while read -r range || [ -n "$range" ]; do
  [ -n "$range" ] || continue
  iptables -A E2E-AGENT-RUN -p tcp -d "$range" -m multiport --dports 80,443 -j RETURN
done < "$CF_RANGES"
# REJECT, not DROP: a page that pulls something from outside the allowed ranges (Google Fonts, say) gets an immediate
# failure instead of a connection that hangs until the browser's timeout
iptables -A E2E-AGENT-RUN -p tcp -j REJECT --reject-with tcp-reset
iptables -A E2E-AGENT-RUN -j REJECT --reject-with icmp-port-unreachable
iptables -C DOCKER-USER -s "$RUN_SUBNET" -j E2E-AGENT-RUN 2>/dev/null || iptables -I DOCKER-USER -s "$RUN_SUBNET" -j E2E-AGENT-RUN

iptables -N E2E-AGENT-RUN-IN 2>/dev/null || iptables -F E2E-AGENT-RUN-IN
iptables -A E2E-AGENT-RUN-IN -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
iptables -A E2E-AGENT-RUN-IN -j DROP
iptables -C INPUT -i "$RUN_BR" -j E2E-AGENT-RUN-IN 2>/dev/null || iptables -I INPUT -i "$RUN_BR" -j E2E-AGENT-RUN-IN
