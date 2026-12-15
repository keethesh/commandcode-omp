# Command Code for omp

One omp plugin bundling both Command Code extensions:

- `extensions/command-code.ts` — registers the `command-code` provider (`http://127.0.0.1:3050/v1`, OpenAI-compatible) and `/login command-code` (validates keys against `/v1/whoami`).
- `extensions/commandcode-usage.ts` — usage/limit fetcher for `/usage` and `omp usage` (5h, weekly, monthly, credits).

## One-command install (all 3: proxy + both extensions)

```bash
curl -fsSL https://raw.githubusercontent.com/keethesh/commandcode-omp/main/install.sh | bash
```

This will:

1. clone `keethesh/commandcode-proxy` to `~/commandcode-proxy` and install/start the launchd service on macOS;
2. link this repo as an omp plugin (`omp plugin link`) or install it from GitHub (`omp plugin install github:keethesh/commandcode-omp`);
3. migrate old loose extension files/config entries so nothing loads twice.

From a local clone, run `./install.sh` instead (links the local checkout).

## Install only the omp plugin

```bash
omp plugin install github:keethesh/commandcode-omp
```

(Assumes the proxy is already running on port 3050.)

## After install

```text
/login command-code        # once per Command Code key/account
omp models refresh         # pick up discovered models + reasoning levels
omp usage                  # verify limits
```

## Requirements

- `omp`, `bun`, `git`, `curl`
- Proxy port defaults to 3050 (`~/commandcode-proxy/config.json`).
