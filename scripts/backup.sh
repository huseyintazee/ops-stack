#!/usr/bin/env bash
# =============================================================================
# Kalıcı verilerin yedeği: Uptime Kuma, Beszel, Portainer volume'ları → $DEPLOY_DIR/backups/<tarih>/
# Tutarlılık için ilgili konteynerler yedek süresince (birkaç saniye) duraklatılır.
#   bash scripts/backup.sh            (DEPLOY_DIR içinde ya da DEPLOY_DIR=/opt/ops-stack ile)
# Geri yükleme: README → "Yedekleme ve geri yükleme".
# =============================================================================
set -euo pipefail

DEPLOY_DIR="${DEPLOY_DIR:-$(pwd)}"
KEEP_BACKUPS="${KEEP_BACKUPS:-14}"
HELPER_IMAGE="${HELPER_IMAGE:-alpine:3.23}"
PROJECT=ops
# volume → onu kullanan servis
VOLUMES=("uptime-kuma:uptime-kuma" "beszel-data:beszel" "portainer-data:portainer")

stamp="$(date +%Y%m%d-%H%M%S)"
dest="$DEPLOY_DIR/backups/$stamp"
mkdir -p "$dest"

for pair in "${VOLUMES[@]}"; do
  vol="${PROJECT}_${pair%%:*}"
  svc="${pair##*:}"
  docker volume inspect "$vol" >/dev/null 2>&1 || { echo "• $vol yok, atlandı"; continue; }
  cid="$(docker ps -q --filter "label=com.docker.compose.project=$PROJECT" --filter "label=com.docker.compose.service=$svc")"
  [ -n "$cid" ] && docker pause "$cid" >/dev/null
  status=0
  docker run --rm --network none -v "$vol:/data:ro" -v "$dest:/backup" "$HELPER_IMAGE" \
    tar czf "/backup/${pair%%:*}.tar.gz" -C /data . || status=$?
  [ -n "$cid" ] && docker unpause "$cid" >/dev/null
  [ "$status" -eq 0 ] || { echo "::error::$vol yedeklenemedi"; exit 1; }
  echo "✔ $vol → $dest/${pair%%:*}.tar.gz"
done
chmod -R go-rwx "$dest"

# Eski yedekler: son $KEEP_BACKUPS klasör kalır
find "$DEPLOY_DIR/backups" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -r \
  | awk -v keep="$KEEP_BACKUPS" 'NR>keep' | while read -r old; do rm -rf "${DEPLOY_DIR:?}/backups/$old"; done
