# Command Code for omp

One omp plugin bundling both Command Code extensions:

- `extensions/command-code.ts` — registers the `command-code` provider (`http://127.0.0.1:3050/v1`, OpenAI-compatible) and `/login command-code` (validates keys against `/v1/whoami`).
- `extensions/commandcode-usage.ts` — usage/limit fetcher for `/usage` and `omp usage` (5h, weekly, monthly, credits).

## One-command install (all 3: proxy + both extensions)

### macOS / Linux

```bash
curl -fsSL https://raw.githubusercontent.com/keethesh/commandcode-omp/main/install.sh | bash
```

### Windows (PowerShell)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/keethesh/commandcode-omp/main/install.ps1 | iex"
```

Both scripts:

1. install `bun` and `omp` if missing (Windows script does this; macOS/Linux expects them on PATH);
2. clone `keethesh/commandcode-proxy` to `~/commandcode-proxy` (Windows: `%USERPROFILE%\commandcode-proxy`) and start the proxy on port 3050;
3. install this repo as an omp plugin;
4. migrate old loose extension files/config entries so nothing loads twice.

On macOS the proxy is a launchd service. On Windows it starts hidden at logon via a Startup folder shortcut (`start-proxy-hidden.vbs`).

From a local clone, run `./install.sh` (macOS/Linux) or `.\install.ps1` (Windows) to link the local checkout.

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

- `omp`, `bun`, `git` (`curl` on macOS/Linux)
- Proxy port defaults to 3050 (`~/commandcode-proxy/config.json`).
