# ops-stack

Tüm sistemleri (şimdilik Oliven; ileride başka projeler ve servisler) **tek yerden izlemek ve yönetmek** için
olgun açık kaynak araçların tek repoda, tekrar kurulabilir şekilde birleştirilmiş hâli.

**Faz 1 (bu sürüm):** Homepage · Uptime Kuma · Beszel (hub + agent) · Dozzle · Portainer CE
**Faz 2 (sonra):** Prometheus · Grafana · Loki · Alloy (`metrics` profili), `targets/*.yml` üzerinden.

---

## Mimari

```
                    İnternet
                       │
          Cloudflare Access (e-posta OTP / Google, yalnızca izinli adres)
                       │
          Cloudflare Tunnel → cloudflared (host ağı, sunucuda zaten çalışıyor)
                       │  http://localhost:<port>
 ┌─────────────────────┼──────────────── homesvfresh ─────────────────────────────────┐
 │  127.0.0.1:3190 homepage ──┐                                                        │
 │  127.0.0.1:3191 uptime-kuma┼── ops-socket (internal ağ) ── socket-proxy ─┐          │
 │  127.0.0.1:3193 dozzle ────┘                               (salt okunur)  │          │
 │  127.0.0.1:3192 beszel ── unix socket (volume) ── beszel-agent (host ağı) │          │
 │                                                        └─ socket-proxy-beszel ──────┤ /var/run/docker.sock
 │  127.0.0.1:3194 portainer ─────────────────────────────────── (doğrudan) ───────────┘
 └─────────────────────────────────────────────────────────────────────────────────────┘
```

- **Hiçbir arayüz internete ya da LAN'a açık değil**: tümü yalnızca `127.0.0.1`'e yayımlanır (CI bunu denetler).
- **Docker socket = root yetkisi.** Homepage, Dozzle ve Uptime Kuma socket'e değil
  [`wollomatic/socket-proxy`](https://github.com/wollomatic/socket-proxy) üzerinden bağlanır: yalnızca `GET`/`HEAD`,
  yalnızca izin verilen yollar (konteyner listesi, inspect, log, stats, events, info, version), yalnızca bu üç konteynerden.
  Beszel agent'ın kendi proxy'si daha da dar: yalnızca konteyner listesi + istatistik (inspect/env **yok**), ağsız çalışır.
  Engellenen bir istek proxy logunda `blocked` olarak görünür (`docker logs ops-socket-proxy-1`).
- **Portainer** socket'e doğrudan bağlanır (yönetim aracı); yalnızca Access arkasında.
- Beszel agent host ağında çalışır (gerçek ağ arayüzü istatistikleri için) ama **TCP portu açmaz**; hub'a paylaşılan
  volume'daki unix socket üzerinden bağlanır.
- İmajlar sabit sürümlüdür (`latest` yok, CI ve deploy denetler). Güncelleme = compose'da sürümü değiştirip yeni etiket.

## Portlar ve adresler

| Servis | Konteyner | Host portu | Dış adres (Cloudflare) | İç adres (Docker ağı) |
|---|---|---|---|---|
| Homepage | `ops-homepage-1` | `127.0.0.1:3190` | `https://ops.huseyintaze.com` | `homepage:3000` |
| Uptime Kuma | `ops-uptime-kuma-1` | `127.0.0.1:3191` | `https://ops-uptime.huseyintaze.com` | `uptime-kuma:3001` |
| Beszel hub | `ops-beszel-1` | `127.0.0.1:3192` | `https://ops-beszel.huseyintaze.com` | `beszel:8090` |
| Dozzle | `ops-dozzle-1` | `127.0.0.1:3193` | `https://ops-logs.huseyintaze.com` | `dozzle:8080` |
| Portainer CE | `ops-portainer-1` | `127.0.0.1:3194` | `https://ops-portainer.huseyintaze.com` | `portainer:9000` |
| socket-proxy | `ops-socket-proxy-1` | — | — | `socket-proxy:2375` (yalnızca `ops-socket` ağı) |
| Beszel agent + proxy | `ops-beszel-agent-1`, `ops-socket-proxy-beszel-1` | — (unix socket) | — | — |

3190–3199 aralığı kurulum anında sunucuda boştu (`ss -ltnp`); 3195–3199 Faz 2 için ayrıldı.
Adlar tek seviye alt alan adıdır (`ops-xxx.`), çünkü Cloudflare'in ücretsiz sertifikası `*.huseyintaze.com`'u kapsar,
`*.ops.huseyintaze.com`'u kapsamaz.

| Sürüm | İmaj |
|---|---|
| Homepage | `ghcr.io/gethomepage/homepage:v2.9.1` |
| Uptime Kuma | `louislam/uptime-kuma:2.5.13-slim` |
| Beszel | `henrygd/beszel:0.21.2`, `henrygd/beszel-agent:0.21.2` |
| Dozzle | `amir20/dozzle:v11.6.0` |
| Portainer CE | `portainer/portainer-ce:2.39.9` (LTS) |
| socket-proxy | `wollomatic/socket-proxy:1.14.0` |

**Kaynak bütçesi:** hedef ~200 MB. Tahmini gerçek kullanım: Uptime Kuma ~100–130 MB, Homepage ~80–120 MB, Portainer ~40 MB,
Beszel hub+agent ~35 MB, Dozzle ~15 MB, proxy'ler ~10 MB → **~280–350 MB**, yani hedefin biraz üstü. Her servisin
`mem_limit`'i var (toplam üst sınır ~900 MB). İlk deploy'dan sonra `docker stats --no-stream $(docker ps -q --filter label=com.docker.compose.project=ops)`
ile ölçün; gerekirse Portainer yalnızca ihtiyaç olduğunda açılabilir.

## Repo yapısı

```
docker-compose.yml        profiller: core, agent (Faz 2: metrics, ileride: admin)
.env.example              tüm değişkenler, değersiz
homepage/                 Homepage config (services/widgets/settings/docker)
targets/<proje>.yml       proje bazlı hedefler (Uptime Kuma listesi, Homepage grubu, Faz 2 Prometheus file_sd)
scripts/deploy.sh         sunucuda deploy (runner çalıştırır)
scripts/write-env.sh      .env'i GitHub ortamından üretir
scripts/backup.sh         volume yedeği (deploy öncesi otomatik)
scripts/provision-server.sh  runner kullanıcısı + GitHub runner kaydı (bir kez, sudo)
.github/workflows/        ci.yml (compose/YAML/shell doğrulama), deploy.yml (vX.Y.Z → deploy)
```

---

## Kurulum (bir kez)

### 1. GitHub reposu ve runner

1. GitHub'da (özel) `ops-stack` reposunu açın, bu klasörü push edin.
2. Repo → **Settings → Actions → Runners → New self-hosted runner → Linux** → `--token` değerini kopyalayın (1 saat geçerli).
3. Sunucuda (sudo parolasını siz girersiniz):

   ```bash
   scp scripts/provision-server.sh svfresh@192.168.1.105:~/
   ssh -t svfresh@192.168.1.105 'sudo bash ~/provision-server.sh'
   ```

   `ops-runner` kullanıcısı (docker grubunda, parolasız), `/opt/ops-stack` klasörü ve `homesvfresh-ops` adlı,
   `ops-production` etiketli runner kurulur. Runners sayfasında **Idle** görünmeli.

### 2. GitHub ortamı: `production`

Repo → **Settings → Environments → New environment → `production`**.

**Variables** (gizli değil):

| Ad | Değer / açıklama | Zorunlu |
|---|---|---|
| `BASE_DOMAIN` | `huseyintaze.com` | ✔ |
| `SERVER_LABEL` | `homesvfresh` (Dozzle/Homepage'te görünen ad) | — |
| `TZ` | `Europe/Istanbul` | — |
| `HOMEPAGE_PORT`, `UPTIME_KUMA_PORT`, `BESZEL_PORT`, `DOZZLE_PORT`, `PORTAINER_PORT` | Boşsa 3190–3194 | — |
| `UPTIME_KUMA_STATUS_SLUG` | Uptime Kuma'daki durum sayfasının slug'ı (varsayılan `ops`) | — |
| `PORTAINER_ENDPOINT_ID` | Portainer'daki `local` ortamın ID'si (varsayılan `3`; adım 5'te doğrulayın) | — |
| `BESZEL_AGENT_KEY` | Beszel → Add system'deki **public key** (gizli değil). Boşken agent başlatılmaz | ilk deploy'dan sonra |
| `HOMEPAGE_BESZEL_USER` | Homepage widget'ının Beszel'e gireceği e-posta | ilk deploy'dan sonra |
| `DEPLOY_DIR` | Boşsa `/opt/ops-stack` | — |

**Secrets:**

| Ad | Açıklama | Zorunlu |
|---|---|---|
| `PORTAINER_ADMIN_PASSWORD` | Portainer `admin` kullanıcısının ilk parolası (≥12 karakter; yalnızca ilk kurulumda kullanılır) | ✔ |
| `HOMEPAGE_PORTAINER_KEY` | Portainer API anahtarı (`ptr_...`) — Homepage widget'ı | ilk deploy'dan sonra |
| `HOMEPAGE_BESZEL_PASSWORD` | `HOMEPAGE_BESZEL_USER`'ın parolası | ilk deploy'dan sonra |
| `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` | Deploy sonucu bildirimi (isteğe bağlı) | — |

Sırlar sunucuda yalnızca `/opt/ops-stack/.env` (600) ve `/opt/ops-stack/secrets/` (700) içinde durur; repoda ve
loglarda yer almaz. Telegram token'ı Uptime Kuma ve Beszel'e ayrıca **kendi arayüzlerinden** girilir (adım 5) — bu
araçlar bildirim ayarlarını kendi veritabanlarında tutar (yedeklenen volume'larda).

### 3. Cloudflare Access (önce bu!)

Adresleri tünele eklemeden **önce** Access uygulamasını oluşturun; böylece hiçbir arayüz bir an bile korumasız kalmaz.

1. <https://one.dash.cloudflare.com> → hesabınızı seçin.
2. **Settings → Authentication → Login methods**: **One-time PIN** ekli olsun. İsterseniz **Google** da ekleyin
   (Google Cloud'da OAuth istemcisi gerekir; ekrandaki yönergeyi izleyin).
3. **Access → Applications → Add an application → Self-hosted**:
   - Application name: `ops`
   - Session duration: `24 hours`
   - **Public hostname**'lere beşini de ekleyin (“+ Add public hostname”): `ops`, `ops-uptime`, `ops-beszel`, `ops-logs`,
     `ops-portainer` — domain `huseyintaze.com`.
   - Identity providers: One-time PIN (+ Google). *Instant Auth* açılabilir (tek sağlayıcı varsa).
4. **Policies → Add a policy**:
   - Policy name: `yalnizca-ben`, Action: **Allow**
   - Include → **Emails** → kendi e-posta adresiniz (yalnızca bu).
   - Kaydedin ve uygulamayı kaydedin.
5. (Önerilir) Uygulamanın **Settings → Cookies**: *HTTP Only* ve *SameSite: Lax* açık; **Binding cookie** açık.

### 4. Tünele adresleri ekleyin

Mevcut tünel kullanılır (`cloudflared` konteyneri, `wisdomsky/cloudflared-web`, host ağı) — yeni tünel kurulmaz.
Cloudflare Zero Trust → **Networks → Tunnels → (mevcut tünel) → Public hostname → Add a public hostname**
(tünel cloudflared-web arayüzünden yönetiliyorsa oradan):

| Subdomain | Domain | Service |
|---|---|---|
| `ops` | `huseyintaze.com` | `HTTP` → `localhost:3190` |
| `ops-uptime` | `huseyintaze.com` | `HTTP` → `localhost:3191` |
| `ops-beszel` | `huseyintaze.com` | `HTTP` → `localhost:3192` |
| `ops-logs` | `huseyintaze.com` | `HTTP` → `localhost:3193` |
| `ops-portainer` | `huseyintaze.com` | `HTTP` → `localhost:3194` |

Doğrulama: gizli pencerede `https://ops.huseyintaze.com` → Cloudflare giriş ekranı gelmeli; başka bir e-postayla kod istenince kod **gelmemeli**.

### 5. İlk deploy ve araçların ilk ayarı

```bash
git tag v0.1.0 && git push origin main --follow-tags
```

Actions → **Deploy** çalışır: CI → sunucuda `.env`/sırlar → (varsa) yedek → `compose up --wait` → 5 arayüz yoklanır.
Ardından tarayıcıdan (Access arkasından):

1. **Uptime Kuma** (`ops-uptime`): yönetici hesabı oluşturun (ilk açılışta sorar — kurulumdan hemen sonra yapın).
   - **Settings → Notifications → Setup Notification → Telegram**: bot token + chat id → *Default enabled* + *Apply on all existing monitors*.
   - **Settings → Docker Hosts → Setup Docker Host**: ad `homesvfresh`, bağlantı `TCP / HTTP`, Docker Daemon `tcp://socket-proxy:2375`.
   - `targets/oliven.yml`'deki izleyicileri ekleyin. Oliven sağlık kontrolü: **HTTP(s) - Json Query**,
     URL `https://oliven.huseyintaze.com/api/health`, Json Query `status`, Expected Value `ok`.
     (Sürüm alanını görmek için ayrıca **HTTP(s) - Keyword** ile `"version"` aranabilir.)
   - **Status Pages → New**: slug `ops` (ya da `UPTIME_KUMA_STATUS_SLUG`), izleyicileri ekleyin. Homepage widget'ı bunu okur.
2. **Beszel** (`ops-beszel`): yönetici hesabı oluşturun.
   - **Add system**: Name `homesvfresh`, Host/IP **`/beszel_socket/beszel.sock`**. Penceredeki **Public key**'i kopyalayın →
     GitHub variable `BESZEL_AGENT_KEY`. Pencereyi kaydedin.
   - **Settings → Notifications**: Telegram URL'si `telegram://<BOT_TOKEN>@telegram?chats=<CHAT_ID>` → *Test* → kaydedin.
     Sistem satırındaki 🔔 ile eşikleri açın (örn. CPU > 90 % 10 dk, bellek > 90 %, disk > 85 %, *Status*).
3. **Portainer** (`ops-portainer`): kullanıcı `admin`, parola = `PORTAINER_ADMIN_PASSWORD`. *Get started* → `local` ortamı.
   - Ortamın ID'si adres çubuğunda: `#!/<ID>/docker/dashboard` → farklıysa `PORTAINER_ENDPOINT_ID` variable'ını düzeltin.
   - **My account → Access tokens → Add access token** → `ptr_...` → GitHub secret `HOMEPAGE_PORTAINER_KEY`.
4. **Homepage ↔ Beszel**: `HOMEPAGE_BESZEL_USER` / `HOMEPAGE_BESZEL_PASSWORD` olarak Beszel kullanıcı bilgilerini girin
   (Homepage belgesine göre widget yönetici (superuser) yetkisi ister).
5. Yeniden deploy (aynı sürüm): **Actions → Deploy → Run workflow → version: `v0.1.0`**. Bu kez `BESZEL_AGENT_KEY` dolu
   olduğundan agent da başlar; Beszel'de sistem birkaç saniyede *Up* olur, Homepage widget'ları dolar.

### Dozzle

Ek ayar yok. Salt okunur: konteyner başlat/durdur (`DOZZLE_ENABLE_ACTIONS`) ve shell kapalı, proxy zaten yalnızca `GET` geçirir.
Kimlik doğrulaması Cloudflare Access'tedir.

---

## Günlük işler

**Yeni sürüm** (ör. imaj güncellemesi): `docker-compose.yml`'de etiketi değiştirin (sürüm notlarını okuyun) → `VERSION` ve
`CHANGELOG.md` → commit → `git tag vX.Y.Z && git push origin main --follow-tags`.
**Geri dönüş:** Actions → Deploy → Run workflow → `version: <önceki etiket>` (veriler volume'larda korunur;
sürüm düşürmeden önce ilgili aracın veritabanı geri uyumluluğunu kontrol edin — gerekirse yedekten dönün).

**Durum:**

```bash
ssh svfresh@192.168.1.105 'docker ps --filter label=com.docker.compose.project=ops --format "table {{.Names}}\t{{.Status}}"'
```

## Yedekleme ve geri yükleme

Yedeklenecek volume'lar:

| Volume | İçerik |
|---|---|
| `ops_uptime-kuma` | Uptime Kuma: izleyiciler, bildirimler (Telegram), durum sayfaları, geçmiş (SQLite) |
| `ops_beszel-data` | Beszel: kullanıcılar, sistemler, metrik geçmişi, alarm ayarları, hub SSH anahtarı |
| `ops_portainer-data` | Portainer: kullanıcılar, API anahtarları, ortamlar, ayarlar |

Yedeklenmesi gerekmeyenler: `ops_beszel-agent-data`, `ops_beszel-socket`, `ops_beszel-docker-proxy` (yeniden oluşur).
Homepage durumsuzdur (config repoda).

`scripts/backup.sh` her deploy öncesi çalışır: ilgili konteyneri birkaç saniye duraklatır, volume'u
`/opt/ops-stack/backups/<tarih>/<volume>.tar.gz` olarak arşivler, son 14 yedeği tutar. Elle:
`cd /opt/ops-stack && bash scripts/backup.sh`. Sunucu dışı kopya için bu klasörü mevcut yedekleme düzeninize ekleyin.

Geri yükleme (örnek: Uptime Kuma):

```bash
sudo -iu ops-runner   # /opt/ops-stack yalnızca runner kullanıcısına açık
cd /opt/ops-stack
docker compose --profile core stop uptime-kuma
docker run --rm -v ops_uptime-kuma:/data -v "$PWD/backups/<tarih>:/backup:ro" alpine:3.23 \
  sh -c 'rm -rf /data/* && tar xzf /backup/uptime-kuma.tar.gz -C /data'
docker compose --profile core start uptime-kuma
```

## Yeni proje / servis ekleme

1. `targets/_template.yml` → `targets/<proje>.yml`: izlenecek adresler/konteynerler, Homepage grup adı, (Faz 2) metrik hedefleri.
2. `homepage/services.yaml`'a aynı adla bir grup ekleyin (`server: homesvfresh`, `container: <ad>` ile konteyner durumu,
   `siteMonitor:` ile HTTP durumu); `homepage/settings.yaml → layout`'a grubu ekleyin.
3. Uptime Kuma'ya dosyadaki izleyicileri ekleyin (Faz 1'de elle; dosya tek doğru kaynak olarak kalır) ve durum sayfasına bağlayın.
4. Yeni sürüm etiketi → deploy.

Başka bir **sunucu** için: o sunucuya Beszel agent (Beszel → Add system, TCP/WebSocket) ve Portainer Agent/Edge Agent
kurulur; Homepage `docker.yaml`'a o sunucunun salt okunur proxy'si eklenir. Bunlar ayrı bir iş olarak planlanmalı.

Yönetim araçları (pgAdmin/CloudBeaver, RedisInsight) ileride `admin` profiliyle, aynı kurallarla
(127.0.0.1 + Access) eklenecek.

## Faz 2 hazırlığı

- `metrics` profili: Prometheus (file_sd → `targets/*.yml`'deki `metrics` bölümünden üretilecek), Grafana, Loki, Alloy.
  Portlar 3195–3199.
- Projeler exporter'larını `monitoring` adlı harici Docker ağına bağlayacak; Prometheus da o ağda olacak.
- Oliven tarafı (Oliven reposunda ayrı iş): `postgres_exporter` (salt okunur `pg_monitor` rolü), MinIO metrikleri
  (`/minio/v2/metrics/cluster`), `monitoring` ağı.

## Güvenlik notları

- `ops-runner` docker grubundadır (root'a denk). Sunucudaki diğer runner'larla aynı model.
- Arayüzler 127.0.0.1'e bağlı olduğundan sunucuya SSH ile girebilen herkes onlara da ulaşabilir; asıl koruma Access'tir.
  Her aracın kendi girişi (Uptime Kuma, Beszel, Portainer) ikinci katmandır — kapatmayın.
- Dozzle ve Homepage socket proxy üzerinden `inspect` yapabilir; bu, konteyner ortam değişkenlerinin (diğer projelerin
  sırları dahil) bu iki aracın içinden görülebileceği anlamına gelir. Dozzle'ın kendi girişi yoktur → Access zorunludur.
- Uptime Kuma durum sayfasını herkese açmak isterseniz Access'te `ops-uptime.huseyintaze.com/status/*` ve
  `/api/status-page/*` için ayrı bir **Bypass** uygulaması gerekir; varsayılan olarak her şey kapalıdır.
