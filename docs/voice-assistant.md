# Voice assistant with homelab awareness and local camera vision

The household uses Home Assistant's voice assistant pipeline with a local LLM — not a cloud assistant — so it can answer questions about the infrastructure, control smart home devices, and describe what a security camera is currently showing.

```mermaid
flowchart LR
  subgraph Phone["HA Companion app (phone)"]
    MIC[Microphone] --> WAKE[Wake word\ndetection]
    WAKE --> STT[Whisper STT\nlocal on HA VM]
    TTS_OUT[Piper TTS\nPolish voice] --> SPEAKER[Speaker]
  end

  subgraph HA["Home Assistant VM · 10.0.20.30"]
    PIPE[Voice pipeline] --> CONV[Extended OpenAI\nConversation]
    CONV -->|OpenAI-compat API| GW[LiteLLM gateway\n10.0.20.71]
    CONV --> DEVS[Exposed HA entities\nlights · switches · sensors]
  end

  subgraph API["homelab-api · LXC · 10.0.20.60"]
    direction TB
    PROM_Q[Prometheus queries\nCPU · RAM · disk · UPS]
    HA_Q[HA state queries\npresence · battery · weather]
    FRI_Q[Frigate queries\ncamera detections]
    CAM_VIS[Camera vision\nFrigate snapshot → Ollama]
    PRINT[Printer toner\nBrother scrape · Xerox SNMP]
  end

  subgraph Models["VM 400 · Ollama"]
    QWEN_VL[qwen2.5-vl:7b\nlocal vision model]
    QWEN[qwen2.5:14b\nlocal text models]
  end

  GW --> CLOUD[DeepSeek-flash\ncloud · tool calls]
  GW --> QWEN

  CONV -->|function calls| API
  CAM_VIS -->|base64 snapshot| QWEN_VL
  FRI_Q -->|latest.jpg| CAM_VIS

  FRIGATE[Frigate NVR\n10.0.20.31] -->|RTSP| FRI_Q
```

## What it can answer

Questions like "who is home right now?", "what is the server CPU at?", "are all services up?", "what does camera two show?" are answered by calling the right function and reading live data — the model never guesses from its training weights.

| Question | Function called | Data source |
|---|---|---|
| Who is home? | `get_presence` | Prometheus mktxp WiFi exporter |
| Server CPU / RAM | `get_pve_status` | Proxmox node_exporter |
| Any services down? | `get_down_targets` | Prometheus blackbox |
| UPS battery / runtime | `get_ups_status` | NUT exporter |
| Shopping list | `get_shopping_list` | HA todo entity |
| Printer toner | (HA REST sensor) | homelab-api `/printer/toner` |
| What's on camera 3? | `describe_camera` | Frigate → qwen2.5-vl:7b |

## Camera vision

Describing a camera feed is a two-step call: homelab-api fetches the latest JPEG from Frigate, encodes it as base64, and sends it to `qwen2.5-vl:7b` running on the Ollama VM with the prompt "describe briefly in English what you see on this security camera". The model runs entirely on-premises on CPU — no image ever leaves the network.

```mermaid
sequenceDiagram
  participant User
  participant HA as Home Assistant
  participant API as homelab-api
  participant Frigate
  participant Ollama as Ollama VM<br/>qwen2.5-vl:7b

  User->>HA: "What does camera one show?"
  HA->>API: GET /camera/describe?camera=cam1
  API->>Frigate: GET /api/cam1/latest.jpg
  Frigate-->>API: JPEG frame
  API->>Ollama: POST /v1/chat/completions<br/>{ image: base64, prompt: "describe..." }
  Ollama-->>API: "A car is parked in the driveway,<br/>no people visible."
  API-->>HA: { description: "..." }
  HA-->>User: spoken description
```

Response time is 30–60 seconds on CPU, which is acceptable for an on-demand query.

## Printer toner monitoring

Two printers on the IoT VLAN are monitored differently because they have different SNMP support:

- **Brother MFC-L8690CDW**: SNMP returns −3 for toner. homelab-api scrapes the web UI's `/general/status.html` and reads the pixel height of the toner bar images (56 px = 100%).
- **Xerox Phaser 3200MFP**: SNMP works. homelab-api queries the snmp-exporter sidecar and reads `printer_supply_current_level` / `printer_supply_max_capacity`.

Both are exposed as HA REST sensors with 1-hour scan intervals. An automation fires a push notification to the owner's phone when any toner drops below 20%.

```mermaid
flowchart LR
  subgraph IoT["VLAN 30 · IoT"]
    BR[Brother MFC-L8690CDW\n10.0.30.30]
    XR[Xerox Phaser 3200MFP\n10.0.30.31]
  end

  subgraph CT600["Monitoring LXC · 10.0.20.60"]
    API2[homelab-api\nport 8002]
    SNMP[snmp-exporter\nport 9116]
  end

  BR -->|HTTP scrape\n/general/status.html| API2
  XR -->|SNMP v1| SNMP
  SNMP -->|Prometheus text| API2

  HA2[Home Assistant\nREST sensors · 1h interval] -->|GET /printer/toner\nGET /printer/xerox/toner| API2
  HA2 -->|push notification\nwhen toner < 20%| PHONE[Phone]
```

## Keeping the assistant config in sync

The assistant's system prompt and function definitions live in `update_all.py` in the homelab git repo. A Gitea webhook fires on every push to `main`, calls `POST /ha/update-assistant` on homelab-api, which triggers an HA shell command that downloads and runs the script, then restarts the HA core. Changes to the assistant take effect within a minute of the commit.

```mermaid
sequenceDiagram
  participant Git as Gitea
  participant API as homelab-api
  participant HA as Home Assistant

  Git->>API: POST /ha/update-assistant<br/>(webhook on push to main)
  API->>HA: POST /api/services/shell_command/update_assistant
  HA->>API: GET /ha/script/update_all  (downloads latest script)
  HA->>HA: python3 update_all.py<br/>(rewrites .storage/core.config_entries)
  API->>HA: POST /api/services/homeassistant/restart
```

## Things that did not work

- **mdns-repeater** for cross-VLAN printer discovery ran into an infinite loop when two interfaces heard the same multicast. Replaced with avahi-daemon in reflector mode.
- **Brother SNMP** returns −3 for all OIDs. Web UI scraping was the fallback.
- **CRS328 hardware switch** does not forward multicast from the IoT access port to the trunk, so mDNS reflection alone does not make AirPrint work from the phone VLAN. A CUPS IPP proxy on the monitoring LXC bridges the gap.
- **qwen2.5-vl:7b** is not available under that name in Ollama 0.40 — the correct name is `qwen2.5vl:7b` (no dash).
