# oci-arm-hunter

Poll Oracle Cloud Always Free Ampere A1 capacity until instances are provisioned.

`hunt.sh` calls `oci compute instance launch` in a loop, rotating through availability domains (capacity is AD-specific), with backoff on `Out of capacity` / 500s / throttling. Auth, config, and quota errors exit immediately instead of spinning forever.

## Usage

```bash
cp config.env.template /opt/arm-hunter/config.env
# fill in OCI_REGION, COMPARTMENT_OCID, SUBNET_OCID, IMAGE_OCID
# AVAILABILITY_DOMAIN=auto rotates ADs; TARGET_COUNT=2 is the free-tier max (2 OCPU / 12 GB)
sudo cp arm-hunter.service /etc/systemd/system/
sudo systemctl enable --now arm-hunter
```

Logs: `/var/log/arm-hunter.log`, wins: `/opt/arm-hunter/wins.log`

## Notes

- No credentials in this repo. OCI API key lives in `~/.oci/` on the host, never committed.
- Interval is 90s between attempts with AD rotation; do not shorten it aggressively.
