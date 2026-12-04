#!/usr/bin/env sh
# =============================================================================
# Sunucudaki .env'i GitHub "production" ortamının secret / variable'larından üretir (stdout'a).
# Deploy workflow'u değerleri ortam değişkeni olarak verir; sunucuda elle .env tutulmaz.
#   sh scripts/write-env.sh > .env
# Değerler tek tırnakla yazılır → Compose'da `$` vb. yorumlanmaz. Tek tırnak içeren değer reddedilir.
# Sırlar (Portainer parolası, Telegram) .env'e değil, deploy.sh tarafından ayrı dosyalara yazılır.
# =============================================================================
set -eu

fail=0
err() { echo "::error::$1" >&2; fail=1; }
val() { eval "printf '%s' \"\${$1:-}\""; }

[ -n "${BASE_DOMAIN:-}" ] || err "Eksik variable: BASE_DOMAIN (GitHub → Settings → Environments → production)"
case "${BASE_DOMAIN:-}" in *[!A-Za-z0-9.-]*) err "BASE_DOMAIN yalnızca alan adı olmalı (örn. huseyintaze.com)";; esac
for k in HOMEPAGE_PORT UPTIME_KUMA_PORT BESZEL_PORT DOZZLE_PORT PORTAINER_PORT PORTAINER_ENDPOINT_ID DOCKER_GID RUN_UID RUN_GID; do
  case "$(val "$k")" in *[!0-9]*) err "$k sayı olmalı";; esac
done
[ "$fail" -eq 0 ] || exit 1

emit() { # emit KEY [varsayılan]
  v="$(val "$1")"
  [ -n "$v" ] || v="${2:-}"
  [ -n "$v" ] || return 0
  case "$v" in *"'"*) echo "::error::$1 tek tırnak (') içeremez" >&2; exit 1;; esac
  printf "%s='%s'\n" "$1" "$v"
}

echo "# Otomatik üretildi (deploy) — elle düzenlemeyin; değerler GitHub production ortamından gelir."
emit OPS_VERSION
emit BASE_DOMAIN
emit SERVER_LABEL homesvfresh
emit TZ Europe/Istanbul
emit HOMEPAGE_PORT 3190
emit UPTIME_KUMA_PORT 3191
emit BESZEL_PORT 3192
emit DOZZLE_PORT 3193
emit PORTAINER_PORT 3194
emit UPTIME_KUMA_STATUS_SLUG ops
emit PORTAINER_ENDPOINT_ID 3
emit BESZEL_AGENT_KEY
emit HOMEPAGE_BESZEL_USER
emit DOCKER_GID
emit RUN_UID
emit RUN_GID
# Homepage widget sırları: compose bunları yalnızca homepage konteynerine verir
emit HOMEPAGE_PORTAINER_KEY
emit HOMEPAGE_BESZEL_PASSWORD
