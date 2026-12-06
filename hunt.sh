#!/bin/bash
# Oracle Cloud ARM (Ampere A1) Always Free capacity hunter
# Polls `oci compute instance launch` until TARGET_COUNT instances are provisioned.
# Designed to run under systemd; logs to /var/log/arm-hunter.log
set -u

CONF="/opt/arm-hunter/config.env"
LOG="/var/log/arm-hunter.log"
WINS="/opt/arm-hunter/wins.log"

log() { echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

[ -f "$CONF" ] || { log "FATAL: $CONF missing - run setup first"; exit 1; }
# shellcheck disable=SC1090
source "$CONF"

for v in OCI_REGION COMPARTMENT_OCID SUBNET_OCID IMAGE_OCID AVAILABILITY_DOMAIN TARGET_COUNT; do
  [ -n "${!v:-}" ] || { log "FATAL: $v not set in $CONF"; exit 1; }
done

export OCI_CLI_REGION="$OCI_REGION"
OCI="/opt/arm-hunter/venv/bin/oci"
[ -x "$OCI" ] || { log "FATAL: oci cli not found at $OCI"; exit 1; }

OCPUS="${OCPUS:-1}"
MEM_GB="${MEM_GB:-6}"

# Availability domain rotation: capacity is AD-specific, so cycle through all ADs.
# Set AVAILABILITY_DOMAIN=auto (or leave empty) in config.env to enable.
if [ -z "${AVAILABILITY_DOMAIN:-}" ] || [ "$AVAILABILITY_DOMAIN" = "auto" ]; then
  mapfile -t ADS < <($OCI iam availability-domain list --query 'data[].name' --output json 2>/dev/null | python3 -c "import json,sys; print('\n'.join(json.load(sys.stdin)))")
  [ "${#ADS[@]}" -gt 0 ] || { log "FATAL: could not list availability domains"; exit 1; }
  log "AD rotation enabled: ${ADS[*]}"
  pick_ad() { echo "${ADS[$(($1 % ${#ADS[@]}))]}"; }
else
  log "fixed AD: $AVAILABILITY_DOMAIN"
  pick_ad() { echo "$AVAILABILITY_DOMAIN"; }
fi

got=0
attempt=0
log "hunter started: target=${TARGET_COUNT}x ${OCPUS}OCPU/${MEM_GB}GB in $OCI_REGION"

while [ "$got" -lt "$TARGET_COUNT" ]; do
  attempt=$((attempt + 1))
  AD="$(pick_ad "$attempt")"
  name="arm-node-$((got + 1))-$(date +%m%d%H%M)"
  log "attempt #$attempt: launching $name in $AD ..."

  out=$($OCI compute instance launch \
    --availability-domain "$AD" \
    --compartment-id "$COMPARTMENT_OCID" \
    --shape "VM.Standard.A1.Flex" \
    --shape-config "{\"ocpus\":$OCPUS,\"memoryInGBs\":$MEM_GB}" \
    --subnet-id "$SUBNET_OCID" \
    --image-id "$IMAGE_OCID" \
    --assign-public-ip true \
    --display-name "$name" \
    --ssh-authorized-keys-file /root/.ssh/authorized_keys 2>&1)
  rc=$?

  if [ $rc -eq 0 ]; then
    ocid=$(echo "$out" | python3 -c "import json,sys; print(json.load(sys.stdin)['data']['id'])" 2>/dev/null || echo "unknown")
    got=$((got + 1))
    log "SUCCESS #$got/$TARGET_COUNT: $name -> $ocid"
    echo "$(date '+%F %T') $ocid $name" >> "$WINS"
  else
    # auth / config / quota errors are fatal - do not spin forever
    if echo "$out" | grep -qiE "NotAuthenticated|Unauthorized|InvalidParameter|does not exist|not found|LimitExceeded|QuotaExceeded"; then
      log "FATAL (auth/config/quota): $(echo "$out" | head -c 500)"
      exit 2
    fi
    # everything else (Out of capacity, 500s, throttling) -> back off and retry
    log "no capacity yet (rc=$rc). sleeping 90s"
    sleep 90
  fi
done

log "DONE: $got/$TARGET_COUNT ARM instances provisioned. See $WINS"
