# mac-ollama

One script that installs [Ollama](https://ollama.com) on macOS as a quiet,
low-priority background service and pulls the models you choose.

Requires macOS and [Homebrew](https://brew.sh).

## Install

### Step 1: Homebrew (once, manual)

Skip this if `brew --version` already works. Otherwise run Homebrew's official
installer yourself. It asks for your administrator password, which is why it is
not part of the background script:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

The script finds Homebrew on its own afterwards, so you do not need to edit your
shell profile for it. If Homebrew is missing, the install stops and reports it
through the webhook (and the log) instead of the terminal.

### Step 2: one line, fully in the background

Downloads the script, installs Ollama and its service, pulls the model, and
posts the result to your webhook, all detached:

```bash
curl -fsSL https://raw.githubusercontent.com/dhoepp/mac-ollama/v1.0.4/install-ollama.sh -o install-ollama.sh && WEBHOOK_URL='https://your-webhook-url' bash install-ollama.sh --background
```

Leave out `WEBHOOK_URL='...'` if you don't want a status message. The prompt
returns immediately and you can close the Terminal window: everything,
including the Homebrew check, runs detached. Success and failure (such as a
missing Homebrew) are both posted to the webhook. Without a webhook, read
`~/Library/Logs/ollama-install.log`.

### Read it first

Pin the URL to a tag or commit so the file cannot change under you.

```bash
curl -fsSL https://raw.githubusercontent.com/dhoepp/mac-ollama/v1.0.4/install-ollama.sh -o install-ollama.sh
less install-ollama.sh
bash install-ollama.sh
```

Run it detached, so it returns immediately and keeps going in the background
(the Mac is kept awake until it finishes):

```bash
bash install-ollama.sh --background
tail -f ~/Library/Logs/ollama-install.log
```

Pick other models or settings with environment variables:

```bash
MODELS="qwen3:4b qwen3:8b" KEEP_ALIVE=5m bash install-ollama.sh
```

Get a status ping when it finishes (see "Webhook" below):

```bash
WEBHOOK_URL="https://example.invalid/hook" bash install-ollama.sh --background
```

| Variable | Default | Meaning |
| --- | --- | --- |
| `MODELS` | `qwen3:8b` | space-separated models to pull (`qwen3:8b` is about 5.2 GB) |
| `WEBHOOK_URL` | unset | if set, a JSON status is POSTed here on success or failure |
| `NUM_PARALLEL` | `1` | requests handled at once |
| `MAX_LOADED_MODELS` | `1` | models held in memory at once |
| `KEEP_ALIVE` | `2m` | idle time before a model leaves memory |
| `NICE` | `10` | CPU priority; higher yields more to the user |

## What it does

- Installs `ollama` with Homebrew and replaces the Homebrew service with its own
  launchd agent (`com.local.ollama`) that starts at login and restarts on crash.
- Runs the server at background priority with the settings above, so normal use
  of the Mac is not affected.
- Listens on `localhost:11434` only. Nothing is exposed to the network.
- Logs to `~/Library/Logs/ollama.log`.

The agent starts when the user logs in, not at boot. On a Mac that reboots
unattended, turn on automatic login for that account.

## Webhook

When `WEBHOOK_URL` is set, the script POSTs once when it finishes, whether it
succeeded or failed.

**Discord:** if the URL is a Discord webhook, it posts a one-line message such as
`[OK] Ollama installed on mac-mini in 412s. Models: qwen3:8b`, or
`[FAILED] Ollama install on mac-mini stopped at: pulling model qwen3:8b. ...`.

**Any other URL** gets JSON:

```json
{"status":"success","step":"done","error":"","host":"mac-mini","models":"qwen3:8b","seconds":412}
```

On failure, `status` is `failed`, `step` is where it stopped, and `error` has the
message. A failed post never fails the install. Webhook URLs can be secrets, so
pass it as an environment variable and never commit it.

## Check and remove

```bash
curl http://localhost:11434/api/tags
bash install-ollama.sh --uninstall
```

Uninstall removes the service but keeps downloaded models in `~/.ollama`.
