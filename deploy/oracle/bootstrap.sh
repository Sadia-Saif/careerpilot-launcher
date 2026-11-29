#!/usr/bin/env bash
# CareerPilot AI - one-time server setup on an Oracle Always Free A1 VM (Ubuntu 24.04 ARM).
# Run as root by the "CareerPilot Oracle auto-launch" workflow. Safe to re-run.
#
# Inputs (files uploaded by the workflow):
#   /tmp/careerpilot-app.tgz   app source from the careerpilot-premium branch
#   /tmp/careerpilot.env       BASIC_AUTH_USER, BASIC_AUTH_PASSWORD, JOBOPS_PUBLIC_BASE_URL
#   /tmp/careerpilot.host      public hostname (e.g. 1-2-3-4.sslip.io)
#   /tmp/careerpilot.par       Object Storage pre-authenticated write URL for off-VM backups
#
# CareerPilot is based on JobOps (AGPL-3.0 + Commons Clause). The original LICENSE
# and attribution ship unchanged inside /opt/careerpilot. Personal, non-commercial use.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
APP=/opt/careerpilot
HOST=$(cat /tmp/careerpilot.host)
echo "$HOST" > /etc/careerpilot.host

log() { echo "[bootstrap $(date -u +%H:%M:%S)] $*"; }

# --- swap (the Docker build needs more than 6 GB at peak) ---
if ! swapon --show | grep -q /swapfile; then
  log "adding 4G swap"
  fallocate -l 4G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# --- packages (first boot: wait for cloud-init / unattended-upgrades to release apt) ---
log "waiting for first-boot tasks"
cloud-init status --wait >/dev/null 2>&1 || true
APT="apt-get -o DPkg::Lock::Timeout=1200 -q"
log "installing docker, caddy, sqlite3"
$APT update
$APT install -y docker.io docker-compose-v2 docker-buildx caddy sqlite3 curl jq netfilter-persistent iptables-persistent >/dev/null
systemctl enable --now docker

# --- host firewall: Oracle Ubuntu images reject everything except 22 by default ---
for p in 80 443; do
  iptables -C INPUT -p tcp -m state --state NEW --dport $p -j ACCEPT 2>/dev/null \
    || iptables -I INPUT 1 -p tcp -m state --state NEW --dport $p -j ACCEPT
done
netfilter-persistent save >/dev/null 2>&1 || true

# --- app source + config (data/ is never overwritten) ---
log "unpacking app"
mkdir -p "$APP/data"
tar -xzf /tmp/careerpilot-app.tgz -C "$APP"
install -m 600 /tmp/careerpilot.env "$APP/.env"
rm -f /tmp/careerpilot.env

# --- build + start (persistent data in $APP/data on the boot volume) ---
log "building and starting the app (this takes a while on 1 OCPU)"
cd "$APP"
docker compose -f compose.oracle.yml up -d --build
log "waiting for /health"
for i in $(seq 1 60); do
  curl -fsS http://127.0.0.1:3005/health >/dev/null 2>&1 && break
  sleep 10
done
curl -fsS http://127.0.0.1:3005/health >/dev/null

# --- HTTPS via Caddy + Let's Encrypt ---
log "configuring HTTPS for $HOST"
cat > /etc/caddy/Caddyfile <<EOF
$HOST {
	encode gzip
	reverse_proxy 127.0.0.1:3005
}
EOF
systemctl enable caddy >/dev/null 2>&1
systemctl restart caddy

# If Let's Encrypt can't issue for sslip.io (e.g. rate limit), fall back to nip.io.
https_ok() { for i in $(seq 1 18); do curl -fsS "https://$1/health" >/dev/null 2>&1 && return 0; sleep 10; done; return 1; }
if ! https_ok "$HOST"; then
  ALT="${HOST%.sslip.io}.nip.io"
  log "HTTPS for $HOST not ready; trying $ALT"
  sed -i "s/^$HOST {/$ALT {/" /etc/caddy/Caddyfile
  systemctl restart caddy
  if https_ok "$ALT"; then
    HOST="$ALT"; echo "$HOST" > /etc/careerpilot.host
    sed -i "s#^JOBOPS_PUBLIC_BASE_URL=.*#JOBOPS_PUBLIC_BASE_URL=https://$HOST#" "$APP/.env"
    (cd "$APP" && docker compose -f compose.oracle.yml up -d >/dev/null)
  else
    sed -i "s/^$ALT {/$HOST {/" /etc/caddy/Caddyfile; systemctl restart caddy
    log "WARNING: HTTPS certificate not issued yet"
  fi
fi

# --- nightly backups: 7 local copies + 1 per weekday in Object Storage ---
install -m 600 /tmp/careerpilot.par /etc/careerpilot-backup.par
rm -f /tmp/careerpilot.par
cat > /usr/local/bin/careerpilot-backup <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
APP=/opt/careerpilot; OUT=/var/backups/careerpilot; mkdir -p "$OUT"
TS=$(date -u +%Y%m%d-%H%M%S); WORK=$(mktemp -d)
sqlite3 "$APP/data/jobs.db" ".backup '$WORK/jobs.db'"
tar -czf "$OUT/careerpilot-$TS.tar.gz" -C "$APP" \
  --exclude='data/jobs.db' --exclude='data/jobs.db-wal' --exclude='data/jobs.db-shm' data \
  -C "$WORK" jobs.db
rm -rf "$WORK"
ls -1t "$OUT"/careerpilot-*.tar.gz | tail -n +8 | xargs -r rm -f
PAR=$(cat /etc/careerpilot-backup.par)
if [ -n "$PAR" ]; then
  curl -fsS -X PUT --upload-file "$OUT/careerpilot-$TS.tar.gz" "${PAR}careerpilot-$(date -u +%a).tar.gz" >/dev/null
fi
echo "backup ok: $OUT/careerpilot-$TS.tar.gz"
EOF
chmod 700 /usr/local/bin/careerpilot-backup
# 21:30 UTC = 02:30 Pakistan time
echo '30 21 * * * root /usr/local/bin/careerpilot-backup >> /var/log/careerpilot-backup.log 2>&1' > /etc/cron.d/careerpilot-backup

log "BOOTSTRAP_OK"
