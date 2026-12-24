#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Run as root inside a disposable test VM. OpenAI Codex assisted.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(realpath "$1")
plugins=$(realpath "$2")
for spec in normal:17 reverse:273 wildcard:17 wildcard:273 no-refresh:17 \
            recreate:17 recreate:273 ipv6:273 ipv6-recreate:273 \
            ipv6-wildcard:273 gap:17 ambiguous:17 selectors:17 out-first:17 pin-only:17
do
  IFS=: read -r mode req <<<"$spec"
  echo "Testing $mode with reqid $req"
  timeout 30 unshare -mnpf --mount-proc bash "$here/rekey.sh" "$root" "$plugins" "$mode" "$req"
done
