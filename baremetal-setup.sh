#!/usr/bin/env bash
# setup.sh — Bootstrap a fresh Ubuntu (Jammy) server for CLP development
# Derived from command history on the existing CLP dev box.
# Usage:  bash setup.sh [CLP_REPO_URL] [CLP_BRANCH]
#   CLP_REPO_URL  defaults to https://github.com/Nathan903/clp.git
#   CLP_BRANCH    defaults to main
set -euo pipefail

CLP_REPO_URL="${1:-https://github.com/Nathan903/clp.git}"
CLP_BRANCH="${2:-main}"
CLP_DIR="$HOME/clp"

log() { printf '\n\033[1;34m[setup]\033[0m %s\n' "$*"; }
err() { printf '\n\033[1;31m[error]\033[0m %s\n' "$*" >&2; }

if [[ $EUID -eq 0 ]]; then
  err "Don't run this as root — it uses \$HOME and adds your user to the docker group."
  exit 1
fi

# ---------------------------------------------------------------------------
# 1. Base system packages
# ---------------------------------------------------------------------------
log "Updating apt and installing base packages…"
sudo apt-get update
sudo apt-get install -y \
  git ca-certificates curl \
  tmux nano vim \
  time

curl https://sh.rustup.rs -sSf | sh -s -- -y

curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.5/install.sh | bash
# in lieu of restarting the shell
\. "$HOME/.nvm/nvm.sh"
# Download and install Node.js:
nvm install 24

curl -fsSL https://claude.ai/install.sh | bash
npx --registry=https://npm.yscope.io   "--//npm.yscope.io/:_auth=$(echo -n user:YScope2025 | base64)"   @yscope-private/llm-helper

# ---------------------------------------------------------------------------
# 2. Docker (get-docker.com)
# ---------------------------------------------------------------------------
if ! command -v docker >/dev/null 2>&1; then
  log "Installing Docker…"
  curl -fsSL https://get.docker.com | sudo sh
  log "Adding $USER to the docker group…"
  sudo usermod -aG docker "$USER"
  echo "Note: run 'newgrp docker' (or relogin) before using docker without sudo."
else
  log "Docker already installed, skipping."
fi

# ---------------------------------------------------------------------------
# 3. Clone CLP (with submodules)
# ---------------------------------------------------------------------------
if [[ -d "$CLP_DIR/.git" ]]; then
  log "CLP repo already exists at $CLP_DIR — fetching latest…"
  cd "$CLP_DIR"
  git fetch --all --prune
  git checkout "$CLP_BRANCH"
  git pull --ff-only
else
  log "Cloning CLP ($CLP_REPO_URL) into $CLP_DIR…"
  git clone --recurse-submodules "$CLP_REPO_URL" "$CLP_DIR"
  cd "$CLP_DIR"
  git checkout "$CLP_BRANCH"
fi

# ---------------------------------------------------------------------------
# 4. Install CLP library dependencies (PIPX + install-all.sh)
#    These env vars were required in the original setup.
# ---------------------------------------------------------------------------
export PIPX_BIN_DIR=/usr/local/bin
export PIPX_HOME=/opt/pipx

log "Running CLP lib_install install-all.sh…"
sudo -E env \
  PIPX_BIN_DIR=/usr/local/bin \
  PIPX_HOME=/opt/pipx \
  components/core/tools/scripts/lib_install/ubuntu-jammy/install-all.sh

# ---------------------------------------------------------------------------
# 5. Download/init remaining build dependencies
# ---------------------------------------------------------------------------
log "Running deps-download/init.sh…"
tools/scripts/deps-download/init.sh

# ---------------------------------------------------------------------------
# 6. Git identity (needed for commits / branches)
# ---------------------------------------------------------------------------
log "Configuring git identity…"
git config --global user.name "Nathan"
git config --global user.email "30803215+Nathan903@users.noreply.github.com"

# ---------------------------------------------------------------------------
# 7. Smoke test: build core + run timestamp-parser unit tests
# ---------------------------------------------------------------------------
log "Building core (task)…"
# `task` was installed by install-all.sh into /usr/local/bin
export PATH="/usr/local/bin:$PATH"

if command -v task >/dev/null 2>&1; then
  log "Running 'task' (full build)…"
  if groups | grep -q '\bdocker\b'; then
    time task
    log "Building & running clp-s timestamp-parser unit tests…"
    cmake --build build/core --target unitTest \
      && ./build/core/unitTest "[clp-s][timestamp-parser]"
  elif getent group docker | grep -qw "$USER"; then
    log "Running within 'docker' group subshell..."
    sg docker -c 'time task'
    log "Building & running clp-s timestamp-parser unit tests…"
    sg docker -c 'cmake --build build/core --target unitTest && ./build/core/unitTest "[clp-s][timestamp-parser]"'
  else
    time task
    log "Building & running clp-s timestamp-parser unit tests…"
    cmake --build build/core --target unitTest \
      && ./build/core/unitTest "[clp-s][timestamp-parser]"
  fi
else
  err "'task' not found on PATH — check that /usr/local/bin is in your PATH."
  err "Run:  export PATH=\"/usr/local/bin:\$PATH\""
fi


log "Done. CLP is ready at $CLP_DIR on branch '$CLP_BRANCH'."
log "Useful next steps:"
log "  cd $CLP_DIR"
log "  task -l                          # list available tasks"
log "  task tests:integration           # integration tests"
log "  task lint:check-cpp-full         # full C++ lint"
log "  . build/toolchains/rust/env && cargo test --all   # Rust tests"
log "  newgrp docker                    # activate docker group without relogin"
