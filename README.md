# SecGuardRail for Codex CLI (Windows)

Check every Codex CLI action before it runs: shell commands, `apply_patch` file edits (every file in the patch) and MCP tool calls. Installed machine-wide by an administrator through Codex's managed `requirements.toml`, so developers and agents cannot switch it off.

This repository holds the source of everything the installer puts on a device, so your security team can read it before it runs on a laptop.

## What this repository contains

| File | What it is |
| --- | --- |
| `forwarder/` | The small hook forwarder installed to `C:\ProgramData\SecGuardRail\codex` (writable by administrators, readable by users). It sends each hook event to SecGuardRail and applies your fail mode if no answer arrives within 5 seconds |
| `requirements.example.toml` | The marked block the installer merges into `C:\ProgramData\OpenAI\Codex\requirements.toml` |
| `install-secguardrail-codex.ps1` | Reference copy of the install script (the dashboard generates yours with the deployment key) |
| `uninstall-secguardrail-codex.ps1` | Puts back the original `requirements.toml` byte for byte |
| `test/` | `codex-merge.ps1` checks the merge, backup, refused merges and the byte-for-byte restore in temporary folders; `blocked-action.ps1` runs the forwarder on a `.env` read and expects a deny |
| `SHA256SUMS` | Checksums of the scripts, to compare with the copy you were given |

## Install

1. Request access at [secguardrail.com/signup](https://secguardrail.com/signup?utm_source=github&utm_medium=repo&utm_campaign=codex-hooks) to get a workspace. The Codex CLI connector is on for every workspace.
2. In the dashboard, **Settings → Fleet deployment**: create a deployment key, choose Windows, download the **Codex CLI install script**.
3. On each device, in PowerShell opened with **Run as administrator**:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\install-secguardrail-codex.ps1
   ```

4. The script refuses unsafe merges (existing hooks, `hooks = false`) and changes nothing in that case. It ends with a live test: a test action must be denied and recorded, or everything is undone.
5. The device appears under **Agents** as `DEVICE-NAME (Codex)` as soon as it sends an event.

## What gets checked

- Shell commands, with the same policies as Claude Code's `Bash`.
- `apply_patch`: every `Add File`, `Update File`, `Delete File` and `Move to` path, so a second file in one patch cannot slip past a path rule.
- MCP tool calls, recorded with server and tool.
- Prompts that carry a credential are blocked; tool results are read for prompt injection.
- Tamper Protection policies deny agent edits to `~/.codex`, `.codex/`, `requirements.toml`, `managed_config.toml`, and commands using `--dangerously-bypass-hook-trust`, `CODEX_HOME` or `features.hooks`.
- **Fail mode:** if SecGuardRail is unreachable, slow or returns an error, the forwarder applies your workspace fail mode per tool class, closed by default for shell, file changes and MCP.

## Not covered today

- The Codex desktop app and IDE extension (not tested with SecGuardRail yet).
- Hosted web search (it never reaches local hooks).
- macOS and Linux (not tested yet).
- If the hook process itself is killed, Codex runs the action ([openai/codex#41979](https://github.com/openai/codex/issues/41979)).
- A local administrator can edit `requirements.toml`; the silence alert marks a device Unprotected when its events stop.

## Links

[Docs](https://secguardrail.com/docs?utm_source=github&utm_medium=repo&utm_campaign=codex-hooks#connect-codex-cli) · [Codex CLI security guide](https://secguardrail.com/codex-security?utm_source=github&utm_medium=repo&utm_campaign=codex-hooks) · [Pricing](https://secguardrail.com/?utm_source=github&utm_medium=repo&utm_campaign=codex-hooks#pricing) · Claude Code: [claude-code-hooks](https://github.com/secguardrail/claude-code-hooks) · Cursor: [cursor-hooks](https://github.com/secguardrail/cursor-hooks)

License: MIT. Security reports: info@secguardrail.com
