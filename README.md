# Persistent SSH sandbox setup

This extends the `jammy/` container template so that:

1. The sandbox container runs **persistently** in the background (survives
   SSH disconnects and host reboots).
2. Every SSH session — interactive login, `ssh host "cmd"`, VS Code
   Remote-SSH, Claude Code, Google Antigravity — **automatically runs inside
   the sandbox**, because you have no sudo on the host but full sudo inside
   the container.

No sudo is required on the host. The only host-side file touched is
`~/.ssh/authorized_keys`, plus `~/bin/sandbox-wrapper`.

## Files

| File | Purpose |
|------|---------|
| `run.sh` | Start the container detached + persistent (`--restart unless-stopped`, `sleep infinity`). Idempotent: re-runs just start it. |
| `attach.sh` | Get an interactive shell in the running container (`docker exec -it`). |
| `sandbox-wrapper` | SSH forced-command handler. Goes in `~/bin/sandbox-wrapper` on the host. Routes interactive logins and `ssh host "cmd"` invocations into the container; passes `scp`/`sftp` through to the host shell. |
| `install-ssh-forced-command.sh` | One-shot installer that prepends `command="~/bin/sandbox-wrapper"` to every key in `~/.ssh/authorized_keys`. Re-runnable. |

`Dockerfile`, `container-name`, and `build.sh` from the original template are
unchanged — keep using them.

## Setup order on the new server

```sh
# 1. Copy the jammy template over (Dockerfile, build.sh, container-name, files/...)
#    and copy these sandbox-setup scripts into the same directory.

# 2. Build the image (only needed once, or when you change the Dockerfile)
./build.sh

# 3. Start the persistent container
./run.sh

# 4. Install the wrapper on the host
mkdir -p ~/bin
cp sandbox-wrapper ~/bin/sandbox-wrapper
chmod +x ~/bin/sandbox-wrapper

# 5. Pin the container name so the wrapper doesn't have to guess
echo "$USER-$(cat container-name)" > ~/.sandbox-container-name

# 6. Install the forced command on every SSH key
./install-ssh-forced-command.sh
```

## Verify

```sh
# From your laptop, after copying your key:
ssh you@newserver echo hello
#  -> "hello" is printed by bash running INSIDE the container

ssh you@newserver
#  -> interactive prompt, `hostname` shows the container's hostname,
#     `sudo apt install ...` works, `which clp-*` finds the deps image tools
```

If VS Code Remote-SSH / Claude Code / Antigravity are already configured to
connect to this host, just reconnect — their remote command execution will
now flow through the forced command into the container. The first reconnect
may be slow because VS Code Server reinstalls into `~/.vscode-server/` (which
is your bind-mounted home, so it persists after).

## How the forced command works

sshd, when a key has `command="..."` in `authorized_keys`, ignores the
command the client requested and runs the forced command instead. The
client's requested command is preserved in `$SSH_ORIGINAL_COMMAND`. So:

- `ssh host` (no command) → `SSH_ORIGINAL_COMMAND` empty → wrapper runs
  `docker exec -it sandbox bash -l` → interactive shell in the container.
- `ssh host "make test"` → `SSH_ORIGINAL_COMMAND="make test"` → wrapper runs
  `docker exec -i sandbox bash -c "make test"` → command runs in container.
- `scp file host:~/path` → wrapper sees the scp command, passes it to the
  host shell → file lands in `~` on the host, which is the same directory
  the container sees because home is bind-mounted.

## Caveats

* **Container restart kills in-container processes.** `docker exec` processes
  (including the VS Code Server node process) die if the container restarts.
  VS Code will reconnect and relaunch it; Claude Code / Antigravity reconnect
  on their next command. The container itself comes back via
  `--restart unless-stopped`.

* **scp goes to the host shell, not the container.** This is intentional so
  file transfers work. Because `~` is bind-mounted into the container, a file
  scp'd to `host:~/foo` is visible as `~/foo` inside the container.

* **Don't put an auto-exec in `~/.bash_profile` on the host.** With the forced
  command already handling SSH, a `~/.bash_profile` exec would only matter for
  password auth (which you're not using) and risks a loop because `~/.bash_profile`
  is shared with the container via the home bind-mount. If you ever enable
  password auth, guard it with `[ -z "$IN_SANDBOX" ]` and set `IN_SANDBOX=1`
  in the container env.

* **Existing host-side tools that bypass SSH** (e.g. a cron job running
  `make` directly on the host) won't be in the sandbox. That's usually
  what you want.

## Uninstall

```sh
# Remove the forced command from all keys (leaves keys themselves intact)
sed -i 's|^command="[^"]*",no-port-forwarding,no-X11-forwarding,no-agent-forwarding # sandbox-forced-command ||' ~/.ssh/authorized_keys
# Stop and remove the container
docker stop "$USER-$(cat container-name)" && docker rm "$USER-$(cat container-name)"
```