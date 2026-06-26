#!/bin/bash
# Start the sandbox container in the background so it persists across SSH
# sessions, reboots, and tool (VS Code / Claude Code / Antigravity) connections.
# Exit on any error.
set -e

script_dir="$( cd "$( dirname "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"
container_name=$USER-$(cat "$script_dir"/container-name)

# If the container already exists, just start it (idempotent).
if docker inspect --type=container "$container_name" >/dev/null 2>&1; then
    state="$(docker inspect -f '{{.State.Running}}' "$container_name" 2>/dev/null || echo false)"
    if [ "$state" = "true" ]; then
        echo "Container '$container_name' is already running."
    else
        echo "Starting existing container '$container_name'..."
        docker start "$container_name"
    fi
    echo
    echo "Get a shell with:    ./attach.sh"
    echo "Or just SSH in:      ssh $USER@<this-host>   (forced command drops you in the sandbox)"
    exit 0
fi

# First-time creation: start detached with a long-running command so the
# container stays alive even when no one is attached. We drop --rm so the
# container's filesystem persists, and add --restart unless-stopped so it
# survives host reboots.
echo "Creating and starting container '$container_name'..."
docker run -d \
    --security-opt seccomp=unconfined \
    --restart unless-stopped \
    --name "$container_name" \
    --network host \
    --env UID="$(id -u)" \
    --env GID="$(id -g)" \
    --mount "type=bind,src=/mnt/storage-3T-1,dst=/mnt/storage-3T-1" \
    --mount "type=bind,src=/mnt/storage-3T-2,dst=/mnt/storage-3T-2" \
    --mount "type=bind,src=/mnt/storage-3T-3,dst=/mnt/storage-3T-3" \
    --mount "type=volume,src=nfs-homes,dst=/homes" \
    --mount "type=volume,src=nfs-sharedDriveNoBackup,dst=/sharedDriveNoBackup" \
    --mount "type=bind,src=$(readlink -f ~),dst=/home/$USER" \
    -v /var/run/docker.sock:/var/run/docker.sock \
    "$container_name" \
    sleep infinity

echo
echo "Container '$container_name' is running in the background."
echo "Get a shell with:    ./attach.sh"
echo "Or just SSH in:      ssh $USER@<this-host>"