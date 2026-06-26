#!/bin/bash

# Exit on any error
set -e

script_dir="$( cd "$( dirname "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"

container_name=$USER-$(cat "$script_dir"/container-name)

docker image rm "$container_name"

