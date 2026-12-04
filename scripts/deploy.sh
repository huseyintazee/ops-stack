#!/usr/bin/env bash
# =============================================================================
# ops-stack — sunucuda (self-hosted GitHub runner) deploy. Workflow: .github/workflows/deploy.yml
#
#  1. Kalıcı çalışma klasörünü (DEPLOY_DIR, varsayılan /opt/ops-stack) günceller:
#     docker-compose.yml, homepage/ config, targets/, backup script'i
#  2. .env'i (600) ve sır dosyalarını secrets/ (700) GitHub production ortamından üretir
#  3. Çalışan sistem varsa önce volume yedeği alır
#  4. İmajları çeker, `compose up --wait` ile tüm servisler sağlıklı olana kadar bekler
#  5. Her arayüzün 127.0.0.1 portunu yoklar; (isteğe bağlı) Telegram'a sonuç bildirir
#
# İmajlar compose'da sabit sürümlü olduğundan geri dönüş = önceki sürüm etiketini yeniden deploy etmek
# (Actions → Deploy → Run workflow → version: vX.Y.Z). Veriler adlandırılmış volume'larda korunur.
# Elle: DEPLOY_DIR=/opt/ops-stack BASE_DOMAIN=... PORTAINER_ADMIN_PASSWORD=... bash scripts/deploy.sh
# =============================================================================
set -euo pipefail

DEPLOY_DIR="${DEPLOY_DIR:-/opt/ops-stack}"
SRC="$(pwd)"
OPS_VERSION="${OPS_VERSION:-$(cat VERSION)-$(git rev-parse --short HEAD 2>/dev/null || echo local)}"
export OPS_VERSION

group() { echo "::group::$1"; }
endgroup() { echo "::endgroup::"; }
die() { echo "::error::$1"; notify "❌ ops-stack v$OPS_VERSION deploy BAŞARISIZ: $1"; exit 1; }

# Telegram bildirimi (TELEGRAM_BOT_TOKEN + TELEGRAM_CHAT_ID tanımlıysa). Token komut satırında görünmesin
# diye curl'e stdin'den config olarak verilir.
notify() {
  [ -n "${TELEGRAM_BOT_TOKEN:-}" ] && [ -n "${TELEGRAM_CHAT_ID:-}" ] || return 0
  printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$TELEGRAM_BOT_TOKEN" \
    | curl -fsS -o /dev/null -K - --data-urlencode "chat_id=$TELEGRAM_CHAT_ID" --data-urlencode "text=$1" \
    || echo "::warning::Telegram bildirimi gönderilemedi"
}

command -v docker >/dev/null || die "Docker yok"
docker compose version >/dev/null || die "Docker Compose v2 yok"
[ -w "$DEPLOY_DIR" ] || die "$DEPLOY_DIR yazılabilir değil (runner kullanıcısına ait olmalı — scripts/provision-server.sh)"
[ -S /var/run/docker.sock ] || die "/var/run/docker.sock yok"

# Sabit sürüm kuralı: compose'da etiketsiz ya da :latest imaj olmamalı
if grep -E '^\s*image:' "$SRC/docker-compose.yml" | grep -Eq ':latest\s*$|image:\s*[^:]+\s*$'; then
  die "docker-compose.yml'de sabit sürümsüz imaj var"
fi

group "Çalışma klasörü: $DEPLOY_DIR"
umask 027
mkdir -p "$DEPLOY_DIR/homepage" "$DEPLOY_DIR/targets" "$DEPLOY_DIR/scripts" "$DEPLOY_DIR/backups"
install -m 640 "$SRC/docker-compose.yml" "$DEPLOY_DIR/docker-compose.yml"
install -m 755 "$SRC/scripts/backup.sh" "$DEPLOY_DIR/scripts/backup.sh"
# Homepage config: repodaki dosyalar yazılır; Homepage'in kendi ürettikleri (logs/ vb.) korunur
for f in "$SRC"/homepage/*; do install -m 644 "$f" "$DEPLOY_DIR/homepage/"; done
rm -f "$DEPLOY_DIR"/targets/*.yml
install -m 644 "$SRC"/targets/*.yml "$DEPLOY_DIR/targets/"
echo "$OPS_VERSION" > "$DEPLOY_DIR/VERSION"

DOCKER_GID="$(stat -c %g /var/run/docker.sock)"
RUN_UID="$(id -u)"
RUN_GID="$(id -g)"
export DOCKER_GID RUN_UID RUN_GID

umask 077
sh "$SRC/scripts/write-env.sh" > "$DEPLOY_DIR/.env.new"
chmod 600 "$DEPLOY_DIR/.env.new"
mv -f "$DEPLOY_DIR/.env.new" "$DEPLOY_DIR/.env"

mkdir -p "$DEPLOY_DIR/secrets"
chmod 700 "$DEPLOY_DIR/secrets"
pw="${PORTAINER_ADMIN_PASSWORD:-}"
[ "${#pw}" -ge 12 ] || die "PORTAINER_ADMIN_PASSWORD secret'ı eksik ya da 12 karakterden kısa"
printf '%s' "$pw" > "$DEPLOY_DIR/secrets/portainer_admin_password"
chmod 600 "$DEPLOY_DIR/secrets/portainer_admin_password"
unset pw
endgroup

cd "$DEPLOY_DIR"
PROFILES=(--profile core)
grep -q "^BESZEL_AGENT_KEY='..*'" .env && PROFILES+=(--profile agent)
# Compose TEMİZ ortamla çalışır: değerleri yalnızca .env'den okusun (workflow'un boş variable'ları
# .env'in önüne geçmesin, sırlar compose sürecinin ortamına girmesin).
clean() { env -i PATH="$PATH" HOME="$HOME" "$@"; }
compose() { clean docker compose "${PROFILES[@]}" "$@"; }

compose config -q || die "Compose doğrulaması başarısız"

if [ -n "$(clean docker compose --profile core ps -q 2>/dev/null)" ]; then
  group "Yedek (deploy öncesi)"
  clean bash scripts/backup.sh || echo "::warning::Yedek alınamadı — deploy devam ediyor"
  endgroup
fi

group "İmajlar"
compose pull --quiet
endgroup

group "Başlat (${PROFILES[*]})"
if ! compose up -d --remove-orphans --wait --wait-timeout 180; then
  compose ps -a || true
  compose logs --tail 60 || true
  die "Servisler sağlıklı başlamadı (önceki sürüme dönmek için: Actions → Deploy → version: <önceki etiket>)"
fi
compose ps
endgroup

group "Arayüz yoklaması (127.0.0.1)"
port() { sed -n "s/^$1='\([0-9]*\)'$/\1/p" .env; }
bad=""
for pair in "Homepage:HOMEPAGE_PORT" "Uptime Kuma:UPTIME_KUMA_PORT" "Beszel:BESZEL_PORT" "Dozzle:DOZZLE_PORT" "Portainer:PORTAINER_PORT"; do
  name="${pair%%:*}"; p="$(port "${pair##*:}")"
  code="000"
  for _ in $(seq 1 15); do
    code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$p/" || true)"
    case "$code" in 2??|3??|401) break ;; esac
    sleep 2
  done
  case "$code" in 2??|3??|401) echo "✔ $name → 127.0.0.1:$p ($code)" ;; *) echo "✖ $name → 127.0.0.1:$p ($code)"; bad="$bad $name" ;; esac
done
[ -z "$bad" ] || die "Yanıt vermeyen arayüz(ler):$bad"
endgroup

docker image prune -f >/dev/null
echo "✔ Yayında: ops-stack v$OPS_VERSION"
notify "✅ ops-stack v$OPS_VERSION yayında ($(hostname))"
