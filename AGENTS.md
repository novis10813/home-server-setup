# AGENTS.md - AI 協作開發指南

> 本文件供 AI 編碼助手（如 Claude、Copilot）在此專案中協作開發時參考。

## 專案概述

**Home Server Docker 服務** — 以 Docker Compose 管理的基礎設施配置庫，用於部署和管理 Home Server 網關服務。

### 主要技術棧

- **容器化**：Docker、Docker Compose（使用 `include` 語法）
- **反向代理**：Traefik v3（3.6.7）
- **安全代理**：LinuxServer Socket Proxy（Docker API 安全存取）
- **SSO 認證**：traefik-forward-auth（OAuth 2.0）
- **憑證管理**：Let's Encrypt + Cloudflare DNS Challenge
- **LAN DNS**：Pi-hole（主機埠 53，綁 LAN IP 與 127.0.0.1）
- **遠端 DNS**：tailscale-dns（CoreDNS，綁 Tailscale IP 的 53 埠，供 tailnet 裝置存取內部服務）
- **監控**：Prometheus v3.9.1 + Grafana 12.3.2 + Grafana Loki 3.5.7 + Promtail 3.5.7 + Node Exporter v1.9.1 + cAdvisor v0.52.1 + Alertmanager v0.32.0（使用 `profiles: [monitor]`）

### 設計邏輯

1. **職責分離**：依服務類型劃分 Compose 檔案（`infrastructure`、`app`、`media`、`homestack` 等）
2. **安全優先**：Socket Proxy 隔離 Docker API；所有容器啟用 `no-new-privileges`
3. **環境變數驅動**：敏感設定與可變參數皆透過 `.env` 與 Docker Secrets 管理
4. **配置與資料分離**：
   - `${DOCKERDIR}/appdata/` — 手寫設定檔（版控追蹤）
   - `${DATADIR}/` — 容器運行時資料（不版控，如資料庫、快取）
5. **參考來源**：架構參考 [SimpleHomelab/Docker-Traefik](https://github.com/SimpleHomelab/Docker-Traefik)

## 目錄結構

```
/opt/docker/
├── docker-compose-infrastructure.yml  # 主入口 Compose（include 子檔案）
├── docker-compose-app.yml             # App 入口 Compose（include 子檔案）
├── docker-compose-media.yml           # Media 入口 Compose
├── docker-compose-homestack.yml       # Home stack 入口 Compose（自訂服務）
├── .env.example                        # 環境變數範本（複製為 .env 使用）
├── .env                                # 本機環境變數（勿提交）
├── mkdocs.yml                          # MkDocs 導航與主題設定
├── requirements-docs.txt              # MkDocs 依賴（mkdocs、mkdocs-material）
├── .github/                            # GitHub workflows（diagrams 渲染）
├── docs/                               # 設定文件（Markdown 來源）
│   ├── README.md                       # 文件首頁
│   ├── infrastructure/                # Infrastructure 類說明（架構、設定、服務、Traefik 規則、操作）
│   ├── app/                            # App 類說明
│   ├── media/                          # Media 類說明
│   ├── homestack/                      # Home stack（自訂服務、NATS）
│   ├── diagrams/                       # d2 原始檔與產出架構圖
│   ├── plans/                          # 設計案
│   └── superpowers/                    # 遷移 / 安裝計畫與 spec
├── compose/
│   ├── infrastructure/
│   │   ├── traefik.yml                 # Traefik 反向代理服務定義
│   │   ├── socket-proxy.yml            # Docker API 安全代理
│   │   ├── traefik-forward-auth.yml    # OAuth SSO 服務
│   │   ├── pihole.yml                  # Pi-hole LAN DNS（主機埠 53）
│   │   ├── tailscale-dns.yml           # Tailscale 專用 DNS（綁 Tailscale IP:53）
│   │   ├── restic-backup.yml           # Immich 備份到 Google Drive（profile: backup）
│   │   ├── cron.yml                    # 主機 cron 任務（profile: network）
│   │   ├── prometheus.yml              # Prometheus 監控（profile: monitor）
│   │   ├── alertmanager.yml            # Alertmanager 警報路由（profile: monitor）
│   │   ├── grafana.yml                 # Grafana 儀表板（profile: monitor）
│   │   ├── loki.yml                    # Grafana Loki (profile: monitor)
│   │   ├── promtail.yml                # Promtail (profile: monitor)
│   │   ├── node-exporter.yml           # 主機指標（profile: monitor）
│   │   └── cadvisor.yml                # 容器指標（profile: monitor）
│   ├── apps/
│   │   ├── hugo.yml                    # Hugo 靜態網站（根網域）
│   │   ├── hugobsidian.yml             # HugObsidian（Obsidian QuickAdd → Hugo 內容）
│   │   ├── calibre-web-automated.yml   # Calibre-Web-Automated（電子書庫）
│   │   ├── calibre-web.yml             # 已停用：已遷移至 calibre-web-automated，不在 include
│   │   ├── calibre.yml                 # 已停用：不在 include
│   │   ├── code-server.yml             # 瀏覽器版 VS Code
│   │   ├── shelfmark.yml               # 書籍搜尋與下載前端
│   │   ├── home-assistant.yml          # Home Assistant
│   │   ├── immich.yml                  # Immich（照片庫）
│   │   ├── kavita.yml                  # Kavita（數位書庫）
│   │   ├── minecraft.yml               # Minecraft（Velocity proxy + Fabric 後端）
│   │   ├── portainer.yml               # Portainer（容器管理）
│   │   ├── couchdb.yml                 # CouchDB（Obsidian LiveSync 後端）
│   │   ├── cliproxyapi.yml             # CLIProxyAPI
│   │   ├── new-api.yml                 # new-api（LLM gateway，SQLite）
│   │   ├── webdav.yml                  # WebDAV（Zotero 論文儲存）
│   │   └── searxng.yml                 # SearXNG
│   ├── media/
│   │   ├── jellyfin.yml                # Jellyfin（串流媒體）
│   │   ├── jellyseerr.yml              # Jellyseerr（媒體請求）
│   │   ├── sonarr.yml                  # Sonarr（影集）
│   │   ├── radarr.yml                  # Radarr（電影）
│   │   ├── prowlarr.yml                # Prowlarr（indexer 管理）
│   │   ├── qbittorrent.yml             # qBittorrent（下載）
│   │   └── bazarr.yml                  # Bazarr（字幕）
│   └── homestack/
│       ├── nats.yml                    # NATS 訊息佇列與 JetStream
│       ├── redis.yml                   # Redis（Bookmap hot cache）
│       ├── minio.yml                   # MinIO（S3 物件儲存）
│       ├── crypto-relay.yml            # Binance WebSocket → NATS 市場資料 relay
│       ├── financial-dashboard.yml     # 金融儀表板（nginx + dashboard-api）
│       ├── questdb.yml                 # QuestDB（時間序列資料庫）
│       ├── market-data-recorder.yml    # 長期市場資料錄製（SQLite → QuestDB）
│       ├── market-data-archiver.yml    # 市場資料歸檔
│       ├── nautilus-catalog-builder.yml# Nautilus Trader Parquet catalog 建置（cron）
│       └── pat.yml                     # Pi Agent Task Manager
├── appdata/
│   ├── traefik/
│   │   ├── rules/                      # Traefik 動態規則（middlewares、chains）
│   │   └── acme/
│   │       └── acme.json               # Let's Encrypt 憑證儲存（chmod 600）
│   ├── prometheus/
│   │   └── prometheus.yml             # Prometheus 抓取設定
│   ├── alertmanager/
│   │   └── alertmanager.yml            # Alertmanager 路由與通知設定
│   ├── loki/
│   │   └── loki-config.yaml           # Loki config
│   ├── promtail/
│   │   └── promtail-config.yaml       # Promtail 抓取設定
│   ├── grafana/
│   │   └── provisioning/datasources/  # Grafana datasource files (e.g. Loki)
│   ├── nats/
│   │   └── nats-server.conf           # NATS 主設定（無認證，依賴 Docker 網路隔離）
│   └── <service>/                     # 其他服務手寫設定（couchdb、cron、crypto-relay、hugo、minecraft、questdb、restic-backup、searxng、tailscale-dns、velocity）
├── secrets/                            # 敏感檔案（勿提交版控）
└── logs/
    └── traefik/                        # Traefik 存取日誌與錯誤日誌
```

### 設定文件（docs）

- **用途**：專案設定與操作說明，依 Compose 職責分層（Infrastructure、App…），與 AGENTS.md 互補；詳細內容以 `docs/` 為準。
- **建置**：MkDocs（`mkdocs.yml` 定義導航）。預覽：`mkdocs serve`；建置靜態站：`mkdocs build`（輸出 `site/`，已 .gitignore）。依賴見 `requirements-docs.txt`。
- **新增文件**：新 Compose 類型（例如 App、Media、Home stack）請在 `docs/` 下新增對應目錄與 .md，並在 `mkdocs.yml` 的 `nav` 加入該區塊。

### 憑證與 Secrets

```bash
# 建立 acme.json（首次設定）
touch appdata/traefik/acme/acme.json
echo '{}' > appdata/traefik/acme/acme.json
chmod 600 appdata/traefik/acme/acme.json

# 產生 htpasswd 憑證
htpasswd -nb username password > secrets/basic_auth_credentials
```

## 環境變數說明

| 變數 | 說明 | 範例 |
|-----|------|------|
| `DOCKERDIR` | 專案根目錄絕對路徑 | `/opt/docker` |
| `DATADIR` | 容器運行時資料路徑 | `/mnt/raid1` |
| `TZ` | 時區 | `Asia/Taipei` |
| `DOMAINNAME_1` | 主要網域 | `example.com` |
| `TRAEFIK_PORT` | Traefik API/Dashboard（insecure）主機埠（僅綁定 `127.0.0.1`） | `8080` |
| `LOCAL_IPS` | 信任的內網 IP CIDR | `192.168.0.0/16,10.0.0.0/8` |
| `CLOUDFLARE_IPS` | Cloudflare IP 範圍 | 見 `.env.example` |

## 網路架構

| 網路名稱 | 子網 | 用途 |
|---------|------|------|
| `t3_proxy` | `192.168.90.0/24` | Traefik 路由與後端服務通訊 |
| `socket_proxy` | `192.168.91.0/24` | Traefik 與 Socket Proxy 通訊 |
| `ha_macvlan` | macvlan（parent `enp4s0`，`192.168.0.0/24`，IP range `.240/28`） | Home Assistant 取得真實 LAN IP（mDNS 自動發現） |
| `homestack` | bridge（自動分配） | Home stack 服務內部隔離通訊 |
| `default` | bridge（自動分配） | 各 Compose 專案預設 bridge 網路 |

### 埠對應

- `80` / `81`：HTTP（內部 / 外部）
- `443` / `444`：HTTPS（內部 / 外部）
- `127.0.0.1:${TRAEFIK_PORT}`：Traefik API / Dashboard（insecure，僅主機本機可存取）
- `53`（tcp/udp）：Pi-hole LAN DNS（綁 `${LAN_IP}` 與 `127.0.0.1`）；`${TAILSCALE_DNS_IP}:53`：tailscale-dns
- `6881`（tcp/udp）：qBittorrent torrent peer
- `25565`（tcp）/ `25577`（udp）：Minecraft Velocity / Fabric 後端（經 Traefik 容器發布；目前已在 `traefik.yml` 註解停用）
- `8010`：PAT coordinator（綁定 `${PAT_TAILSCALE_IP}`，預設 `127.0.0.1`）

## 程式碼風格指南

### YAML 檔案慣例

- **檔名**：小寫 + 短橫線（kebab-case），如 `socket-proxy.yml`、`chain-basic-auth.yml`
- **縮排**：2 空格，不使用 Tab
- **註解**：使用 `#` 開頭，重要段落以 `###` 分隔
- **環境變數**：使用 `${VAR}` 或 `${VAR:-default}` 語法

### Docker Compose 慣例

- 所有服務必須設定 `container_name`
- 必須啟用 `security_opt: - no-new-privileges:true`
- 重啟策略：`restart: unless-stopped`
- 敏感資料使用 Docker Secrets，不直接寫入環境變數

### Traefik 標籤慣例

- Router 命名：`servicename-rtr`
- Service 命名：`servicename-svc`
- 格式：`traefik.http.routers.<name>.rule=Host(...)`

### 中介軟體鏈（Middleware Chains）

- `chain-oauth@file`：OAuth 認證 + 安全標頭 + 限流
- `chain-basic-auth@file`：Basic Auth + 安全標頭 + 限流
- `chain-no-auth@file`：僅安全標頭（無認證）

## 安全注意事項

### 禁止提交的檔案

- `.env`（使用 `.env.example` 作為範本）
- `secrets/*`（除了 `README.md`）
- `appdata/traefik/acme/acme.json`（包含私鑰）
- 任何包含密碼、Token、私鑰的檔案

### 新增服務檢查清單

1. [ ] 設定 `no-new-privileges:true`
2. [ ] 使用 `restart: unless-stopped`
3. [ ] 加入適當網路（App 通常是 `t3_proxy`）
4. [ ] 設定正確的 Traefik labels；只對需要暴露的端點接入 `t3_proxy`
5. [ ] 使用 middleware chain 保護端點，並在文件中標示 API key、OAuth 或內建認證
6. [ ] 敏感資料使用 Secrets 或環境變數，不把 credentials、API keys 或 token 寫入 Compose / 文件
7. [ ] 運行時資料掛載到 `${DATADIR}/service-name/`（不使用 `appdata/`）
8. [ ] 新增服務文件：補上架構、網路、資料掛載、認證、權限、備份與操作命令，並更新對應 Compose taxonomy
9. [ ] 設定資源限制（供 Prometheus/cAdvisor 監控）：
   ```yaml
   deploy:
     resources:
       limits:
         memory: <適當值，如 512m / 1g / 2g>
         cpus: "<適當值，如 0.5 / 1.0 / 2.0>"
   ```

## 維護任務

### 更新容器映像

```bash
docker compose -f docker-compose-infrastructure.yml pull
docker compose -f docker-compose-infrastructure.yml up -d
```

### 備份

- 備份 `appdata/traefik/acme/acme.json`（Let's Encrypt 憑證）
- 備份 `appdata/traefik/rules/`（動態規則）
- 備份 `.env` 與 `secrets/`
- Immich 照片與資料庫由 `restic-backup` 每天 03:30 加密備份到 Google Drive（見 `docs/infrastructure/services.md`、`operations.md`）；`.env` 與 `secrets/` 目前尚未納入自動備份

## 疑難排解

### Traefik 無法啟動

1. 檢查 `acme.json` 權限：`ls -la appdata/traefik/acme/acme.json`（應為 `600`）
2. 驗證 Secrets 檔案存在：`ls secrets/`
3. 檢查 Socket Proxy：`docker logs socket-proxy`

### 憑證問題

1. 檢查 Cloudflare Token 權限（需 Zone:DNS:Edit）
2. 查看 Traefik 日誌：`docker logs traefik | grep -i acme`
3. 確認 DNS 解析正確

## 參考資源

- [SimpleHomelab/Docker-Traefik](https://github.com/SimpleHomelab/Docker-Traefik)
- [Traefik v3 文件](https://doc.traefik.io/traefik/)
- [LinuxServer Socket Proxy](https://docs.linuxserver.io/images/docker-socket-proxy/)
