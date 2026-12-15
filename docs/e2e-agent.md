# An exploratory test agent for the published apps

```mermaid
flowchart TD
  subgraph AGENT_VM["Agent VM"]
    direction TB
    TIMER["systemd timer<br/>weekly"]
    SRC["agent source<br/>(copied from workstation)"]
    subgraph INSTALL["install container<br/>(network: DNS + registry + internet)"]
      NPM["npm ci"]
    end
    subgraph RUN["one container per app<br/>(network: DNS + gateway + Cloudflare IPs only)"]
      direction LR
      STAGEHAND["Playwright + Stagehand<br/>LLM-driven browser"]
      REPORT["findings report"]
      STAGEHAND --> REPORT
    end
    TIMER --> SRC --> INSTALL --> RUN
  end

  GW["LLM gateway<br/>(LAN)"]
  CF((Cloudflare<br/>published apps))
  HC((healthchecks.io))

  STAGEHAND -->|"model calls<br/>budget-capped key"| GW
  STAGEHAND -->|"TCP 80/443<br/>CF IPs only"| CF
  TIMER -->|start + finish ping| HC
```

The side projects I publish are tested twice. A normal Playwright suite runs on the CI runner and checks the things I
know about: the landing page loads, the admin paths sit behind the login at the edge, a test user can sign in and see
their data. The second half is an agent: a browser driven by an LLM that opens each app the way a first-time visitor
would, clicks around, and writes down what looks broken. It found things the scripted tests never asked about: a page
that said "not found" because the frontend read the wrong field of an API reply, an empty exchange-rate table, a form that
swallowed a 403 and showed nothing, links that went nowhere.

Its output is a list of suspicions, not a verdict. The model misreads things (it once reported an invisible route
announcer as "stray red alerts"), so every finding is checked in the source before anyone acts on it.

## Where it runs

The agent reads text that users of the apps typed, so it is an untrusted workload: least privilege, isolation, and nothing
valuable next to it. That ruled out the obvious places.

| Candidate | Why not |
|---|---|
| CI runner VM | It runs pull request code, so its firewall drops the whole LAN, and the LLM gateway is in the LAN |
| Admin workstation | Holds admin keys and credentials |
| Security VM (Kali) | Short on memory, and agent traffic would mix with the alerts from offensive tooling |
| **Agent VM** | Already allowed to reach the gateway, built for agent workloads, and its hypervisor firewall lets only a few exceptions into the server VLAN |

A weekly systemd timer starts one oneshot service. It copies the agent source from the workstation (the VM has no Git
credential), and starts throwaway containers from the pinned official Playwright image, the same digest the CI workflow
uses. The run is skipped when less than 1.8 GiB of memory is free, because other agents live on the same VM.

## Two networks, two phases

[`e2e-agent-firewall.sh`](../e2e-agent/e2e-agent-firewall.sh) creates two Docker networks with rules in `DOCKER-USER`:

1. **Install** (`npm ci`): DNS, the gateway port and the public internet, so the package registry works. No secrets are in
   this container.
2. **Agent**, one container per app: DNS, the gateway port, and TCP 80/443 to Cloudflare's published IPv4 ranges only
   ([`cloudflare-ips-v4.txt`](../e2e-agent/cloudflare-ips-v4.txt)). Every published app resolves into those ranges. A page
   that talks the model into sending data out has almost nowhere to send it. Everything else is **rejected, not dropped**:
   one of the apps imports a web font from a third-party host, and with a drop rule the page's `load` event hung until the
   browser's timeout. A reject fails immediately.

Every other private range (LAN, VPN, tailnet, other Docker networks) and the host's own ports are blocked on both networks.

The container itself runs as a non-root user with all capabilities dropped, `no-new-privileges`, a read-only root
filesystem, tmpfs for scratch space, 1.5 GiB of memory without swap, 2 CPUs and 512 pids.

## Accounts and secrets

The agent holds two things: a virtual key for the LLM gateway (one cheap model only, a request rate limit and a hard
budget, see [AI gateway](ai-gateway.md)) and, for apps that have password login, a test account. Test accounts are
separate from the ones the CI suite uses, because the agent is the more exposed of the two, and they hold made-up data
only. The script signs the browser in before the model starts, so the model never sees the password. It has no shell
tool, only the browser.

An instruction to the model not to delete data or change the account is only an instruction. The real limit is that the
accounts are disposable: if one is damaged, I delete the user and create it again. Apps that only offer an OAuth login, or
sit behind the login at the edge, are explored without an account.

## Cost

An agent step sends the whole accessibility tree of the page, about 185,000 input tokens per model request. One app at
25 steps costs roughly $0.1 to $0.5 with a cheap model (most of the input is cached), so a weekly run over five apps is
about a dollar or two. The gateway key has a $10 budget per 30 days and a rate limit, so a loop that goes wrong costs a
bounded amount.

## What went wrong along the way

- **"The agent is blind."** The first reports said the pages were empty. The framework replaces older page readings in
  its context with a placeholder line ("ARIA tree extracted for context of page elements"), and I read that as the page
  being empty. The pages were fine.
- **Errors as answers.** An out-of-credit error from the model provider was recorded as the final report and the run was
  marked successful. The final report is now taken only from a note that has the expected structure, and a run with no such
  note exits non-zero, which shows up in `systemctl --failed` and the node exporter.
- **A secret in the wrong file.** While installing, the range file lost its final newline, so the here-document terminator
  was glued to its last line and the rest of the install script, including the environment block with the gateway key and
  the test passwords, was written to that world-readable file for a couple of minutes. I overwrote it at once, checked with
  `grep -F` that nothing else on the host held a secret value, and rotated everything that had been in the file: the key
  was recreated, the passwords were reset in the databases, the CI secret was updated. The scripts now take files as base64
  and read a last line that has no newline.

## Known limits

- The agent can reach anything behind Cloudflare and signs in as a test user, so a page that hijacks it could act as that
  user inside the app or send data to some site on Cloudflare. The data is disposable; that is the accepted risk.
- Cloudflare's ranges change rarely. I refresh the file from their published list now and then and rerun the firewall unit.
- Reports are a model's observations, and quality is uneven between apps.

Files are in [`e2e-agent/`](../e2e-agent): the firewall script, the run script, the systemd units and the range list.
The names, addresses and domains are placeholders.
