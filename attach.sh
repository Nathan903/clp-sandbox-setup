#!/bin/bash
# Open an interactive shell in the running sandbox container.
# Exit on any error.
set -e

script_dir="$( cd "$( dirname "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"
container_name=$USER-$(cat "$script_dir"/container-name)

if ! docker inspect -f '{{.State.Running}}' "$container_name" 2>/dev/null | grep -q true; then
    echo "Container '$container_name' is not running. Start it with ./run.sh first." >&2
    exit 1
fi

exec docker exec -it --user "$(id -u):$(id -g)" "$container_name" bash -l