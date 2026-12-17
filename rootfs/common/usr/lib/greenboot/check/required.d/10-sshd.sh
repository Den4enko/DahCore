#!/usr/bin/bash
#
# greenboot health check: the machine must be reachable over SSH.
# If this keeps failing after an update, greenboot goes back to the previous
# image. Skipped when the admin has disabled sshd.
set -euo pipefail

systemctl is-enabled --quiet sshd.service || { echo "sshd is disabled, skipping"; exit 0; }

# The check may run before sshd is started
for _ in {1..60}; do
    systemctl is-active --quiet sshd.service && { echo "sshd is running"; exit 0; }
    sleep 2
done

echo "sshd is not running" >&2
exit 1
