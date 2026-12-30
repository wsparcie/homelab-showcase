# Hosting a game server for a friend

A colleague wanted to run their own game server (a Wordle-like word game) and needed a place to host it. Rather than giving them a VM with root access, I spun up a dedicated LXC container with a constrained deploy user, a network firewall, and the same monitoring stack the rest of the lab uses.

```mermaid
flowchart LR
  CF["Cloudflare edge\nplaysynnamon.com"]
  TUN["Cloudflare Tunnel\n(inside LXC 550)"]
  APP["Docker Compose\napp + Postgres + Redis"]
  WAZUH["Wazuh SIEM\n(VM 800)"]
  LOKI["Loki\n(CT 600)"]

  CF <-->|outbound tunnel| TUN
  TUN --> APP
  APP -->|logs| LOKI
  APP -->|events| WAZUH
```

## What the friend gets

A `deploy` user that can run exactly these commands via `sudo` — no more:

```
docker compose -f /opt/synnamon/deploy/compose.yaml up --build -d
docker compose -f /opt/synnamon/deploy/compose.yaml down
docker compose -f /opt/synnamon/deploy/compose.yaml logs -f
docker compose -f /opt/synnamon/deploy/compose.yaml pull
docker compose -f /opt/synnamon/deploy/compose.yaml restart
docker compose -f /opt/synnamon/deploy/compose.yaml ps
docker ps / logs / inspect / stats
docker image prune -f
docker builder prune -f
```

They connect over Tailscale (shared node, Tailscale SSH disabled — key-only). Git operations are their own business; the deploy directory is `chown`-ed to `deploy` so they can `git pull` freely.

## Network firewall (hypervisor level)

Policy: DROP in, DROP out. Explicit allow-list only.

| Direction | Rule |
|-----------|------|
| IN | SSH from management VLANs and Tailscale CGNAT only |
| IN | Wazuh agent registration port from SIEM |
| OUT | DNS (53/udp+tcp) |
| OUT | HTTP/HTTPS to internet |
| **OUT** | **DROP 10.0.0.0/8 before HTTP/HTTPS** — can't reach internal services |
| **OUT** | **DROP 192.168.0.0/16, 172.16.0.0/12** |
| OUT | Tailscale (41641/udp, 3478/tcp) |
| OUT | Cloudflare Tunnel (7844/udp+tcp) |

The key detail: internal RFC 1918 DROP rules come **before** the HTTP/HTTPS ACCEPT rules. Without this ordering, the container could reach Nextcloud, Gitea, and everything else on port 443.

## Hardening checklist

- **No docker group** — `deploy` user has only the specific `sudo` rules above
- **hidepid=2** — `/proc` remounted so users can't see each other's processes
- **no-new-privileges, cap_drop: ALL** in every compose service
- **Separate ZFS dataset** for `/var/lib/docker` on `hdd-pool` (40 GB) — Docker layer writes don't fill the system pool
- **Wazuh agent** — connected to the lab SIEM; Docker events forwarded to syslog
- **promtail** — container logs shipped to Loki
- **fail2ban** — SSH brute-force protection
- **SSH hardening** — only ETM MACs (hmac-sha2-{256,512}-etm), no weak algorithms
- **DNS isolation** — `tailscale set --accept-dns=false`, resolves to 1.1.1.1/8.8.8.8 only; no split-DNS leaking internal names
- **Weekly Trivy scan** — image CVE scan via cron, results to syslog
- **OpenVAS scan** — full network scan from the lab scanner confirmed: 0 critical/high findings

## What the friend cannot do

- Reach any internal service (Nextcloud, Gitea, Grafana, etc.) — firewall drops all RFC 1918 outbound
- Kill or inspect other users' processes — hidepid=2
- Escape the compose file path — sudoers whitelist is path-exact
- Install packages — no sudo for apt/dnf/pip
- Modify the firewall, Wazuh config, or cron jobs — owned by root
