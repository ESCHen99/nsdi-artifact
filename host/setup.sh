#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HUGE_DIR="${SCRIPT_DIR}/huge"

# Reserve some static hugepages
sudo setpci -s 2a:00.1 COMMAND=02
sudo sh -c "echo 2 > /sys/devices/system/node/node0/hugepages/hugepages-1048576kB/nr_hugepages"
echo 2000000 | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_min_freq >/dev/null
echo 2000000 | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_max_freq >/dev/null

# Mount huge page under host/huge
mkdir -p "${HUGE_DIR}"
if ! mountpoint -q "${HUGE_DIR}"; then
    sudo mount -t hugetlbfs -o pagesize=1G none "${HUGE_DIR}"
fi
sudo chmod 1777 "${HUGE_DIR}"

# Marker that the system has been configured. Lives in /dev/shm so it is
# cleared on reboot — exactly when the settings above go stale.
touch /dev/shm/.agilex_kv_setup