#!/bin/bash
# ctl status: asks this company's own peer how much of each workspace's ledger it holds, and which
# of the chat's rules each workspace runs.
source "$(dirname "$0")/lib.sh"
read_company
use_admin

echo "$COMPANY_NAME ($COMPANY_ID)"
# The peer prints a heading, then one channel name on each line.
channels="$(peer channel list 2>/dev/null | grep -E '^[a-z][a-z0-9.-]*$' || true)"
if [ -z "$channels" ]; then
  echo "The peer did not answer, or has not joined a workspace yet."
  exit 1
fi
printf '%-14s %8s  %-6s %s\n' "Workspace" "Blocks" "Rules" "Newest block hash"
for channel in $channels; do
  info="$(peer channel getinfo -c "$channel" 2>/dev/null | sed -n 's/^Blockchain info: //p')"
  # Fabric keeps the chat's rules as a version of the chaincode: rules 2 are version 2.0.
  version="$(peer lifecycle chaincode querycommitted -C "$channel" -n "$CC_NAME" --output json 2>/dev/null | jq -r '.version // empty' 2>/dev/null || true)"
  rules="$(rules_of_version "$version")"
  if [ -z "$info" ]; then
    printf '%-14s %8s  %-6s %s\n' "$channel" "-" "-" "not reachable"
  else
    printf '%-14s %8s  %-6s %s\n' "$channel" "$(jq -r .height <<<"$info")" "${rules:-${version:--}}" "$(jq -r .currentBlockHash <<<"$info")"
  fi
done
