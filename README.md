# Homelab

<img width="8000" height="4410" alt="homelab-diagram" src="https://github.com/user-attachments/assets/335a77f0-9add-4fe2-9e90-3068aa47462f" />

<img width="8000" height="1382" alt="homelab-sec-diagram" src="https://github.com/user-attachments/assets/0ceade9c-8aa4-4bcd-b712-81aa592d10c6" />

<img width="1920" height="1080" alt="metrics" src="https://github.com/user-attachments/assets/21aeecb1-4f09-46cb-83e8-a3550253bb5d" />

<img width="1920" height="1080" alt="overview" src="https://github.com/user-attachments/assets/476efed3-869c-4c43-a490-0d353f447b03" />

## Contents

- [`docs/voice-assistant.md`](docs/voice-assistant.md): a local voice assistant for the household — Home Assistant with DeepSeek-flash, custom functions that query live infrastructure data, local camera vision via qwen2.5-vl:7b (Ollama, no data leaves the network), and printer toner monitoring with push notifications.
- [`docs/ai-gateway.md`](docs/ai-gateway.md): all AI clients (chat UI, IDE, coding agents, an autonomous agent) use one
  OpenAI-compatible LiteLLM endpoint with per-client keys, monthly budgets, fallback chains, a complexity router and a
  read-only MCP gateway.
- [`docs/agent-hardening.md`](docs/agent-hardening.md): how the autonomous agent is locked down. No internet, read-only
  data access, no privilege escalation, it can't edit its own config or code, and changes go through pull requests.
- [`docs/agent-workspaces.md`](docs/agent-workspaces.md): Coder workspaces where a coding agent brings an app up from
  scratch with its own database, cache, fake mail server and headless browser, behind an egress firewall, with gitleaks
  hooks, PRs only, and CI on a runner VM that can't reach the LAN.
- [`docs/mcp.md`](docs/mcp.md): Proxmox, Prometheus/Loki, SIEM and IDS data exposed to LLMs over MCP, with no tool that
  can write anything and per-key permissions on top.
- [`docs/config-export.md`](docs/config-export.md): a nightly job that copies the config of the host and every guest into
  git, with secrets removed and checked before anything is pushed.
- [`docs/operations.md`](docs/operations.md): health checks for each app through the reverse proxy, an external
  dead-man's switch for monitoring and backups, a nightly off-site backup of the important data, and images pinned to
  digests with a weekly update report.
- [`docs/network-security.md`](docs/network-security.md): a port mirror feeding Suricata and Zeek, Wazuh with custom
  RouterOS decoders, and how I tracked capture loss down to the queue of a tap interface on the hypervisor.
- [`docs/exposing-apps.md`](docs/exposing-apps.md): publishing side projects without forwarding a port. An outbound-only
  tunnel connector in its own container, a hypervisor firewall that assumes it is compromised, a login at the edge for
  admin paths only, the visitor's real address through every proxy, and the checklist an app passes before it goes
  online.
- [`docs/e2e-agent.md`](docs/e2e-agent.md): a weekly browser agent driven by an LLM that explores the published apps like a
  first-time visitor and reports what looks broken. It runs in throwaway containers on two Docker networks, one of them
  limited to Cloudflare's ranges and the gateway, with disposable test accounts and a budget-capped key.
- [`docs/ad-lab.md`](docs/ad-lab.md): an isolated Active Directory domain that a Kali VM attacks, with Sysmon, audit
  policy and custom Wazuh rules for Kerberoasting, AS-REP roasting, DCSync, pass-the-hash and privileged group changes.
- [`docs/game-server-hosting.md`](docs/game-server-hosting.md): hosting a friend's app in a dedicated unprivileged LXC
  with a restricted deploy user, a default-drop firewall that blocks all private ranges outbound, Wazuh and Loki, and an
  honest list of where the security boundary really is and what is still missing.

## Architecture

```mermaid
flowchart LR
  subgraph WAN[" "]
    ISP((ISP)) --- R[MikroTik router<br/>firewall, VLANs, WireGuard]
  end
  R ==10G trunk==> SW[MikroTik switch]
  subgraph SITE2["Second site"]
    R2[Consumer router<br/>Merlin firmware, USB disks]
    REPO[(Encrypted restic<br/>repository)]
    R2 --- REPO
  end
  R <==>|site-to-site WireGuard<br/>Tailscale fallback| R2
  SW -.port mirror 1G.-> MIR
  subgraph PVE["Proxmox VE host · 2× Xeon, ~96 GB RAM, ZFS (SSD mirror + HDD RAIDZ2)"]
    direction TB
    subgraph SVC["VLAN Servers"]
      D[Docker host LXC<br/>~125 containers across 4 hosts:<br/>media, cloud, monitoring, AI]
      PAAS[Coolify LXC<br/>side-project apps]
      DNS[DNS LXC<br/>AdGuard Home, Tailscale]
      TUN[Tunnel LXC<br/>cloudflared, default-drop firewall]
      NAS[NAS LXC<br/>Samba]
      GIT[Git LXC<br/>Gitea]
      VW[Vault LXC<br/>Vaultwarden]
      MON[Monitoring LXC<br/>Prometheus · Grafana · Loki]
      GW[LLM gateway LXC<br/>LiteLLM + Postgres]
      AG[Agent VM<br/>Hermes agent + Aider loop<br/>isolated e2e browser agent]
      CI[CI runner VM<br/>Gitea Actions, no LAN<br/>Playwright e2e tests]
      AI[AI VM<br/>Ollama + Open WebUI]
      HA[Home Assistant VM]
      SIEM[Wazuh SIEM VM]
      MIR[IDS VM<br/>Suricata + Zeek]
      NVR[NVR LXC<br/>Frigate]
      URB[Backup LXC<br/>UrBackup for family PCs]
      WS[Workstation VMs<br/>Kasm, Arch]
      KALI[Kali VM]
      GAMES[Game server LXCs<br/>off by default]
      FRIEND[Friend's app LXC<br/>deploy-only user, egress firewall]
      BK[Host backup jobs<br/>ZFS snapshots · daily vzdump<br/>nightly critical · weekly full]
    end
    subgraph LAB["VLAN Lab (isolated)"]
      DC[Domain controller VM<br/>Windows Server 2025]
      WIN[Workstation VM<br/>Windows 11, domain member]
    end
  end
  SW ==10G==> PVE
  TUN -->|one rule per published port| PAAS
  TUN -.->|outbound only| ISP
  AG -->|virtual key| GW
  AI -->|virtual key| GW
  D -->|IDE key, coding workspaces| GW
  CI -->|checkout| GIT
  CI -.->|e2e tests, public URLs| ISP
  AG -.->|e2e agent, Cloudflare ranges only| ISP
  GW -->|cloud APIs| ISP
  GW -->|local models| AI
  GW -->|MCP, bearer| MON
  MIR --> SIEM
  MIR --> MON
  URB --> BK
  BK -->|restic over the tunnel| REPO
  MON -->|SSH pull, router config| R2
  BK -.->|start and finish pings| HC((external<br/>dead-man's switch))
  KALI -->|attacks| LAB
  LAB -->|agent ports only| SIEM
  R2 -.->|RDP to the DC only| DC
```

The second site is a small router at another location, linked over WireGuard. It holds the off-site backup repository,
and its own configuration is pulled back into the lab every week. There are separate VLANs for management, servers, Wi-Fi clients, IoT, cameras and an isolated Active Directory lab. The router routes and filters
traffic between them. Remote access is over WireGuard, and the VPN port is the only thing forwarded from outside. The few apps I publish
reach the internet through an outbound-only tunnel in its own container, so the router still forwards nothing for them.

## Storage and backup layers

```mermaid
flowchart LR
  subgraph PVE["Proxmox host"]
    direction TB
    subgraph SSD["rpool · SSD mirror · ~440 GB"]
      direction TB
      SANOID["sanoid<br/>hourly 24h · daily keep=7<br/>alert at 85% full"]
      DS1["rpool/data/100 · Docker host"]
      DS2["rpool/data/210 · Coolify"]
      DS3["rpool/data/300 · Gitea · Vault · AI"]
      DS4["rpool/data/900 · Kali VM · daily keep=1"]
    end
    subgraph HDD["hdd-pool · RAIDZ2 · ~8 TB"]
      SYNCOID["syncoid replica<br/>nightly 03:30"]
      VZDUMP["vzdump archives<br/>daily · keep-last=3"]
    end
    subgraph CRIT["Critical off-site (daily 05:30)"]
      direction LR
      SNAP2[zfs snapshot] --> PGDUMP[pg_dump] --> RESTIC[restic]
    end
    PRUNE["docker prune<br/>weekly · images + volumes"]
  end

  OFFSITE["Second site<br/>encrypted restic repo<br/>14d · 8w · 6m"]

  SANOID ==>|replicate snapshot tree| SYNCOID
  SANOID -.->|snapshot paths| RESTIC
  RESTIC -->|WireGuard| OFFSITE
  VZDUMP -.->|local dump| HDD
  PRUNE -.->|recover SSD space| SSD
```

## Repository layout

| Path | Contents |
|---|---|
| [`docs/`](docs) | Write-ups, start here |
| [`exposing-apps/`](exposing-apps) | Tunnel connector unit, its default-drop firewall, the app host's port rules, nginx real-IP config |
| [`ai-gateway/`](ai-gateway) | LiteLLM config: model aliases, fallbacks, complexity router, MCP servers, budgets |
| [`agent-workspaces/`](agent-workspaces) | Coder workspace dev services, egress firewall, agent rules, gitleaks hooks, PR helper, CI runner config, firewall and workflow |
| [`mcp/`](mcp) | Read-only homelab MCP server (Python), auth proxy, compose file |
| [`agent-hardening/`](agent-hardening) | nftables egress allowlist per UID, systemd sandboxing drop-in |
| [`config-export/`](config-export) | Nightly export: collector, redaction, secret scanner, systemd timer |
| [`monitoring/`](monitoring) | App health probes (blackbox modules, targets, alert rule), watchdog for the dead-man's switch, read-only Loki proxy, hookscript for the IDS capture NIC |
| [`backup/`](backup) | Daily off-site backup of the important data from atomic ZFS snapshots, with a metric and healthchecks pings |
| [`e2e-agent/`](e2e-agent) | Firewall for the two agent networks, run script, systemd units, Cloudflare range list |
| [`updates/`](updates) | Image pinning, registry digest check, weekly update report, helper to update one service |

## Stack

Proxmox VE (LXC + KVM, ZFS) · MikroTik RouterOS (VLANs, WireGuard, port mirror) · Docker / Portainer · Nginx Proxy Manager ·
Prometheus · Grafana · Loki · Alloy · Wazuh · Suricata · Zeek · LiteLLM · Ollama · Open WebUI · Hermes Agent · Aider ·
Cloudflare Tunnel and Access · Gitea · Gitea Actions · Coder · code-server · opencode · Playwright · Playwright MCP · Stagehand · Mailpit · SearXNG · gitleaks · Home Assistant · Frigate · UrBackup · restic (off-site) · healthchecks.io

## License

MIT, see [`LICENSE`](LICENSE). The configs are examples, so change the addresses and secrets for your own setup.
