#!/bin/sh
# CI entry: installs the packaging tools on GitHub's Ubuntu ARM64 runner, then
# builds, tests and packages as root. dist/ is handed back to the runner user,
# which then starts the package as a Gizlet OS that runs apps without root does.
set -eu

project=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
"$project/tests/input.sh"
sudo apt-get update -q
sudo apt-get install -y -q --no-install-recommends mmdebstrap squashfs-tools debian-archive-keyring python3 qemu-user-static
sudo "$project/scripts/package.sh"
sudo chown -R "$(id -u):$(id -g)" "$project/dist"

# Ubuntu lets only programs with an AppArmor profile use user namespaces;
# Gizlet OS lets every program, as the kernel does by default.
if [ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo 0)" != 0 ]; then
    sudo sysctl -q -w kernel.apparmor_restrict_unprivileged_userns=0
fi
"$project/tests/no-root.sh" "$project"/dist/*.gzl
