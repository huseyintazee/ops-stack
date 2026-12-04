#!/usr/bin/env bash
# =============================================================================
# ops-stack — SUNUCU HAZIRLAMA (bir kez, sudo ile). Oliven reposundaki provision-server.sh modeli.
#
#   scp scripts/provision-server.sh svfresh@192.168.1.105:~/
#   ssh -t svfresh@192.168.1.105 'sudo bash ~/provision-server.sh'
#
# Sorar: GitHub repo adresi + runner kayıt token'ı
#   (GitHub → repo → Settings → Actions → Runners → New self-hosted runner → Linux → "--token" değeri, 1 saat geçerli)
#
# Yaptıkları:
#   1. Docker + Compose v2'nin kurulu olduğunu doğrular (kurmaz — sunucuda zaten var)
#   2. Ayrı, parolasız bir runner kullanıcısı (ops-runner) açar; docker grubuna ekler
#   3. Kalıcı çalışma klasörü /opt/ops-stack (yalnızca runner kullanıcısı)
#   4. GitHub Actions runner'ı indirir, "ops-production" etiketiyle repoya kaydeder, systemd servisi yapar
# Tekrar çalıştırmak güvenlidir (kayıtlı runner'ı atlar; REREGISTER=1 ile yeniden kaydeder).
# =============================================================================
set -euo pipefail

RUNNER_USER="${RUNNER_USER:-ops-runner}"
RUNNER_LABELS="${RUNNER_LABELS:-ops-production}"
RUNNER_DIR="${RUNNER_DIR:-/home/$RUNNER_USER/actions-runner}"
DEPLOY_DIR="${DEPLOY_DIR:-/opt/ops-stack}"

say() { printf '\033[1;32m▶ %s\033[0m\n' "$1"; }
fail() { printf '\033[1;31m✖ %s\033[0m\n' "$1" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || fail "root olarak çalıştırın: sudo bash $0"
case "$(uname -m)" in x86_64) ARCH=x64 ;; aarch64) ARCH=arm64 ;; *) fail "Desteklenmeyen mimari: $(uname -m)" ;; esac
command -v docker >/dev/null 2>&1 || fail "Docker kurulu değil"
docker compose version >/dev/null 2>&1 || fail "Docker Compose v2 eklentisi yok"
for c in curl jq tar; do command -v "$c" >/dev/null 2>&1 || fail "$c gerekli (apt-get install -y $c)"; done

NEED_REGISTER=1
[ -f "$RUNNER_DIR/.runner" ] && [ "${REREGISTER:-0}" != "1" ] && NEED_REGISTER=0
GH_REPO_URL="${GH_REPO_URL:-}"
RUNNER_TOKEN="${RUNNER_TOKEN:-}"
if [ "$NEED_REGISTER" = "1" ]; then
  [ -n "$GH_REPO_URL" ] || read -rp "GitHub repo adresi (https://github.com/kullanici/repo): " GH_REPO_URL
  [ -n "$RUNNER_TOKEN" ] || { read -rsp "Runner kayıt token'ı (ekranda görünmez): " RUNNER_TOKEN; echo; }
  case "$GH_REPO_URL" in https://github.com/*/*) ;; *) fail "Repo adresi https://github.com/<kullanici>/<repo> biçiminde olmalı" ;; esac
  [ -n "$RUNNER_TOKEN" ] || fail "Token boş"
fi

say "Runner kullanıcısı: $RUNNER_USER"
id "$RUNNER_USER" >/dev/null 2>&1 || useradd --create-home --shell /bin/bash "$RUNNER_USER"
passwd -l "$RUNNER_USER" >/dev/null # parola ile giriş yok
usermod -aG docker "$RUNNER_USER"   # NOT: docker grubu root'a denk yetkidir

say "Çalışma klasörü: $DEPLOY_DIR"
install -d -m 750 -o "$RUNNER_USER" -g "$RUNNER_USER" "$DEPLOY_DIR"

say "GitHub Actions runner"
install -d -o "$RUNNER_USER" -g "$RUNNER_USER" "$RUNNER_DIR"
if [ ! -x "$RUNNER_DIR/config.sh" ]; then
  VERSION="$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | jq -r .tag_name | sed 's/^v//')"
  if [ -z "$VERSION" ] || [ "$VERSION" = "null" ]; then fail "Runner sürümü alınamadı"; fi
  TARBALL="actions-runner-linux-$ARCH-$VERSION.tar.gz"
  sudo -u "$RUNNER_USER" curl -fsSL -o "$RUNNER_DIR/$TARBALL" "https://github.com/actions/runner/releases/download/v$VERSION/$TARBALL"
  sudo -u "$RUNNER_USER" tar xzf "$RUNNER_DIR/$TARBALL" -C "$RUNNER_DIR"
  rm -f "$RUNNER_DIR/$TARBALL"
  "$RUNNER_DIR/bin/installdependencies.sh" >/dev/null
fi
if [ "$NEED_REGISTER" = "1" ]; then
  if [ -f "$RUNNER_DIR/.service" ]; then
    (cd "$RUNNER_DIR" && { ./svc.sh stop >/dev/null 2>&1 || true; ./svc.sh uninstall >/dev/null 2>&1 || true; })
  fi
  rm -f "$RUNNER_DIR/.runner" "$RUNNER_DIR/.credentials" "$RUNNER_DIR/.credentials_rsaparams"
  sudo -u "$RUNNER_USER" "$RUNNER_DIR/config.sh" --unattended --replace \
    --url "$GH_REPO_URL" --token "$RUNNER_TOKEN" \
    --name "$(hostname)-ops" --labels "$RUNNER_LABELS" --work _work
  (cd "$RUNNER_DIR" && ./svc.sh install "$RUNNER_USER" >/dev/null && ./svc.sh start >/dev/null)
else
  say "Runner zaten kayıtlı — servis başlatılıyor (yeniden kayıt için REREGISTER=1)"
  (
    cd "$RUNNER_DIR"
    [ -f .service ] || ./svc.sh install "$RUNNER_USER" >/dev/null
    ./svc.sh start >/dev/null 2>&1 || true
  )
fi

say "Hazır"
echo "   Runner      : $(hostname)-ops  (etiket: $RUNNER_LABELS) — GitHub → Settings → Actions → Runners'da 'Idle' görünmeli"
echo "   Çalışma     : $DEPLOY_DIR  (.env ve secrets/ deploy sırasında üretilir)"
echo "   Sonraki adım: GitHub'da production secret/variable'larını girin → sürüm etiketi (vX.Y.Z) push → Deploy"
