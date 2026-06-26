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
#
# IMPORTANT: do NOT put a `#`-style comment marker in the middle of a key
# line. In authorized_keys, `#` only starts a comment at the beginning of a
# line; a `#` in the middle is parsed as a literal token and makes sshd
# reject the key (it falls back to password auth). We detect prior installs
# by matching the wrapper path itself instead.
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

# The forced-command option list that gets prepended to each key line.
# No in-line marker — the wrapper path in `command="..."` is itself the
# signal that a key has already been processed.
forced="command=\"$wrapper\",no-port-forwarding,no-X11-forwarding,no-agent-forwarding"

# Escape the wrapper path for use in an awk regex.
wrapper_re="$(printf '%s' "$wrapper" | sed 's/[.[\*^$()+?{|]/\\&/g')"

awk -v forced="$forced" -v wrapper_re="$wrapper_re" '
    # Preserve leading comment lines and blanks verbatim.
    /^[[:space:]]*#/ { print; next }
    /^[[:space:]]*$/ { print; next }

    # Key line.
    {
        line = $0

        # Strip a previous forced command from us. Match a leading
        # command="...sandbox-wrapper..." possibly followed by comma-separated
        # options, up to the first whitespace before the key-type token.
        # We simply cut everything from the start of the line up to (but not
        # including) the first known key-type token.
        if (match(line, /(ssh-rsa|ssh-ed25519|ecdsa-sha2-[a-z0-9-]+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp[0-9]+@openssh\.com) /)) {
            line = substr(line, RSTART)
        } else if (match(line, /(ssh-rsa|ssh-ed25519|ecdsa-sha2-[a-z0-9-]+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp[0-9]+@openssh\.com)$/)) {
            # Key at end of line with no trailing space.
            line = substr(line, RSTART)
        }
        sub(/^[[:space:]]+/, "", line)
        print forced " " line
    }
' "$auth" > "$tmp"

# Preserve perms and ownership.
mode="$(stat -c '%a' "$auth")"
mv "$tmp" "$auth"
chmod "$mode" "$auth"

echo "Updated $auth. Every key now has the sandbox forced command."
echo
echo "Sanity-check the result — each key line should look like:"
echo "  command=\"$wrapper\",no-port-forwarding,... ssh-rsa AAAA... user@host"
echo
echo "Test with:    ssh localhost echo hello   (should run inside the container)"
echo "Debug with:   ssh -v localhost echo hello | grep -E 'Server accepts|Authentications that can continue'"