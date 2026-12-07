#!/bin/bash
# Cards and workspaces: how this company's node comes to share a ledger with another company's.
# Sourced after lib.sh, read_company and use_admin.
#
#   A card is a company's public face: its ID and name, its root certificate, and the addresses of
#   its peer and its orderer. It holds nothing secret.
#
#   A workspace's first block says which companies are on it and how that may change. Whoever
#   starts a workspace builds that block from the members' cards, and sends it to the others with
#   the cards: an invitation. Each of them works out for itself what the block should say for those
#   cards, and joins only if the block says exactly that.

# The rules a workspace started by this server begins with: the newest it knows.
RULES_NOW="$(jq -cn --arg n "$CC_NAME" --arg v "$(rules_version "$RULES_NEWEST")" '{name: $n, version: $v, sequence: 1}')"
ENDPOINT_RE='^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*:[0-9]{1,5}$'

# The fingerprint two administrators can read to each other to be sure a card was not swapped on the way.
fingerprint() {
  openssl x509 -in "$1" -noout -fingerprint -sha256 | sed 's/^[^=]*=//; s/://g' | tr 'A-F' 'a-f'
}

# This company's own card, as JSON.
own_card() {
  local list=/dev/null
  # Once this company has revoked a certificate, the list of them travels with its card, so that a
  # workspace it is put on refuses them from its first block. Until then the card has no such part.
  [ ! -s "$CRL" ] || list="$CRL"
  jq -n --arg id "$COMPANY_ID" --arg name "$COMPANY_NAME" --arg color "$COMPANY_COLOR" \
    --arg peer "$PEER_HOST:7051" --arg orderer "$ORDERER_HOST:7050" --arg cluster "$ORDERER_HOST:7055" \
    --rawfile ca "$NODE/ca-cert.pem" --rawfile tls "$NODE/orderer/tls/server.crt" --rawfile revoked "$list" \
    '{fabricChatCard: 1, id: $id, name: $name, color: $color, peer: $peer, orderer: $orderer, cluster: $cluster, ca: $ca, ordererTls: $tls}
     + (if $revoked == "" then {} else {revoked: $revoked} end)'
}

# Writes this company's card afresh: for the app to show, and among the cards this node keeps.
write_own_card() {
  own_card >"$NODE/card.json.new"
  mv "$NODE/card.json.new" "$NODE/card.json"
  cp "$NODE/card.json" "$APP/card.json.new"
  mv "$APP/card.json.new" "$APP/card.json"
  keep_card "$NODE/card.json" >/dev/null
}

# lay_card <card file> <folder>: checks a card, then lays it out under <folder>/<company ID> the way
# Fabric's tools read a company: its root certificate, and how to read roles from certificates.
# The two certificates are written byte for byte as the card holds them, so that every company
# that builds a first block from the same cards gets the same block. Prints the company's ID.
lay_card() {
  local file="$1" root="$2" id name field value dir
  jq -e 'type == "object" and .fabricChatCard == 1' "$file" >/dev/null 2>&1 || fail "That is not a Fabric Chat company card."
  id="$(jq -r '.id // empty | tostring' "$file")"
  [[ "$id" =~ $HOST_RE ]] && [[ "$id" == *.* ]] && [ "${#id}" -le 64 ] || fail "A card's company ID is not a domain name."
  name="$(jq -r '.name // empty | tostring' "$file")"
  [ -n "$name" ] && [ "${#name}" -le 60 ] || fail "The card of $id has no usable company name."
  for field in peer orderer cluster; do
    value="$(jq -r --arg f "$field" '.[$f] // empty | tostring' "$file")"
    [[ "$value" =~ $ENDPOINT_RE ]] || fail "The card of $id has no usable address for its $field."
  done

  dir="$root/$id"
  mkdir -p "$dir/msp/cacerts" "$dir/msp/tlscacerts"
  jq -j '.ca // empty | tostring' "$file" >"$dir/ca-cert.pem"
  jq -j '.ordererTls // empty | tostring' "$file" >"$dir/orderer-tls.pem"
  openssl x509 -in "$dir/ca-cert.pem" -noout -ext basicConstraints 2>/dev/null | grep -q 'CA:TRUE' ||
    fail "The card of $id does not hold a root certificate."
  openssl verify -CAfile "$dir/ca-cert.pem" "$dir/orderer-tls.pem" >/dev/null 2>&1 ||
    fail "The card of $id does not add up: its orderer's certificate was not signed under its root certificate."
  value="$(jq -r '.cluster' "$file")"
  openssl x509 -in "$dir/orderer-tls.pem" -noout -checkhost "${value%:*}" 2>/dev/null | grep -q 'does match' ||
    fail "The card of $id does not add up: its orderer's certificate is for another address than the card gives."
  cp "$dir/ca-cert.pem" "$dir/msp/cacerts/ca-cert.pem"
  cp "$dir/ca-cert.pem" "$dir/msp/tlscacerts/ca-cert.pem"
  node_ous "$dir/msp"
  # A card may carry the list of certificates its company has revoked. The list counts only if
  # that company's own authority signed it. Rules made from this card then hold it from the start.
  if [ -n "$(jq -r '.revoked // empty | tostring' "$file")" ]; then
    mkdir -p "$dir/msp/crls"
    jq -j '.revoked | tostring' "$file" >"$dir/msp/crls/crl.pem"
    openssl crl -in "$dir/msp/crls/crl.pem" -CAfile "$dir/ca-cert.pem" -noout 2>&1 | grep -q 'verify OK' ||
      fail "The card of $id does not add up: its list of revoked certificates was not signed under its root certificate."
  fi
  jq -c . "$file" >"$dir/card.json"
  echo "$id"
}

# keep_card <card file>: files a card with the companies this server knows. A company's root
# certificate is who it is, so a second card with the same ID and another certificate is refused.
keep_card() {
  local file="$1" work id
  work="$(mktemp -d)"
  # A card that fails its check is turned away here, by hand. This function is often called inside
  # "$(...)", where bash does not stop at a failed step. Going on without an ID would then clear
  # the folder of every company this server knows, a few lines further down.
  if ! id="$(lay_card "$file" "$work")" || [ -z "$id" ] || [ ! -f "$work/$id/card.json" ]; then
    rm -rf "$work"
    exit 1
  fi
  if [ -f "$COMPANIES/$id/ca-cert.pem" ] && ! cmp -s "$COMPANIES/$id/ca-cert.pem" "$work/$id/ca-cert.pem"; then
    fail "A company called $id is already known to this server under a different root certificate. A new root certificate makes it a different company, and it cannot take over the name."
  fi
  mkdir -p "$COMPANIES"
  rm -rf "$COMPANIES/$id"
  mv "$work/$id" "$COMPANIES/$id"
  rm -rf "$work"
  echo "$id"
}

# probe <address> <root certificate>: tries one address from this server. Prints whether anything
# answered there, and whether it proved to be that company's node: it holds a certificate signed
# under the root certificate on the card, for the name on the card. Only that root counts, not the
# ones a browser would trust.
probe() {
  local address="$1" ca="$2" host="${1%:*}" said reached=false proven=false
  said="$(timeout 6 openssl s_client -connect "$address" -servername "$host" -CAfile "$ca" -no-CApath -no-CAstore -verify_hostname "$host" </dev/null 2>&1 || true)"
  if grep -q '^CONNECTED' <<<"$said"; then
    reached=true
    if grep -Eq 'Verify return code: 0 \(ok\)|Verification: OK' <<<"$said"; then
      proven=true
    fi
  fi
  jq -cn --arg address "$address" --argjson reached "$reached" --argjson proven "$proven" '{address: $address, reached: $reached, proven: $proven}'
}

# reach <cards folder> <company ID>: tries that company's peer and orderer from this server, all
# three addresses at once. Over the internet a closed port or a name that points elsewhere is the
# likeliest thing to be wrong, and without this a workspace would simply never become ready.
reach() {
  local dir="$1/$2" work field
  work="$(mktemp -d)"
  for field in peer orderer cluster; do
    probe "$(jq -r --arg f "$field" '.[$f]' "$dir/card.json")" "$dir/ca-cert.pem" >"$work/$field" &
  done
  wait
  jq -cn --slurpfile peer "$work/peer" --slurpfile orderer "$work/orderer" --slurpfile cluster "$work/cluster" \
    '{peer: $peer[0], orderer: $orderer[0], cluster: $cluster[0]}'
  rm -rf "$work"
}

# write_rules <folder> <cards folder> <company ID>...: writes configtx.yaml, from which Fabric's
# configtxgen makes a workspace's first block. The companies are given in sorted order.
write_rules() {
  local dir="$1" root="$2" id endpoint
  shift 2
  {
    echo "# Written by ctl. Read by configtxgen to make a shared workspace's first block."
    echo "Profiles:"
    echo "  Shared:"
    echo "    Policies:"
    echo '      Readers: { Type: ImplicitMeta, Rule: "ANY Readers" }'
    echo '      Writers: { Type: ImplicitMeta, Rule: "ANY Writers" }'
    echo '      Admins: { Type: ImplicitMeta, Rule: "MAJORITY Admins" }'
    echo "    Capabilities: { V2_0: true }"
    echo "    Orderer:"
    echo "      OrdererType: etcdraft"
    echo "      BatchTimeout: 1s"
    echo "      BatchSize:"
    echo "        MaxMessageCount: 50"
    echo "        AbsoluteMaxBytes: 10 MB"
    echo "        PreferredMaxBytes: 2 MB"
    echo "      EtcdRaft:"
    # Every member's orderer takes part in ordering, and no other. An orderer sees every
    # transaction it orders, so a company outside the workspace must not be one of them.
    echo "        Consenters:"
    for id in "$@"; do
      endpoint="$(jq -r '.cluster' "$root/$id/card.json")"
      echo "          - Host: ${endpoint%:*}"
      echo "            Port: ${endpoint##*:}"
      echo "            ClientTLSCert: $root/$id/orderer-tls.pem"
      echo "            ServerTLSCert: $root/$id/orderer-tls.pem"
    done
    echo "      Organizations:"
    for id in "$@"; do
      echo "        - Name: $id"
      echo "          ID: $id"
      echo "          MSPDir: $root/$id/msp"
      echo "          Policies:"
      echo "            Readers: { Type: Signature, Rule: \"OR('$id.member')\" }"
      echo "            Writers: { Type: Signature, Rule: \"OR('$id.orderer')\" }"
      echo "            Admins: { Type: Signature, Rule: \"OR('$id.admin')\" }"
      echo "          OrdererEndpoints:"
      echo "            - $(jq -r '.orderer' "$root/$id/card.json")"
    done
    echo "      Policies:"
    echo '        Readers: { Type: ImplicitMeta, Rule: "ANY Readers" }'
    echo '        Writers: { Type: ImplicitMeta, Rule: "ANY Writers" }'
    echo '        Admins: { Type: ImplicitMeta, Rule: "MAJORITY Admins" }'
    echo '        BlockValidation: { Type: ImplicitMeta, Rule: "ANY Writers" }'
    echo "      Capabilities: { V2_0: true }"
    echo "    Application:"
    echo "      Organizations:"
    for id in "$@"; do
      endpoint="$(jq -r '.peer' "$root/$id/card.json")"
      echo "        - Name: $id"
      echo "          ID: $id"
      echo "          MSPDir: $root/$id/msp"
      echo "          Policies:"
      echo "            Readers: { Type: Signature, Rule: \"OR('$id.admin', '$id.peer', '$id.client')\" }"
      echo "            Writers: { Type: Signature, Rule: \"OR('$id.admin', '$id.client')\" }"
      echo "            Admins: { Type: Signature, Rule: \"OR('$id.admin')\" }"
      echo "            Endorsement: { Type: Signature, Rule: \"OR('$id.peer')\" }"
      echo "          AnchorPeers:"
      echo "            - Host: ${endpoint%:*}"
      echo "              Port: ${endpoint##*:}"
    done
    echo "      Policies:"
    echo '        Readers: { Type: ImplicitMeta, Rule: "ANY Readers" }'
    echo '        Writers: { Type: ImplicitMeta, Rule: "ANY Writers" }'
    echo '        Admins: { Type: ImplicitMeta, Rule: "MAJORITY Admins" }'
    # More than half of the companies must approve the rules before they run, and more than half
    # must endorse a transaction before it counts.
    echo '        LifecycleEndorsement: { Type: ImplicitMeta, Rule: "MAJORITY Endorsement" }'
    echo '        Endorsement: { Type: ImplicitMeta, Rule: "MAJORITY Endorsement" }'
    echo "      Capabilities: { V2_5: true }"
  } >"$dir/configtx.yaml"
}

# make_block <folder> <channel>: the first block for the rules written in that folder.
make_block() {
  local said
  if ! said="$(FABRIC_CFG_PATH="$1" configtxgen -profile Shared -channelID "$2" -outputBlock "$1/genesis.block" 2>&1)"; then
    tail -3 <<<"$said" >&2
    fail "The workspace's first block could not be made."
  fi
}

# What a first block says, with the parts that differ from one making to the next left out: the
# companies, their certificates, who orders, and every rule for changing any of it. Each company's
# list of revoked certificates is left out too. It is that company's own business, a list counts
# only if its own authority signed it, and a release older than 0.4.0 does not put it in.
config_of() {
  configtxlator proto_decode --type common.Block --input "$1" |
    jq -S '.data.data[0].payload.data.config | walk(if type == "object" then del(.revocation_list) else . end)'
}

block_channel() {
  configtxlator proto_decode --type common.Block --input "$1" | jq -r '.data.data[0].payload.header.channel_header.channel_id'
}

# The number of the block in a file, or 0 when it cannot be read.
block_number() {
  local number
  number="$(configtxlator proto_decode --type common.Block --input "$1" 2>/dev/null | jq -r '.header.number // 0' 2>/dev/null || true)"
  [[ "$number" =~ ^[0-9]+$ ]] && echo "$number" || echo 0
}

# How many blocks of a workspace this company's peer holds, or 0 when it cannot say.
peer_height() {
  local height
  height="$(peer channel getinfo -c "$1" 2>/dev/null | sed -n 's/^Blockchain info: //p' | jq -r '.height // 0' 2>/dev/null || true)"
  [[ "$height" =~ ^[0-9]+$ ]] && echo "$height" || echo 0
}

# join_nodes <channel> <first block>: hands the block to this company's orderer and peer.
join_nodes() {
  # The peer always starts from the first block and reads on from there. The orderer of a company
  # that joins later is given the block that holds the rules as they stand, and fetches the rest.
  local channel="$1" block="$2" rules="${3:-$2}" said
  said="$(osnadmin channel list --channelID "$channel" "${ORDERER_ADMIN[@]}" 2>&1 || true)"
  if ! grep -q '^Status: 200' <<<"$said"; then
    said="$(osnadmin channel join --channelID "$channel" --config-block "$rules" "${ORDERER_ADMIN[@]}" 2>&1 || true)"
    grep -q '^Status: 201' <<<"$said" || {
      tail -2 <<<"$said" >&2
      fail "This company's orderer could not join the workspace."
    }
  fi
  said="$(peer channel list 2>&1 || true)"
  if ! grep -qx "$channel" <<<"$said"; then
    said="$(peer channel join -b "$block" 2>&1 || true)"
    grep -q 'Successfully submitted proposal to join channel' <<<"$said" || {
      tail -2 <<<"$said" >&2
      fail "This company's peer could not join the workspace."
    }
  fi
}

# set_status <channel> <waiting|agreeing|ready> <approvals as JSON> [rules in force] [move as JSON]:
# notes where a workspace has got to, and tells the app if that is news. The move is there while a
# workspace is on its way to newer rules: which ones, and which companies are ready for them.
set_status() {
  local file="$WORKSPACES/$1/status.json" now
  now="$(jq -cn --arg status "$2" --argjson approvals "$3" --argjson rules "${4:-0}" --argjson move "${5:-null}" \
    '{status: $status, approvals: $approvals, rules: $rules} + (if $move == null then {} else {move: $move} end)')"
  if [ "$(cat "$file" 2>/dev/null || true)" != "$now" ]; then
    echo "$now" >"$file"
    publish_state
    echo "workspace $1: $2 $3${4:+, rules $4}${5:+, moving $5}"
  fi
}

# The chat's rules in force on a workspace, as Fabric reports them: the version, how many times
# they have been set, and which companies approved them. "{}" when none are in force yet.
committed_rules() {
  peer lifecycle chaincode querycommitted -C "$1" -n "$CC_NAME" --output json 2>/dev/null || echo '{}'
}

# Notes which rules the home workspace runs. ctl setup put them in force.
note_home_rules() {
  local running
  running="$(rules_of_version "$(committed_rules "$CHANNEL" | jq -r '.version // empty' 2>/dev/null || true)")"
  if [ -n "$running" ]; then
    echo "{\"status\":\"ready\",\"approvals\":{},\"rules\":$running}" >"$WORKSPACES/$CHANNEL/status.json"
  fi
}

# Writes what the app needs to know about this node's workspaces and the companies in them.
publish_state() {
  local work dir id mark refusing
  work="$(mktemp -d)"
  mark="$(crl_mark)"
  for dir in "$WORKSPACES"/*/; do
    [ -f "$dir/workspace.json" ] || continue
    [ -f "$dir/status.json" ] || echo '{"status":"waiting","approvals":{},"rules":0}' >"$dir/status.json"
    # Whether the workspace's rules hold this company's list of revoked certificates, if it has one.
    refusing=true
    if [ -f "$CRL" ] && [ "$(cat "$dir/crl.applied" 2>/dev/null || true)" != "$mark" ]; then refusing=false; fi
    # "rules" in workspace.json is what the workspace started with. Once rules are in force, the
    # app is told those instead.
    jq -c --slurpfile at "$dir/status.json" --argjson refusing "$refusing" \
      '. + {status: $at[0].status, approvals: $at[0].approvals, move: ($at[0].move // null), refusing: $refusing,
            rules: (if ($at[0].rules // 0) > 0 then $at[0].rules else (.rules // 1) end)}' "$dir/workspace.json" >>"$work/workspaces"
  done
  for dir in "$COMPANIES"/*/; do
    [ -f "$dir/card.json" ] || continue
    jq -c --arg print "$(fingerprint "$dir/ca-cert.pem")" '{id, name, color: (.color // "#4b6bfb"), peer, orderer, fingerprint: $print}' "$dir/card.json" >>"$work/companies"
  done
  touch "$work/workspaces" "$work/companies"
  jq -n --slurpfile w "$work/workspaces" --slurpfile c "$work/companies" --argjson revoked "$(crl_serials "$CRL" | wc -l)" \
    '{workspaces: $w, companies: ($c | map({key: .id, value: .}) | from_entries), revoked: $revoked}' >"$APP/workspaces.json.new"
  mv "$APP/workspaces.json.new" "$APP/workspaces.json"
  chown 1000:1000 "$APP/workspaces.json"
  rm -rf "$work"
}

# workspace_create <name> <file holding the other companies' cards as a JSON list>: starts a
# workspace shared with those companies, and prints the invitation to send them.
workspace_create() {
  local name="$1" cards="$2" count i id ids work channel dir now
  [ -n "$name" ] && [ "${#name}" -le 40 ] || fail "A workspace needs a name of at most 40 characters."
  count="$(jq 'if type == "array" then length else -1 end' "$cards")"
  [ "$count" -ge 1 ] && [ "$count" -le 7 ] || fail "A shared workspace needs the card of at least one other company, and of seven at most."

  work="$(mktemp -d)"
  own_card >"$work/own.json"
  ids=("$(keep_card "$work/own.json")")
  for ((i = 0; i < count; i++)); do
    jq ".[$i]" "$cards" >"$work/card.json"
    id="$(keep_card "$work/card.json")"
    [ "$id" != "$COMPANY_ID" ] || fail "One of those cards is this company's own. Give the other companies' cards."
    [[ " ${ids[*]} " != *" $id "* ]] || fail "The card of $id was given twice."
    ids+=("$id")
  done
  # The same order at every company, so that each builds the same block from the same cards.
  mapfile -t ids < <(printf '%s\n' "${ids[@]}" | LC_ALL=C sort)

  # A channel's name is seen by every node that is on it and by no other, so it is random.
  channel="ws-$(head -c 5 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  dir="$WORKSPACES/$channel"
  mkdir -p "$dir"
  write_rules "$dir" "$COMPANIES" "${ids[@]}"
  make_block "$dir" "$channel"
  join_nodes "$channel" "$dir/genesis.block"

  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  jq -n --arg channel "$channel" --arg name "$name" --arg by "$COMPANY_ID" --arg at "$now" --argjson rules "$RULES_NEWEST" --args \
    '{channel: $channel, name: $name, members: $ARGS.positional, createdBy: $by, createdAt: $at, home: false, rules: $rules}' "${ids[@]}" >"$dir/workspace.json"
  for id in "${ids[@]}"; do cat "$COMPANIES/$id/card.json"; done >"$work/members"
  base64 -w0 "$dir/genesis.block" >"$work/block"
  jq -cn --arg channel "$channel" --arg name "$name" --arg by "$COMPANY_ID" --arg at "$now" --argjson rules "$RULES_NOW" \
    --slurpfile members "$work/members" --rawfile block "$work/block" \
    '{fabricChatInvitation: 1, channel: $channel, name: $name, createdBy: $by, createdAt: $at, rules: $rules, members: $members, block: $block}' >"$dir/invitation.json"
  rm -rf "$work"
  set_status "$channel" waiting '{}' >&2
  cat "$dir/invitation.json"
}

# check_invitation <invitation file> <empty folder> [reach]: refuses an invitation that is malformed,
# that is not for this company, or whose first block says anything but what its cards say. Leaves
# the block, the list of companies and a summary in the folder. With "reach" the summary also says
# whether this server can reach each of the other companies' nodes.
check_invitation() {
  local file="$1" work="$2" try="${3:-}" channel count i id ids=() known reached rules
  mkdir -p "$work/cards"
  jq -e 'type == "object" and .fabricChatInvitation == 1' "$file" >/dev/null 2>&1 || fail "That is not a Fabric Chat invitation."
  channel="$(jq -r '.channel // empty | tostring' "$file")"
  [[ "$channel" =~ ^ws-[0-9a-f]{10}$ ]] || fail "The invitation does not name its workspace properly."
  # A workspace runs one set of rules at a time, and this server can only join one whose rules it knows.
  rules=""
  if [ "$(jq -r '.rules.name // empty | tostring' "$file")" = "$CC_NAME" ]; then
    rules="$(rules_of_version "$(jq -r '.rules.version // empty | tostring' "$file")")"
  fi
  [ -n "$rules" ] ||
    fail "The invitation is for rules this server does not know. It runs rules $RULES_OLDEST to $RULES_NEWEST. The company that sent it runs a newer release: move this server to that release, then accept."
  count="$(jq '.members | if type == "array" then length else -1 end' "$file")"
  [ "$count" -ge 2 ] && [ "$count" -le 8 ] || fail "The invitation does not list its companies properly."
  for ((i = 0; i < count; i++)); do
    jq ".members[$i]" "$file" >"$work/card.json"
    id="$(lay_card "$work/card.json" "$work/cards")"
    [[ " ${ids[*]} " != *" $id "* ]] || fail "The invitation lists $id twice."
    ids+=("$id")
  done
  [[ " ${ids[*]} " == *" $COMPANY_ID "* ]] || fail "This invitation is not for $COMPANY_NAME: $COMPANY_ID is not among its companies."

  # It must describe this company exactly as it is. The name and the colour are only labels.
  own_card >"$work/own.json"
  # Nor does its list of revoked certificates count here: it grows, and this node hands each workspace the newest.
  [ "$(jq -cS 'del(.name, .color, .revoked)' "$work/own.json")" = "$(jq -cS 'del(.name, .color, .revoked)' "$work/cards/$COMPANY_ID/card.json")" ] ||
    fail "The invitation describes $COMPANY_NAME wrongly: the certificate or the addresses in it are not this server's. Send the other company this company's card again."

  jq -j '.block // empty | tostring' "$file" | base64 -d >"$work/genesis.block" 2>/dev/null || fail "The invitation's first block cannot be read."
  [ "$(block_channel "$work/genesis.block" 2>/dev/null || true)" = "$channel" ] || fail "The invitation's first block is for another workspace than the invitation names."

  # Work out what the workspace's rules should say for these cards, and compare.
  mapfile -t ids < <(printf '%s\n' "${ids[@]}" | LC_ALL=C sort)
  local expected given
  if [ -n "$(jq -r '.config // empty | tostring' "$file")" ]; then
    # A workspace that has gained or lost a company since it was made. What counts is its rules
    # as they stand now: exactly these companies, each with one vote, and no others.
    jq -j '.config' "$file" | base64 -d >"$work/config_block.pb" 2>/dev/null || fail "The invitation's copy of the workspace's rules cannot be read."
    [ "$(block_channel "$work/config_block.pb" 2>/dev/null || true)" = "$channel" ] || fail "The invitation's copy of the rules is for another workspace than the invitation names."
    configtxlator proto_decode --type common.Block --input "$work/config_block.pb" 2>/dev/null | jq '.data.data[0].payload.data.config' >"$work/config.json"
    expected_rules "$work" "$work/cards" "$channel" "${ids[@]}"
    expected="$(config_shape "$work/expected.json" 2>/dev/null || true)"
    given="$(config_shape "$work/config.json" 2>/dev/null || true)"
    [ "${#expected}" -gt 1000 ] && [ "$expected" = "$given" ] ||
      fail "The workspace's rules do not say what the invitation's cards say, so it is not safe to join. Ask the company that sent it for a new invitation."
  else
    mkdir -p "$work/expected"
    write_rules "$work/expected" "$work/cards" "${ids[@]}"
    make_block "$work/expected" "$channel"
    expected="$(config_of "$work/expected/genesis.block" 2>/dev/null || true)"
    given="$(config_of "$work/genesis.block" 2>/dev/null || true)"
    # An unreadable block must never pass for a matching one.
    [ "${#expected}" -gt 1000 ] && [ "$expected" = "$given" ] ||
      fail "The workspace's first block does not say what the invitation's cards say, so it is not safe to join. Ask the company that sent it for a new invitation."
  fi

  printf '%s\n' "${ids[@]}" >"$work/ids"
  for id in "${ids[@]}"; do
    known=new
    if [ -f "$COMPANIES/$id/ca-cert.pem" ]; then
      known=same
      cmp -s "$COMPANIES/$id/ca-cert.pem" "$work/cards/$id/ca-cert.pem" || known=different
    fi
    reached=null
    if [ "$try" = reach ] && [ "$id" != "$COMPANY_ID" ]; then
      reached="$(reach "$work/cards" "$id")"
    fi
    jq -c --arg print "$(fingerprint "$work/cards/$id/ca-cert.pem")" --arg known "$known" --arg me "$COMPANY_ID" --argjson reach "$reached" \
      '{id, name, color: (.color // "#4b6bfb"), peer, orderer, fingerprint: $print, known: $known, self: (.id == $me), reach: $reach}' "$work/cards/$id/card.json"
  done >"$work/members"
  jq -n --arg channel "$channel" --arg name "$(jq -r '.name // empty | tostring' "$file" | head -c 40)" \
    --arg by "$(jq -r '.createdBy // empty | tostring' "$file")" --arg at "$(jq -r '.createdAt // empty | tostring' "$file")" \
    --argjson joined "$([ -f "$WORKSPACES/$channel/workspace.json" ] && [ "$(jq -r '.status' "$WORKSPACES/$channel/status.json" 2>/dev/null || true)" != "left" ] && echo true || echo false)" \
    --slurpfile members "$work/members" --argjson rules "$rules" \
    '{channel: $channel, name: $name, createdBy: $by, createdAt: $at, joined: $joined, rules: $rules, members: $members}' >"$work/summary.json"
}

# workspace_accept <invitation file>: checks an invitation and, if it holds, joins this company's
# orderer and peer to the workspace. Prints the summary.
workspace_accept() {
  local file="$1" work channel dir id ids name
  work="$(mktemp -d)"
  check_invitation "$file" "$work"
  channel="$(jq -r '.channel' "$work/summary.json")"
  dir="$WORKSPACES/$channel"
  # A company that left a workspace and is taken back joins it again like any other newcomer.
  if [ ! -f "$dir/workspace.json" ] || [ "$(jq -r '.status' "$dir/status.json" 2>/dev/null || true)" = "left" ]; then
    mapfile -t ids <"$work/ids"
    for id in "${ids[@]}"; do keep_card "$work/cards/$id/card.json" >/dev/null; done
    mkdir -p "$dir"
    cp "$work/genesis.block" "$dir/genesis.block"
    if [ -f "$work/config_block.pb" ]; then
      cp "$work/config_block.pb" "$dir/rules.block"
      join_nodes "$channel" "$dir/genesis.block" "$dir/rules.block"
    else
      join_nodes "$channel" "$dir/genesis.block"
    fi
    name="$(jq -r '.name' "$work/summary.json")"
    [ -n "$name" ] || name="Shared workspace"
    jq -c . "$file" >"$dir/invitation.json"
    jq -n --arg channel "$channel" --arg name "$name" --arg by "$(jq -r '.createdBy' "$work/summary.json")" \
      --arg at "$(jq -r '.createdAt' "$work/summary.json")" --argjson rules "$(jq '.rules' "$work/summary.json")" \
      --argjson late "$([ -f "$work/config_block.pb" ] && echo true || echo false)" --args \
      '{channel: $channel, name: $name, members: $ARGS.positional, createdBy: $by, createdAt: $at, home: false, rules: $rules, late: $late}' "${ids[@]}" >"$dir/workspace.json"
    set_status "$channel" waiting '{}' >&2
  fi
  jq -c '.joined = true' "$work/summary.json"
  rm -rf "$work"
}

# Whether this company's orderer knows who leads a workspace. It does once more than half of the
# workspace's orderers have joined and can reach each other.
leader_known() {
  local metrics
  metrics="$(curl -s --max-time 3 "http://$ORDERER_HOST:9443/metrics" || true)"
  grep -Eq "^consensus_etcdraft_(is_leader\{channel=\"$1\"\} 1|leader_changes\{channel=\"$1\"\} [1-9])" <<<"$metrics"
}

# approvals_for <channel> <rules number> <sequence>: which companies have approved those rules as
# the workspace's next ones, as JSON: {"aster.example": true, "dune.example": false}.
approvals_for() {
  peer lifecycle chaincode checkcommitreadiness -C "$1" -n "$CC_NAME" -v "$(rules_version "$2")" --sequence "$3" --output json 2>/dev/null | jq -c '.approvals // {}' || echo '{}'
}

# approve_rules <channel> <rules number> <sequence>: this company's own approval of those rules.
approve_rules() {
  peer lifecycle chaincode approveformyorg "${ORDERER[@]}" -C "$1" -n "$CC_NAME" -v "$(rules_version "$2")" --sequence "$3" \
    --package-id "$(cat "$(rules_id_file "$2")")" --waitForEventTimeout 20s >/dev/null 2>&1 || true
}

# commit_rules <channel> <rules number> <sequence> <approvals as JSON>: puts those rules in force.
# The peers of the companies that approved endorse it. Each checks its own company's approval first.
commit_rules() {
  local id targets=()
  for id in $(jq -r 'to_entries[] | select(.value == true) | .key' <<<"$4"); do
    [ -f "$COMPANIES/$id/card.json" ] || continue
    targets+=(--peerAddresses "$(jq -r '.peer' "$COMPANIES/$id/card.json")" --tlsRootCertFiles "$COMPANIES/$id/ca-cert.pem")
  done
  peer lifecycle chaincode commit "${ORDERER[@]}" -C "$1" -n "$CC_NAME" -v "$(rules_version "$2")" --sequence "$3" "${targets[@]}" --waitForEventTimeout 20s >/dev/null 2>&1 || true
}

# workspace_settle <channel>: takes a shared workspace one step nearer to where it should be.
#
# Rules come into force like this: every company approves them for itself, and then any one of
# them commits. Each company's node does its part as soon as it can, so nobody has to click twice
# or wait for anybody in particular.
#
#   A new workspace   runs the rules it was started with once more than half of its companies have
#                     approved them.
#   Newer rules       a workspace moves to the newest rules this release knows once every company
#                     on it has approved them, which each does as soon as it runs a release that
#                     knows them. Until the last one does, the workspace carries on under the
#                     rules it has, and every company can still take part.
workspace_settle() {
  local channel="$1" dir="$WORKSPACES/$1" ids id count approvals committed sequence running wanted mine all move
  [ -f "$dir/workspace.json" ] || return 0
  [ "$(jq -r '.home' "$dir/workspace.json")" != "true" ] || return 0
  # A workspace this company has left stays left. Its peer still holds the copy it had and would
  # answer from it as if nothing had happened, so nothing below may be asked of it.
  [ "$(jq -r '.status' "$dir/status.json" 2>/dev/null || true)" != "left" ] || return 0
  # Nothing is left to do for a workspace that is ready and runs the newest rules this release knows.
  if [ "$(jq -r '.status' "$dir/status.json" 2>/dev/null || true)" = "ready" ] &&
    [ "$(jq -r '.rules // 0' "$dir/status.json" 2>/dev/null || true)" = "$RULES_NEWEST" ]; then
    return 0
  fi
  # A company that joined late, or came back after leaving, was handed the rules as they stood
  # then. Until its peer has read at least that far, what it holds is older than the workspace.
  if [ -f "$dir/rules.block" ] && [ "$(jq -r '.status' "$dir/status.json" 2>/dev/null || true)" != "ready" ]; then
    [ "$(peer_height "$channel")" -gt "$(block_number "$dir/rules.block")" ] || return 0
  fi
  mapfile -t ids < <(jq -r '.members[]' "$dir/workspace.json")
  committed="$(committed_rules "$channel")"
  sequence="$(jq -r '.sequence // 0' <<<"$committed" 2>/dev/null || echo 0)"

  if [ "$sequence" = 0 ]; then
    # A company that joined a workspace long after it was made sees no rules until its peer has
    # read that far. They are in force already, and it has only to wait.
    [ "$(jq -r '.late // false' "$dir/workspace.json")" != "true" ] || return 0
    # No rules are in force yet. Nothing can be ordered until enough of the workspace's orderers have joined.
    leader_known "$channel" || return 0
    wanted="$(jq -r '.rules // 1' "$dir/workspace.json")"
    approvals="$(approvals_for "$channel" "$wanted" 1)"
    if [ "$(jq -r --arg id "$COMPANY_ID" '.[$id] // false' <<<"$approvals")" != "true" ]; then
      approve_rules "$channel" "$wanted" 1
      approvals="$(approvals_for "$channel" "$wanted" 1)"
    fi
    set_status "$channel" agreeing "$approvals"
    count="$(jq '[.[] | select(. == true)] | length' <<<"$approvals")"
    if [ "$(jq -r --arg id "$COMPANY_ID" '.[$id] // false' <<<"$approvals")" = "true" ] && [ $((count * 2)) -gt "${#ids[@]}" ]; then
      commit_rules "$channel" "$wanted" 1 "$approvals"
    fi
    return 0
  fi

  running="$(rules_of_version "$(jq -r '.version // empty' <<<"$committed")")"
  # Rules this release does not know. Only a newer release can take part.
  [ -n "$running" ] || return 0
  if [ "$(jq -r --arg id "$COMPANY_ID" '.approvals[$id] // false' <<<"$committed")" != "true" ]; then
    # The rules are in force, and this company has not approved them for itself: it joined after
    # they were set. Until it has, its own peer will not run them, and so cannot endorse anything.
    # The workspace would then lean on the other companies' peers alone.
    set_status "$channel" agreeing "$(jq -c '.approvals // {}' <<<"$committed")"
    approve_rules "$channel" "$running" "$sequence"
    return 0
  fi
  if [ "$(jq -r '.status' "$dir/status.json" 2>/dev/null || true)" != "ready" ] || [ "$(jq -r '.rules // 0' "$dir/status.json" 2>/dev/null || true)" != "$running" ]; then
    # Ask for the directory once, so the peer connects to its chaincode now rather than on the first
    # message. Only when it answers is the workspace ready for people.
    peer chaincode query -C "$channel" -n "$CC_NAME" -c '{"Args":["Directory"]}' >/dev/null 2>&1 || return 0
  fi
  if [ "$running" -ge "$RULES_NEWEST" ]; then
    set_status "$channel" ready '{}' "$running"
    return 0
  fi

  # The workspace runs older rules than this release's newest. Say that this company is ready for
  # the newest, and put them in force once every company on the workspace has said the same.
  approvals="$(approvals_for "$channel" "$RULES_NEWEST" "$((sequence + 1))")"
  mine="$(jq -r --arg id "$COMPANY_ID" '.[$id] // false' <<<"$approvals")"
  if [ "$mine" != "true" ]; then
    approve_rules "$channel" "$RULES_NEWEST" "$((sequence + 1))"
    approvals="$(approvals_for "$channel" "$RULES_NEWEST" "$((sequence + 1))")"
    mine="$(jq -r --arg id "$COMPANY_ID" '.[$id] // false' <<<"$approvals")"
  fi
  move="$(jq -cn --argjson to "$RULES_NEWEST" --argjson approvals "$approvals" '{to: $to, approvals: $approvals}')"
  set_status "$channel" ready '{}' "$running" "$move"
  all=true
  for id in "${ids[@]}"; do
    [ "$(jq -r --arg id "$id" '.[$id] // false' <<<"$approvals")" = "true" ] || all=false
  done
  if [ "$all" = true ] && [ "$mine" = "true" ]; then
    commit_rules "$channel" "$RULES_NEWEST" "$((sequence + 1))" "$approvals"
  fi
}

# ------------------------------------------------------------------ changing a workspace's own rules
#
# Who is on a workspace, who orders it and which certificates count are written in the channel's
# own rules, which Fabric calls its configuration. They change by a request that says what to
# change and carries the signatures of those who agree. Fabric then checks, for each part touched,
# that the right companies signed.

# fetch_config <channel> <folder>: the workspace's rules as they stand, as JSON in <folder>/config.json,
# and the block that holds them in <folder>/config_block.pb.
fetch_config() {
  local channel="$1" work="$2"
  peer channel fetch config "$work/config_block.pb" -c "$channel" "${ORDERER[@]}" >/dev/null 2>&1 || return 1
  configtxlator proto_decode --type common.Block --input "$work/config_block.pb" 2>/dev/null | jq '.data.data[0].payload.data.config' >"$work/config.json"
  [ "$(jq -r '.channel_group | type' "$work/config.json" 2>/dev/null || true)" = "object" ]
}

# make_update <channel> <folder>: the request that turns <folder>/config.json into
# <folder>/modified.json, as <folder>/envelope.pb with no signature on it yet.
# Returns 2 when the two say the same, and 1 when the request could not be made.
make_update() {
  local channel="$1" work="$2"
  configtxlator proto_encode --type common.Config --input "$work/config.json" --output "$work/config.pb" 2>"$work/update.err" || return 1
  configtxlator proto_encode --type common.Config --input "$work/modified.json" --output "$work/modified.pb" 2>"$work/update.err" || return 1
  if ! configtxlator compute_update --channel_id "$channel" --original "$work/config.pb" --updated "$work/modified.pb" --output "$work/update.pb" 2>"$work/update.err"; then
    grep -qi 'no differences' "$work/update.err" && return 2
    return 1
  fi
  configtxlator proto_decode --type common.ConfigUpdate --input "$work/update.pb" 2>"$work/update.err" |
    jq --arg channel "$channel" '{payload: {header: {channel_header: {channel_id: $channel, type: 2}}, data: {config_update: .}}}' >"$work/envelope.json" || return 1
  configtxlator proto_encode --type common.Envelope --input "$work/envelope.json" --output "$work/envelope.pb" 2>"$work/update.err" || return 1
}

# ------------------------------------------------------------------ certificates this company has revoked
#
# When a person is removed, the company's certificate authority revokes their certificate. That
# alone changes nothing on a ledger: the other companies' nodes, and this company's own, go by
# what the workspace's rules say. So the list of revoked certificates is written into each
# workspace's rules, in this company's own entry, which it may change by itself.

CRL="$NODE/crl.pem"

# The serial numbers a list of revoked certificates names, one on a line, in order.
crl_serials() {
  [ -f "$1" ] || return 0
  openssl crl -in "$1" -noout -text 2>/dev/null | sed -n 's/^ *Serial Number: *//p' | sort
}

# What tells one such list from another: the certificates it names, not the day it was written.
crl_mark() {
  crl_serials "$CRL" | sha256sum | cut -c1-16
}

# refresh_crl: asks this company's certificate authority which certificates it has revoked, and
# keeps the answer if it names other certificates than the list kept so far.
refresh_crl() {
  local work
  work="$(mktemp -d)"
  cp -r "$NODE/registrar/msp" "$work/msp"
  if ! FABRIC_CA_CLIENT_HOME="$work" fabric-ca-client gencrl -u "https://$CA_URL" --tls.certfiles "$NODE/ca-cert.pem" -M "$work/msp" >"$work/said" 2>&1 || [ ! -s "$work/msp/crls/crl.pem" ]; then
    tail -2 "$work/said" >&2
    rm -rf "$work"
    return 1
  fi
  # Only a list this company's own authority signed is ever handed on.
  if ! openssl crl -in "$work/msp/crls/crl.pem" -CAfile "$NODE/ca-cert.pem" -noout 2>&1 | grep -q 'verify OK'; then
    rm -rf "$work"
    echo "The list of revoked certificates is not signed by this company's certificate authority." >&2
    return 1
  fi
  if [ "$(crl_serials "$work/msp/crls/crl.pem")" != "$(crl_serials "$CRL")" ]; then
    cp "$work/msp/crls/crl.pem" "$CRL.new"
    mv "$CRL.new" "$CRL"
    # The card carries the list, so it is written afresh for the app to show.
    write_own_card
    echo "revoked certificates: $(crl_serials "$CRL" | wc -l) on the list" >&2
  fi
  rm -rf "$work"
}

# holds_crl <channel> <the list, in base64>: whether a workspace's rules hold exactly that list for
# this company. Looked at for up to twelve seconds, since a block takes a moment to be agreed on.
holds_crl() {
  local channel="$1" list="$2" work round
  work="$(mktemp -d)"
  for round in 1 2 3 4 5 6; do
    if fetch_config "$channel" "$work" &&
      [ "$(jq -r --arg id "$COMPANY_ID" '.channel_group.groups.Application.groups[$id].values.MSP.value.config.revocation_list[0] // empty' "$work/config.json" 2>/dev/null || true)" = "$list" ]; then
      rm -rf "$work"
      return 0
    fi
    sleep 2
  done
  rm -rf "$work"
  return 1
}

# apply_crl <channel>: writes the list into a workspace's rules, unless it is there already. From
# the block that holds it on, every node on the workspace refuses those certificates.
apply_crl() {
  local channel="$1" dir="$WORKSPACES/$1" work list made
  [ -f "$CRL" ] && [ -f "$dir/workspace.json" ] || return 0
  [ "$(jq -r '.status' "$dir/status.json" 2>/dev/null || true)" = "ready" ] || return 0
  [ "$(cat "$dir/crl.applied" 2>/dev/null || true)" != "$(crl_mark)" ] || return 0
  work="$(mktemp -d)"
  if ! fetch_config "$channel" "$work"; then
    rm -rf "$work"
    return 0
  fi
  list="$(base64 -w0 "$CRL")"
  jq --arg id "$COMPANY_ID" --arg crl "$list" '
    .channel_group.groups.Application.groups[$id].values.MSP.value.config.revocation_list = [$crl]
    | .channel_group.groups.Orderer.groups[$id].values.MSP.value.config.revocation_list = [$crl]' "$work/config.json" >"$work/modified.json"
  made=0
  make_update "$channel" "$work" || made=$?
  if [ "$made" = 1 ]; then
    tail -1 "$work/update.err" >&2
    rm -rf "$work"
    return 0
  fi
  if [ "$made" = 0 ] && ! peer channel update -f "$work/envelope.pb" -c "$channel" "${ORDERER[@]}" >"$work/said" 2>&1; then
    tail -2 "$work/said" >&2
    rm -rf "$work"
    return 0
  fi
  # An orderer takes a change before the workspace's orderers have agreed on it, and with too few
  # of them running they never do. The list counts once the workspace's rules hold it.
  if [ "$made" = 0 ] && ! holds_crl "$channel" "$list"; then
    echo "workspace $channel: its orderers have not agreed on the list of revoked certificates yet" >&2
    rm -rf "$work"
    return 0
  fi
  crl_mark >"$dir/crl.applied"
  rm -rf "$work"
  publish_state
  echo "workspace $channel: every node on it now refuses the certificates $COMPANY_NAME has revoked"
}

# revocations: brings the list up to date and hands it to every workspace. Prints, as JSON, how
# many certificates are on it and which workspaces hold it.
revocations() {
  local dir channel
  refresh_crl || fail "This company's certificate authority did not hand over its list of revoked certificates. See: ./chat logs ca"
  for dir in "$WORKSPACES"/*/; do
    [ -f "$dir/workspace.json" ] || continue
    apply_crl "$(basename "$dir")" >&2
  done
  revocations_view
}

revocations_view() {
  local dir channel mark work
  mark="$(crl_mark)"
  work="$(mktemp -d)"
  : >"$work/list"
  for dir in "$WORKSPACES"/*/; do
    [ -f "$dir/workspace.json" ] || continue
    channel="$(basename "$dir")"
    jq -cn --arg channel "$channel" --argjson held "$([ -f "$CRL" ] && [ "$(cat "$dir/crl.applied" 2>/dev/null || true)" = "$mark" ] && echo true || echo false)" '{key: $channel, value: $held}' >>"$work/list"
  done
  jq -cn --argjson revoked "$(crl_serials "$CRL" | wc -l)" --slurpfile list "$work/list" '{revoked: $revoked, workspaces: ($list | from_entries)}'
  rm -rf "$work"
}

# ------------------------------------------------------------------ one company more, or one fewer
#
# The companies on a workspace are named in its rules, so adding or removing one is a change to
# those rules. Fabric takes such a change when more than half of the companies' administrators
# have signed it. One company proposes: its node writes the change down and signs it. The others
# see the proposal on the workspace's own ledger, and each that agrees has its node check that the
# change does what the proposal says, and sign. The node whose signature makes it more than half
# hands the change to the orderers.

# The companies a workspace's rules name, one on a line, in a fixed order.
members_in() {
  jq -r '.channel_group.groups.Application.groups | keys[]' "$1" | LC_ALL=C sort
}

# What a workspace's rules say, in a form that can be compared: without the counters Fabric keeps
# of how often each part has changed, without each company's list of revoked certificates, which
# is its own business, and with the orderers in a fixed order.
config_shape() {
  jq -cS '.channel_group
    | walk(if type == "object" then del(.version) | del(.revocation_list) else . end)
    | .groups.Orderer.values.ConsensusType.value.metadata.consenters |= sort_by(.host, .port)' "$1"
}

# expected_rules <folder> <cards folder> <channel> <company ID>...: what a workspace's rules would
# say for exactly those companies, each with one vote, as <folder>/expected.json.
expected_rules() {
  local work="$1" root="$2" channel="$3"
  shift 3
  mkdir -p "$work/expected"
  write_rules "$work/expected" "$root" "$@"
  make_block "$work/expected" "$channel"
  configtxlator proto_decode --type common.Block --input "$work/expected/genesis.block" | jq '.data.data[0].payload.data.config' >"$work/expected.json"
}

# change_for <channel> <folder> <add|remove> <company ID>: writes into the folder the workspace's
# rules as they stand (config.json), as they would be with that company added or removed
# (modified.json), and who is on it now (members). The company's card must be known already.
change_for() {
  local channel="$1" work="$2" kind="$3" id="$4" now=() ids=() other endpoint host port
  fetch_config "$channel" "$work" || fail "The workspace's rules could not be read from its orderers just now. Try again in a moment."
  mapfile -t now < <(members_in "$work/config.json")
  printf '%s\n' "${now[@]}" >"$work/members"
  endpoint="$(jq -r '.cluster // empty' "$COMPANIES/$id/card.json" 2>/dev/null || true)"
  [ -n "$endpoint" ] || fail "This server does not hold the card of $id."
  host="${endpoint%:*}"
  port="${endpoint##*:}"
  case "$kind" in
    add)
      [[ " ${now[*]} " != *" $id "* ]] || fail "$id is on this workspace already."
      [ "${#now[@]}" -lt 8 ] || fail "A workspace holds eight companies at most."
      for other in "${now[@]}"; do
        [ -f "$COMPANIES/$other/card.json" ] || fail "This server does not hold the card of $other yet, which is on the workspace. Try again in a minute."
      done
      mapfile -t ids < <(printf '%s\n' "${now[@]}" "$id" | LC_ALL=C sort)
      expected_rules "$work" "$COMPANIES" "$channel" "${ids[@]}"
      jq --arg id "$id" --arg host "$host" --argjson port "$port" --slurpfile e "$work/expected.json" '
        .channel_group.groups.Application.groups[$id] = $e[0].channel_group.groups.Application.groups[$id]
        | .channel_group.groups.Orderer.groups[$id] = $e[0].channel_group.groups.Orderer.groups[$id]
        | .channel_group.groups.Orderer.values.ConsensusType.value.metadata.consenters +=
            [$e[0].channel_group.groups.Orderer.values.ConsensusType.value.metadata.consenters[] | select(.host == $host and .port == $port)]' \
        "$work/config.json" >"$work/modified.json"
      ;;
    remove)
      [[ " ${now[*]} " == *" $id "* ]] || fail "$id is not on this workspace."
      [ "${#now[@]}" -gt 1 ] || fail "A workspace cannot lose its last company."
      jq --arg id "$id" --arg host "$host" --argjson port "$port" '
        del(.channel_group.groups.Application.groups[$id])
        | del(.channel_group.groups.Orderer.groups[$id])
        | .channel_group.groups.Orderer.values.ConsensusType.value.metadata.consenters |= map(select((.host == $host and .port == $port) | not))' \
        "$work/config.json" >"$work/modified.json"
      ;;
    *)
      fail "A proposal adds a company or removes one."
      ;;
  esac
}

# The companies whose administrators have signed a request, one on a line.
signers_of() {
  configtxlator proto_decode --type common.Envelope --input "$1" 2>/dev/null |
    jq -r '.payload.data.signatures[]?.signature_header.creator.mspid' | LC_ALL=C sort -u
}

# finish_request <channel> <folder>: hands a signed request to the orderers once more than half of
# the workspace's companies have signed it. Leaves "true" or "false" in <folder>/submitted.
finish_request() {
  local channel="$1" work="$2" count total
  count="$(signers_of "$work/envelope.pb" | wc -l)"
  total="$(wc -l <"$work/members")"
  echo false >"$work/submitted"
  if [ $((count * 2)) -gt "$total" ]; then
    if ! peer channel update -f "$work/envelope.pb" -c "$channel" "${ORDERER[@]}" >"$work/said" 2>&1; then
      tail -2 "$work/said" >&2
      fail "The workspace's orderers did not take the change. If its rules changed since this was proposed, withdraw the proposal and make it again."
    fi
    echo true >"$work/submitted"
  fi
}

# Prints what became of a request, as JSON, with the request itself and who has signed it.
request_view() {
  local work="$1" kind="$2" id="$3" card="$4"
  signers_of "$work/envelope.pb" | jq -R . | jq -cs . >"$work/signed"
  base64 -w0 "$work/envelope.pb" >"$work/update"
  jq -cn --arg kind "$kind" --arg id "$id" --arg name "$(jq -r '.name' "$COMPANIES/$id/card.json")" --arg card "$card" \
    --rawfile update "$work/update" --slurpfile signed "$work/signed" --argjson total "$(wc -l <"$work/members")" --argjson submitted "$(cat "$work/submitted")" \
    '{kind: $kind, company: $id, name: $name, card: $card, update: $update, signed: $signed[0], needed: (($total / 2 | floor) + 1), submitted: $submitted}'
}

shared_workspace() {
  [[ "$1" =~ ^ws-[0-9a-f]{10}$ ]] && [ -f "$WORKSPACES/$1/workspace.json" ] || fail "This server is not on that workspace."
  [ "$(jq -r '.status' "$WORKSPACES/$1/status.json" 2>/dev/null || true)" = "ready" ] || fail "That workspace is not ready yet."
}

# company_propose <channel> <add|remove> <card file, or company ID to remove>: writes down the
# change that adds or removes a company, and signs it for this company.
company_propose() {
  local channel="$1" kind="$2" given="$3" work id card="" made=0
  shared_workspace "$channel"
  work="$(mktemp -d)"
  if [ "$kind" = add ]; then
    id="$(keep_card "$given")"
    [ "$id" != "$COMPANY_ID" ] || fail "That card is this company's own."
    card="$(jq -c . "$COMPANIES/$id/card.json")"
  else
    id="$given"
  fi
  change_for "$channel" "$work" "$kind" "$id"
  make_update "$channel" "$work" || made=$?
  [ "$made" = 0 ] || fail "The change could not be written down as a request to the workspace."
  peer channel signconfigtx -f "$work/envelope.pb" >"$work/said" 2>&1 || fail "This company's administrator could not sign the request."
  finish_request "$channel" "$work"
  request_view "$work" "$kind" "$id" "$card"
  rm -rf "$work"
}

# company_sign <channel> <proposal file>: checks that the request a proposal carries does exactly
# what the proposal says, then signs it for this company.
company_sign() {
  local channel="$1" file="$2" work kind id card made=0 own given
  shared_workspace "$channel"
  work="$(mktemp -d)"
  kind="$(jq -r '.kind // empty | tostring' "$file")"
  id="$(jq -r '.company // empty | tostring' "$file")"
  card="$(jq -r '.card // empty | tostring' "$file")"
  [[ "$id" =~ $HOST_RE ]] || fail "The proposal does not name a company."
  if [ "$kind" = add ]; then
    printf '%s' "$card" >"$work/card.json"
    [ "$(keep_card "$work/card.json")" = "$id" ] || fail "The card in the proposal is not that of the company it names."
    card="$(jq -c . "$COMPANIES/$id/card.json")"
  fi
  # Work out here what the request should be, and compare it with the one the proposal carries.
  change_for "$channel" "$work" "$kind" "$id"
  make_update "$channel" "$work" || made=$?
  [ "$made" = 0 ] || fail "The change could not be written down as a request to the workspace."
  own="$(configtxlator proto_decode --type common.Envelope --input "$work/envelope.pb" | jq -cS '.payload.data.config_update')"
  jq -r '.update // empty | tostring' "$file" | base64 -d >"$work/envelope.pb" 2>/dev/null || fail "The request in the proposal cannot be read."
  given="$(configtxlator proto_decode --type common.Envelope --input "$work/envelope.pb" 2>/dev/null | jq -cS '.payload.data.config_update' || true)"
  [ "${#own}" -gt 200 ] && [ "$own" = "$given" ] ||
    fail "The request in this proposal is not what the proposal says, or the workspace's rules have changed since it was made. It was not signed. Have it withdrawn and proposed again."
  if ! signers_of "$work/envelope.pb" | grep -qxF "$COMPANY_ID"; then
    peer channel signconfigtx -f "$work/envelope.pb" >"$work/said" 2>&1 || fail "This company's administrator could not sign the request."
  fi
  finish_request "$channel" "$work"
  request_view "$work" "$kind" "$id" "$card"
  rm -rf "$work"
}

# workspace_invitation <channel>: the invitation that lets a company join this workspace now.
# For a workspace with the companies it started with, that is the invitation it was made with.
# For one that has gained or lost a company since, it carries the workspace's rules as they stand,
# which are what a company that joins now must check.
workspace_invitation() {
  local channel="$1" dir="$WORKSPACES/$1" work ids=() id running sequence
  [[ "$channel" =~ ^ws-[0-9a-f]{10}$ ]] && [ -f "$dir/workspace.json" ] || fail "This server holds no invitation for that workspace."
  work="$(mktemp -d)"
  if ! fetch_config "$channel" "$work"; then
    # The orderers cannot be asked just now. The invitation the workspace was made with still holds
    # if nobody has joined or left since.
    rm -rf "$work"
    [ -f "$dir/invitation.json" ] || fail "The workspace's rules could not be read from its orderers just now."
    cat "$dir/invitation.json"
    return 0
  fi
  mapfile -t ids < <(members_in "$work/config.json")
  if [ -f "$dir/invitation.json" ] && [ "$(printf '%s\n' "${ids[@]}")" = "$(jq -r '.members[].id' "$dir/invitation.json" | LC_ALL=C sort)" ]; then
    cat "$dir/invitation.json"
    rm -rf "$work"
    return 0
  fi
  for id in "${ids[@]}"; do
    [ -f "$COMPANIES/$id/card.json" ] || fail "This server does not hold the card of $id yet. Try again in a minute."
    cat "$COMPANIES/$id/card.json"
  done >"$work/cards"
  base64 -w0 "$dir/genesis.block" >"$work/block"
  base64 -w0 "$work/config_block.pb" >"$work/config"
  running="$(committed_rules "$channel")"
  sequence="$(jq -r '.sequence // 1' <<<"$running")"
  jq -cn --arg channel "$channel" --arg name "$(jq -r '.name' "$dir/workspace.json")" --arg by "$(jq -r '.createdBy' "$dir/workspace.json")" \
    --arg at "$(jq -r '.createdAt' "$dir/workspace.json")" --arg cc "$CC_NAME" --arg version "$(jq -r '.version // "1.0"' <<<"$running")" --argjson sequence "$sequence" \
    --slurpfile members "$work/cards" --rawfile block "$work/block" --rawfile config "$work/config" \
    '{fabricChatInvitation: 1, channel: $channel, name: $name, createdBy: $by, createdAt: $at, rules: {name: $cc, version: $version, sequence: $sequence}, members: $members, block: $block, config: $config}'
  rm -rf "$work"
}

# learn_card <channel> <company ID> <config.json>: a company that was added by a proposal this
# server did not sign is known here only from the workspace's rules. Its card is in the proposal
# that added it. It is kept only if its root certificate is the one the rules name for that company.
learn_card() {
  local channel="$1" id="$2" config="$3" work
  work="$(mktemp -d)"
  peer chaincode query -C "$channel" -n "$CC_NAME" -c '{"Args":["Proposals"]}' 2>/dev/null |
    jq -r --arg id "$id" '[.[] | select(.kind == "add" and .company == $id)] | last | .card // empty' >"$work/card.json" 2>/dev/null || true
  if [ -s "$work/card.json" ] &&
    [ "$(jq -r --arg id "$id" '.channel_group.groups.Application.groups[$id].values.MSP.value.config.root_certs[0] // empty' "$config" | base64 -d 2>/dev/null | openssl x509 -outform DER 2>/dev/null | sha256sum)" = \
      "$(jq -j '.ca // empty' "$work/card.json" | openssl x509 -outform DER 2>/dev/null | sha256sum)" ]; then
    (keep_card "$work/card.json" >/dev/null) || true
  fi
  rm -rf "$work"
}

# workspace_left <channel>: this company is no longer on a workspace. Its orderer lets go of it.
# Its peer keeps the copy it had, which nothing reads any more.
workspace_left() {
  local channel="$1" dir="$WORKSPACES/$1"
  [ "$(jq -r '.status' "$dir/status.json" 2>/dev/null || true)" != "left" ] || return 0
  osnadmin channel remove --channelID "$channel" "${ORDERER_ADMIN[@]}" >/dev/null 2>&1 || true
  jq -c --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '. + {leftAt: $at}' "$dir/workspace.json" >"$dir/workspace.json.new"
  mv "$dir/workspace.json.new" "$dir/workspace.json"
  rm -f "$dir/shut"
  set_status "$channel" left '{}'
}

# workspace_members <channel>: reads who is on a shared workspace from its rules, and notes a change:
# a company that was added, one that was removed, or this company itself having left.
#
# The other companies' orderers are asked as well as this company's own, and the newest answer
# counts. A node that is voted off a workspace is not told: its own orderer simply stops hearing,
# and goes on holding the rules as they were. The orderers of the companies that remain have the
# new rules, and under those they turn this company away. Three rounds of that, with none of them
# still listing this company, and it has left.
workspace_members() {
  local channel="$1" dir="$WORKSPACES/$1" work now=() id count target best="" newest=-1 sequence turned=0 listed=false
  [ -f "$dir/workspace.json" ] || return 0
  [ "$(jq -r '.home' "$dir/workspace.json")" != "true" ] || return 0
  [ "$(jq -r '.status' "$dir/status.json" 2>/dev/null || true)" = "ready" ] || return 0
  work="$(mktemp -d)"
  for id in $(jq -r '.members[]' "$dir/workspace.json"); do
    if [ "$id" = "$COMPANY_ID" ]; then
      target=("${ORDERER[@]}")
    else
      [ -f "$COMPANIES/$id/card.json" ] || continue
      target=(-o "$(jq -r '.orderer' "$COMPANIES/$id/card.json")" --tls --cafile "$COMPANIES/$id/ca-cert.pem")
    fi
    if timeout 15 peer channel fetch config "$work/$id.pb" -c "$channel" "${target[@]}" >"$work/said" 2>&1; then
      configtxlator proto_decode --type common.Block --input "$work/$id.pb" 2>/dev/null | jq '.data.data[0].payload.data.config' >"$work/$id.json" || continue
      sequence="$(jq -r '.sequence // -1' "$work/$id.json" 2>/dev/null || echo -1)"
      if [ "$id" != "$COMPANY_ID" ] && members_in "$work/$id.json" 2>/dev/null | grep -qxF "$COMPANY_ID"; then listed=true; fi
      if [ "$sequence" -gt "$newest" ]; then
        newest="$sequence"
        best="$work/$id.json"
      fi
    elif [ "$id" != "$COMPANY_ID" ] && grep -q 'FORBIDDEN' "$work/said"; then
      turned=$((turned + 1))
    fi
  done
  if [ "$turned" -gt 0 ] && [ "$listed" = false ]; then
    count=$(($(cat "$dir/shut" 2>/dev/null || echo 0) + 1))
    echo "$count" >"$dir/shut"
    if [ "$count" -ge 3 ]; then workspace_left "$channel"; fi
    rm -rf "$work"
    return 0
  fi
  rm -f "$dir/shut"
  if [ -z "$best" ]; then
    rm -rf "$work"
    return 0
  fi
  mapfile -t now < <(members_in "$best" 2>/dev/null || true)
  if [ "${#now[@]}" -eq 0 ]; then
    rm -rf "$work"
    return 0
  fi
  if [[ " ${now[*]} " != *" $COMPANY_ID "* ]]; then
    workspace_left "$channel"
    rm -rf "$work"
    return 0
  fi
  for id in "${now[@]}"; do
    [ -f "$COMPANIES/$id/card.json" ] || learn_card "$channel" "$id" "$best"
  done
  if [ "$(printf '%s\n' "${now[@]}")" != "$(jq -r '.members[]' "$dir/workspace.json" | LC_ALL=C sort)" ]; then
    jq -c '.members = $ARGS.positional' --args "${now[@]}" <"$dir/workspace.json" >"$dir/workspace.json.new"
    mv "$dir/workspace.json.new" "$dir/workspace.json"
    publish_state
    echo "workspace $channel: its companies are now ${now[*]}"
  fi
  rm -rf "$work"
}
