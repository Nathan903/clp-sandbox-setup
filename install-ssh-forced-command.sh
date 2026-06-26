#!/bin/bash
# install-ssh-forced-command.sh
#
# Installs sandbox-wrapper as a forced command on every key in
# ~/.ssh/authorized_keys. After running this, every SSH connection that uses
# one of those keys (interactive login, `ssh host "cmd"`, VS Code Remote-SSH,
# Claude Code, Antigravity) will execute inside the sandbox container.
#
# Safe to re-run: it refreshes the forced command on already-tagged keys and
# adds it to any new keys, without duplicating.
#
# No sudo required. Only touches ~/.ssh/authorized_keys.
set -euo pipefail

wrapper="$HOME/bin/sandbox-wrapper"

if [ ! -x "$wrapper" ]; then
    echo "Install sandbox-wrapper to $wrapper (chmod +x) before running this." >&2
    exit 1
fi

auth="$HOME/.ssh/authorized_keys"
if [ ! -f "$auth" ]; then
    echo "$auth does not exist. Create it first (with your public keys) and re-run." >&2
    exit 1
fi

tmp="$(mktemp)"
marker="# sandbox-forced-command"

# Rewrite each key line:
#   - strip any previous forced command (from us or otherwise) and our marker
#   - prepend our forced command + marker
forced="command=\"$wrapper\",no-port-forwarding,no-X11-forwarding,no-agent-forwarding $marker"

awk -v forced="$forced" -v marker="$marker" '
    # Preserve leading comment lines and blanks verbatim.
    /^[[:space:]]*#/ { print; next }
    /^[[:space:]]*$/ { print; next }

    # Key line: strip an existing forced command (command="..." or a leading
    # option list up to the key type token) and our marker, then re-add ours.
    {
        line = $0
        # Remove our marker if present.
        sub(marker, "", line)
        # Strip a leading command="..." (with optional comma-separated options
        # before it) up to the first whitespace-delimited key-type token.
        # We do this by finding the first occurrence of a known key-type token
        # and cutting everything before it.
        if (match(line, /(ssh-rsa|ssh-ed25519|ecdsa-sha2-[a-z0-9-]+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp[0-9]+@openssh\.com) /)) {
            line = substr(line, RSTART)
        }
        # Trim leading whitespace left over after stripping options.
        sub(/^[[:space:]]+/, "", line)
        print forced " " line
    }
' "$auth" > "$tmp"

# Preserve perms.
mode="$(stat -c '%a' "$auth")"
mv "$tmp" "$auth"
chmod "$mode" "$auth"

echo "Updated $auth. Every key now has the sandbox forced command."
echo "Verify with:  grep -c ssh- ~/.ssh/authorized_keys"
echo "Test with:    ssh localhost echo hello   (should run inside the container)"