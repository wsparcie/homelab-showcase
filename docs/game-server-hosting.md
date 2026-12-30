# Hosting a friend's game server

A colleague wanted to run their own game (a word game) and needed a place to host it. Rather than giving them a VM with root, I made a dedicated unprivileged LXC with a restricted deploy user, a default-deny firewall and the same monitoring the rest of the lab gets.

```mermaid
flowchart LR
  CF["Cloudflare edge"]
  subgraph LXC["Unprivileged LXC · firewall: default drop in and out"]
    TUN["cloudflared<br/>(container)"]
    APP["game container<br/>read-only, cap_drop ALL"]
    DB[("Postgres")]
    BK["backup job"]
    TUN --> APP
    APP --> DB
    BK --> DB
  end
  CF <-->|outbound tunnel| TUN
  LXC -.->|logs| LOKI["Loki"]
  LXC -.->|agent| WAZUH["Wazuh SIEM"]
```

## What the friend gets

A `deploy` user with SSH over Tailscale (key only, no root login, no password auth) and a sudoers file that allows:

- `docker compose -f /opt/synnamon/deploy/compose.yaml` with `up`, `down`, `stop`, `start`, `restart`, `build`, `run`, `pull`, `logs`, `ps`
- read-only inspection: `docker ps`, `logs`, `inspect`, `stats`, `top`, `diff`, `volume ls`
- `docker image prune -f`, `docker builder prune -f`, removing one named volume (their database, for resets)

`deploy` is not in the `docker` group, so nothing else talks to the Docker socket. The deploy directory belongs to `deploy` so a plain `git pull` works.

## Where the boundary really is

The sudoers list is a convenience, not the security boundary. The compose file is writable by `deploy`, so with `up` or `run` they can describe any container they like, including one that mounts the LXC's root filesystem. What contains that is everything around it:

- the LXC is **unprivileged**, so root inside it is an ordinary unprivileged user on the host
- the hypervisor firewall cuts the container off from the rest of the network
- the container has its own ZFS volume for Docker data, so a runaway build can't fill the host pool
- Wazuh and Loki see what happens inside

Tightening it further (a root-owned compose file with only the application image changing) is on the list.

## Network firewall (hypervisor level)

Policy is DROP in and DROP out, then an allow-list. Rules are evaluated top to bottom, so order matters.

| Direction | Rule |
|-----------|------|
| IN | SSH from the management VLANs and the Tailscale range only |
| OUT | **DROP 10.0.0.0/8, 192.168.0.0/16, 172.16.0.0/12**, placed before the HTTP/HTTPS allow rules |
| OUT | DROP the Cloudflare addresses that serve my own domains, so the container can't reach my other published apps from the outside either |
| OUT | DNS, HTTP/HTTPS to the internet |
| OUT | Tailscale (41641/udp, 3478/tcp) |
| OUT | Cloudflare Tunnel (QUIC/TCP 7844) |

The Wazuh agent has to reach the SIEM, which sits inside 10.0.0.0/8 and so behind the drop rule. The hypervisor rules can't express an exception above it, so the exception lives inside the container: `iptables` lets only the SIEM's agent ports (1514 and 1515) out, and the rules are saved so they survive a reboot.

## Hardening that is in place

- `/proc` mounted with `hidepid=invisible`, so users don't see each other's processes
- game container: `read_only`, `cap_drop: ALL`, `no-new-privileges`
- `/var/lib/docker` on its own 40 GB ZFS volume
- Wazuh agent and promtail (container logs to Loki) running
- fail2ban on SSH; SSH is key-only with root login disabled; the allowed MAC list includes the ETM variants plus plain SHA-2
- Tailscale with `accept-dns=false`, resolver pinned to public DNS, so internal names don't leak in

## What I haven't done yet

- A scheduled Trivy scan (the binary is installed, nothing runs it)
- A vulnerability scan of the host with the lab scanner, with the result written down
- A root-owned compose file, so the boundary doesn't rest on the LXC alone
- Pinning the tunnel image to a digest like the rest of the lab (it follows `latest` for now)
