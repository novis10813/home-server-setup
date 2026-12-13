# new-api 作為主要 LLM gateway 的計畫

## 變更內容

用戶端改為只連 [QuantumNous/new-api](https://github.com/QuantumNous/new-api)。new-api 後面接三個上游：

- cliproxyapi：提供訂閱帳號的雲端模型（OpenAI、Claude、Gemini）。
- AI Server（`192.168.0.160:11433`）的本地 LLM：new-api 直接連線，不再經過 cliproxyapi。
- AI Server 的 ASR：已部署，由 PR7 接入 new-api。

最後 cliproxyapi 不再有對用戶端開放的 API 路由，只剩 new-api 從 Docker 網路內部呼叫它。

本文件只是計畫。核准前不改任何 compose 檔或設定檔。

## PR 落地順序與依賴

| PR | 標題 | 依賴 | 需要 operator 審核才能 merge |
|----|------|------|------------------------------|
| PR1 | `feat(new-api): deploy new-api with SQLite and internal Traefik routes` | 無，從 trunk 分支 | 是，新增路由與 UI |
| PR2 | `feat(verify): add new-api subcommands to verify.sh` | PR1 | 否 |
| PR3 | `feat(new-api): route cloud models through cliproxyapi` | PR2 | 否 |
| PR4 | `feat(new-api): connect the AI Server LLM directly` | PR3 | 否 |
| PR5 | `chore(clients): move API clients to new-api` | PR4 | 是，改變用戶端行為 |
| PR6 | `refactor(cliproxyapi): remove the client-facing API router` | PR5，並且連續 7 天沒有直連流量 | 是，移除既有入口 |
| PR7 | `feat(new-api): add the ASR channel` | PR2，並且 AI Server 已部署 ASR | 否 |

```
PR1 ─▶ PR2 ─▶ PR3 ─▶ PR4 ─▶ PR5 ─▶ PR6
            └─────────────────────────▶ PR7（ASR 已部署）
```

PR3 到 PR6 必須依序進行。原因是後一個 PR 的驗證需要前一個 PR 的狀態。PR3、PR4、PR5、PR7 都會改 `docs/app/new-api.md` 的表格，所以 PR7 不論何時落地，都要先 rebase 到最新 trunk。

各 PR 可修改的檔案：

| PR | 檔案 |
|----|------|
| PR1 | `compose/apps/new-api.yml`（新增）、`docker-compose-app.yml`、`.env.example`、`secrets/README.md`、`appdata/prometheus/rules/traefik-alerts.yml`、`docs/app/new-api.md`（新增）、`docs/app/README.md`、`mkdocs.yml`、`AGENTS.md` |
| PR2 | `.pi/skills/verify/scripts/verify.sh`、`.pi/skills/verify/SKILL.md`、`.pi/skills/verify/features/new-api.md`（新增）、`.pi/skills/verify/features/README.md`、`secrets/README.md` |
| PR3 | `docs/app/new-api.md`、`docs/app/cliproxyapi.md` |
| PR4 | `docs/app/new-api.md`、`docs/app/cliproxyapi.md` |
| PR5 | `docs/app/new-api.md`、`docs/app/cliproxyapi.md` |
| PR6 | `compose/apps/cliproxyapi.yml`、`secrets/README.md`、`.pi/skills/verify/scripts/verify.sh`、`.pi/skills/verify/SKILL.md`、`.pi/skills/verify/features/cliproxyapi.md`、`docs/app/cliproxyapi.md`、`docs/app/new-api.md` |
| PR7 | `.pi/skills/verify/scripts/verify.sh`、`.pi/skills/verify/features/new-api.md`、`docs/app/new-api.md` |

PR3、PR4、PR5 的主要變更在 new-api 資料庫和 `secrets/` 內，這兩處都不進版控。這三個 PR 的 diff 只有文件，記錄的是執行時的設定。

這個 repo 只有一個正式環境。每個 PR 都在自己的 worktree 修改，merge 到 `/opt/docker` 後，從 `/opt/docker` 執行 `docker compose`。部署後再做 live 驗證。

## 開放問題的結論

2026-12-13 的 prototype 用一個臨時的 `calciumion/new-api:v1.0.0-rc.52` 容器回答這些問題。容器接在 `t3_proxy`，使用 SQLite，並設定 `traefik.enable=false`。另外用一個 mock ASR 上游測試音訊轉發。原型容器和資料庫都已刪除。資料庫內曾經存有真實的上游 key。Probe 腳本和輸出放在 `.pi/artifacts/new-api-proto/`，這個目錄不進版控。

### 本地 LLM 直接接 new-api

本地 LLM 改由 new-api 直接連到 `http://192.168.0.160:11433`，不再經過 cliproxyapi。

- 延遲不是決定因素。在 new-api 後面，經 cliproxyapi 與直連的 streaming 首位元組時間都約 44 到 48 ms。非 streaming 總時間都約 0.17 到 0.24 秒，差異落在輸出長度造成的誤差內。各路徑各測 5 次（`probe.log`）。
- cliproxyapi 沒有音訊端點。`POST https://cliproxy.novis.page/v1/audio/transcriptions` 回 404。所以 ASR 一定要接成 new-api 的直連 channel。LLM 也直連後，AI Server 上所有服務的 key 都放在 new-api 一處管理。cliproxyapi 只負責訂閱帳號。
- 模型名稱維持 `qwen4-35b-a3b`。new-api channel 的 `model_mapping` 把它對應到上游的 `qwen4-35b-a3b-ud-q4_k_xl`，用戶端不需要改模型名稱。原型已驗證這個對應可以使用。

### 資料庫用 SQLite，不用 Redis

new-api 在沒有設定 `SQL_DSN` 時會使用 SQLite。資料庫檔是 `/data/one-api.db`，以 WAL 模式寫入。沒有設定 `REDIS_CONN_STRING` 時，new-api 不使用 Redis，改用行程內快取。原型兩種情況都正常運作。

- 這裡只有一個 new-api 節點，流量也低。`logs/traefik/access.log` 從 2026-02 起，cliproxyapi 路由總共只有約 540 筆請求。PostgreSQL 和 Redis 是多節點時才需要。現在加上它們，只會多出兩個容器和兩組密碼，沒有解決任何現有限制。
- 資料放在 `${DATADIR}/new-api/data`。channel 的上游 key 以明文存在這個 SQLite 檔中，所以這個檔案的權限與備份要比照 `secrets/` 處理。
- 已知限制：new-api 沒有內建從 SQLite 遷移到 PostgreSQL 的工具。如果以後需要多節點，要重建 channel 和 token。

### Traefik 路由與認證

主機名稱用 `llm.${DOMAINNAME_1}`，只掛 `websecure-internal`。Pi-hole 和 tailscale-dns 的 wildcard 已經涵蓋這個名稱，不需要改 DNS。

| Router | 規則 | Middleware | 認證 |
|--------|------|------------|------|
| `new-api-rtr` | ``Host(`llm.${DOMAINNAME_1}`) && PathPrefix(`/v1`)``，`priority=100` | `chain-no-auth@file` | new-api 的 token（`Authorization: Bearer sk-...` 或 `x-api-key`） |
| `new-api-ui-rtr` | ``Host(`llm.${DOMAINNAME_1}`)``，`priority=10` | `chain-oauth@file` | Traefik OAuth，再加上 new-api root 帳號登入 |

- API 路由比照現有的 cliproxyapi 路由。它不經過 OAuth，因為 API 用戶端無法走瀏覽器登入流程。限流和安全標頭來自 `chain-no-auth`。原型確認沒有 key 或 key 錯誤時，new-api 回 401。
- API 路由不能套 `middlewares-buffering`。這個 middleware 會先緩衝整個回應，SSE streaming 會失效。
- 管理 UI 和 `/api/*` 都在 OAuth 後面，做法和 cliproxyapi 管理頁相同。
- 只開放 `/v1`。Access log 裡 cliproxyapi 只有 `/v1/*` 的請求。`/v1beta`（Gemini 原生格式）等到有用戶端需要時再加。
- new-api 的環境變數：`TRUSTED_PROXIES=192.168.90.254`，這是 Traefik 在 `t3_proxy` 上的固定 IP。`SESSION_COOKIE_SECURE=true`。`SESSION_COOKIE_TRUSTED_URL=https://llm.${DOMAINNAME_1}`。`SESSION_SECRET` 放在 `env_file: secrets/new-api.env`，做法與 `pat.env` 相同。
- `TraefikHighLatency` 告警要排除 `new-api-svc@docker`，理由與排除 `cli-proxy-api-svc@docker` 相同。LLM 請求的 p50 就超過 5 秒。

### API key 的管理者

| Key | 簽發者 | 存放位置 | 使用者 |
|-----|--------|----------|--------|
| 用戶端 token，每個用戶端一把 | operator 以 new-api root 帳號在 UI 簽發 | 用戶端自己的設定 | pi agent、AI Server、tailnet 裝置 |
| verify token | operator 在 new-api 簽發 | `secrets/new-api-verify-token` | `verify.sh` |
| new-api 呼叫 cliproxyapi 的 key | operator 在 cliproxyapi 新增一個專用的 `api-keys` 項目 | `secrets/cli-proxy-api-config.yaml`，以及 new-api 的 `cliproxyapi` channel | new-api |
| Strata key | AI Server | new-api 的 `strata` channel，以及 PR6 新增的 `secrets/strata-api-key`。PR6 從 cliproxyapi 設定移除 | new-api、`verify.sh strata` |
| ASR key | AI Server | new-api 的 `asr` channel | new-api |
| new-api root 密碼 | operator 在首次 setup 設定 | operator 的密碼管理工具 | operator |
| `SESSION_SECRET` | `openssl rand -hex 32` | `secrets/new-api.env` | new-api |

- 首次 setup 要啟用 `SelfUseModeEnabled`。啟用後，沒有設定價格的模型也可以呼叫。原型以這個模式呼叫了雲端模型與本地模型，沒有設定任何價格。
- new-api 會記錄每個請求的 token、channel、prompt 與 completion token 數。operator 可以在 UI 查各用戶端的用量，也可以停用單一用戶端。
- Channel 以 UI 手動建立，並在 `docs/app/new-api.md` 記錄每個 channel 的設定值。不寫自動 provisioning 腳本。new-api 的管理 API 仍在 release candidate 階段，原型期間登入方式已經改成短效 access token。為只有 3 到 4 個 channel 的設定維護一個腳本，不划算。

### 原型發現的兩個陷阱

- new-api 預設會解析模型名稱的 `-low`、`-medium`、`-high` 後綴，把後綴轉成 reasoning effort，再把後綴截掉。cliproxyapi 的模型名稱（例如 `claude-sonnet-5-5-low`）因此會變成 `claude-sonnet-5-5`，cliproxyapi 回 `unknown provider`。修正方式是設定 `global.thinking_model_blacklist=["re:.*"]`。cliproxyapi 自己會處理這些後綴。設定後，`/v1/chat/completions` 和 `/v1/messages` 都回 `PONG`。
- new-api 會解析音訊長度來計費。wav、mp3、m4a、ogg 和 flac 都能正常轉發。webm 回 500，錯誤為 `count_token_failed: webm duration parsing requires full EBML parser`。瀏覽器 MediaRecorder 預設輸出 webm。

## PR1：部署 new-api

- [ ] 依賴：無。
- [ ] 檔案：見上方檔案表。
- [ ] 變更：新增 `compose/apps/new-api.yml`。服務設定如下：
  - `container_name: new-api`，image 為 `calciumion/new-api:${NEW_API_VERSION}`，`.env.example` 預設 `v1.0.0-rc.52`。目前 `latest` 也指向這個版本。
  - 接上 `t3_proxy` 網路，並套用 `no-new-privileges:true` 與 `restart: unless-stopped`。
  - 掛載 `${DATADIR}/new-api/data:/data` 與 `${DATADIR}/new-api/logs:/app/logs`。
  - 加上 `env_file: secrets/new-api.env`、上一節列出的環境變數，以及上游範例中以 `wget /api/status` 實作的 healthcheck。
  - 資源限制為 `memory: 512m`、`cpus: "1.0"`。
  - 套用上一節表格中的兩個 Traefik router。
- [ ] 變更：在 `docker-compose-app.yml` 加入 include，並在告警規則中排除 `new-api-svc@docker`。
- [ ] 變更：新增 `docs/app/new-api.md`，寫入架構、網路、資料掛載、認證、備份與操作指令，並更新 nav 與 `AGENTS.md` 的目錄樹。
- [ ] 一次性手動步驟：打開 `https://llm.novis.page`，通過 OAuth 後建立 root 帳號，並勾選自用模式。
- [ ] 結果：`https://llm.novis.page` 經 OAuth 後顯示 new-api 登入頁。`/v1/models` 沒有 key 時回 new-api 的 401 JSON。
- [ ] Unit：兩份 compose 的 `docker compose -f docker-compose-app.yml config --quiet` 與 `docker compose -f docker-compose-infrastructure.yml config --quiet` 都通過。`promtool check rules appdata/prometheus/rules/traefik-alerts.yml` 通過。
- [ ] Live：先執行 `S=.pi/skills/verify/scripts/verify.sh; eval "$($S init)"`，再執行以下檢查。
  - `$S doctor` 全部 `OK`，確認現有服務沒有被影響。
  - `$S route llm / internal` 回 303，`Location` 指向 `auth.novis.page/portals/main/signin`，body 不含 new-api 內容。
  - `$S route llm /v1/models internal` 回 401，body 是 new-api 的 JSON 錯誤，不是 Traefik 的 `404 page not found`。
  - `$S route llm /v1/models external` 回 404，確認外網入口沒有這個路由。
  - `$S router new-api-rtr@docker` 與 `$S router new-api-ui-rtr@docker` 都是 `enabled`，middleware 分別是 `chain-no-auth@file` 與 `chain-oauth@file`。
  - `$S dns llm` 回 `192.168.0.13`。`$S dns llm 100.99.167.18` 回 `100.99.167.18`。
  - `docker compose -f docker-compose-app.yml ps new-api` 顯示 `healthy`。
- [ ] Perf：指標是 new-api 閒置時的記憶體。Probe 是 `$S prom 'container_memory_working_set_bytes{name="new-api"}'`，在部署 10 分鐘後查詢。這是新服務，沒有 trunk baseline。超過 300 MiB 判定失敗。這個門檻是推估值，原型沒有量測記憶體。

## PR2：verify.sh 支援 new-api

- [ ] 依賴：PR1。
- [ ] 檔案：見上方檔案表。
- [ ] 變更：在 `verify.sh` 新增三個子命令，用法與現有的 `models`、`chat` 相同。三個子命令都走 `https://llm.novis.page`，key 以 `-H @<(...)` 傳入，不寫進 evidence 檔。
  - `newapi-models [--nokey]`
  - `newapi-chat <model> [--stream]`
  - `newapi-messages <model>`，走 Anthropic 格式的 `/v1/messages`。
- [ ] 變更：`doctor` 加入 `new-api` 容器狀態檢查，並檢查 `secrets/new-api-verify-token` 可讀取。新增 `features/new-api.md`，列出每個子命令的步驟與預期結果。
- [ ] 一次性手動步驟：在 new-api UI 建立名為 `verify` 的 token，存成 `secrets/new-api-verify-token`，權限設為 600。
- [ ] 結果：`$S newapi-models` 回 200，模型數為 0，因為還沒有 channel。
- [ ] Unit：`bash -n .pi/skills/verify/scripts/verify.sh` 通過。不帶參數執行時 exit 2，且用法訊息列出新子命令。執行 `grep -rlF "$(cat secrets/new-api-verify-token)" "$VERIFY_RUN" | wc -l` 輸出 0，確認 evidence 不含 key。
- [ ] Live：`$S doctor` 全部 `OK`。`$S newapi-models --nokey` 回 401。`$S newapi-models` 回 200。
- [ ] Perf：不適用。這個 PR 只改驗證工具，沒有改變任何請求路徑。

## PR3：雲端模型經 cliproxyapi

- [ ] 依賴：PR2。
- [ ] 檔案：`docs/app/new-api.md` 的 channel 表與設定值，以及 `docs/app/cliproxyapi.md` 的 key 清單。
- [ ] 變更：在 `secrets/cli-proxy-api-config.yaml` 的 `api-keys` 新增 new-api 專用的 key，然後執行 `docker compose -f docker-compose-app.yml up -d --force-recreate cli-proxy-api`。設定是以 Docker Secret 掛載，要重建容器才會生效。
- [ ] 變更：在 new-api 建立 channel `cliproxyapi`。
  - Channel 類型為 OpenAI，base URL 是 `http://cli-proxy-api:8317`，key 用上一步新增的專用 key。
  - 模型清單用 UI 的「抓取模型」功能從 cliproxyapi 取得，再移除 `qwen4-35b-a3b`。本地模型在 PR4 由 `strata` channel 提供。如果兩個 channel 都列同一個模型，new-api 會在兩者間分流。
- [ ] 變更：在 new-api 設定 `global.thinking_model_blacklist=["re:.*"]`。
- [ ] 結果：用戶端用 new-api token 可以呼叫所有 cliproxyapi 的雲端模型，模型名稱與 cliproxyapi 相同。
- [ ] Unit：不適用，repo diff 只有文件。
- [ ] Live：
  - `$S newapi-models` 的模型數等於 `$S models` 的模型數減 1。少掉的是 `qwen4-35b-a3b`。
  - `$S newapi-chat gpt-5.6-luna` 與 `$S newapi-chat gpt-5.6-luna --stream` 回 `PONG`，streaming 結尾有 `[DONE]`。
  - `$S newapi-chat claude-sonnet-5-5-low` 與 `$S newapi-messages claude-sonnet-5-5-low` 回 `PONG`。這兩項是後綴截斷的回歸測試。
  - `docker compose -f docker-compose-app.yml logs --since 5m cli-proxy-api` 顯示這些請求，來源 IP 是 new-api 在 `t3_proxy` 的 IP。
- [ ] Perf：指標是 10 次 streaming `PONG` 請求（`gpt-5.6-luna`，`max_tokens=400`）的總時間中位數。Baseline 是在同一時段經 `https://cliproxy.novis.page` 發出的相同請求。2026-12-13 trunk 的 7 次中位數是 1.04 秒，量測腳本是 `.pi/artifacts/new-api-proto/baseline.sh`。new-api 的中位數比 baseline 多 150 ms 以上判定失敗。不用首位元組時間，因為它只反映 header 何時送出，不反映模型何時產生第一個 token。

## PR4：本地 LLM 直連 AI Server

- [ ] 依賴：PR3。
- [ ] 檔案：`docs/app/new-api.md` 的 channel 表，以及 `docs/app/cliproxyapi.md` 的上游說明。
- [ ] 變更：在 new-api 建立 channel `strata`。
  - Channel 類型為 OpenAI，base URL 是 `http://192.168.0.160:11433`，key 是 Strata key。
  - 模型為 `qwen4-35b-a3b`，`model_mapping` 為 `{"qwen4-35b-a3b":"qwen4-35b-a3b-ud-q4_k_xl"}`。
- [ ] 結果：`qwen4-35b-a3b` 經 new-api 直接送到 AI Server，不經過 cliproxyapi。cliproxyapi 的 Strata 設定暫時保留，給還沒遷移的用戶端使用，PR6 才移除。
- [ ] Unit：不適用，repo diff 只有文件。
- [ ] Live：
  - `$S newapi-models` 中 `qwen4-35b-a3b` 只出現一次。
  - `$S newapi-chat qwen4-35b-a3b` 與 `$S newapi-chat qwen4-35b-a3b --stream` 回 `PONG`，streaming 結尾有 `[DONE]`。
  - 執行 `docker compose -f docker-compose-app.yml logs --since 5m cli-proxy-api | grep -c qwen4`，結果為 0。
  - `$S strata` 回 200，確認上游本身正常。
- [ ] Perf：指標是 10 次 streaming `PONG` 請求（`qwen4-35b-a3b`，`max_tokens=400`）的總時間中位數。Baseline 是在同一時段直連 `http://192.168.0.160:11433` 的相同請求。2026-12-13 trunk 的 7 次中位數是 0.24 秒。new-api 的中位數比 baseline 多 100 ms 以上判定失敗。首位元組時間不能用，因為 Strata 在 3 ms 內就送出 header，那時還沒有產生任何 token。總時間會隨 reasoning 長度變動，所以 baseline 和新路徑要在同一時段交錯量測。

## PR5：用戶端遷移到 new-api

- [ ] 依賴：PR4。
- [ ] 檔案：`docs/app/new-api.md` 的用戶端表。表中記錄用戶端名稱、所在主機與 token 名稱，不記錄 key。`docs/app/cliproxyapi.md` 註明 API 入口即將移除。
- [ ] 變更：在 new-api 為每個用戶端各建一把 token，再把用戶端的 base URL 改成 `https://llm.novis.page/v1`。Access log 中直連 cliproxyapi 的來源如下：
  - 主機本身 `192.168.0.13`：`~/.pi/agent/models.json` 中有 2 處引用 cliproxy。主機上其他 agent 的設定也要一併檢查。
  - AI Server `192.168.0.160`：38 筆請求。
  - Tailnet 裝置 `100.112.109.18` 和 `100.99.167.18`。
- [ ] 結果：用戶端只連 new-api。每個用戶端在 new-api 都有自己的用量紀錄。
- [ ] Unit：不適用。
- [ ] Live：
  - 每個用戶端各發一個真實請求後，new-api UI 的使用紀錄要顯示該用戶端的 token 名稱。
  - `$S prom 'sum(increase(traefik_router_requests_total{router="new-api-rtr@docker"}[1h]))'` 大於 0。
  - 遷移完成 24 小時後，`$S prom 'sum(increase(traefik_router_requests_total{router="cli-proxy-api-rtr@docker"}[24h]))'` 為 0。new-api 走 Docker 內部網路呼叫 cliproxyapi，不經過 Traefik。所以 `cli-proxy-api-rtr` 上的任何流量都來自還沒遷移的用戶端。
- [ ] Perf：沿用 PR3 和 PR4 的量測。這個 PR 沒有新增請求路徑。

## PR6：移除 cliproxyapi 的用戶端入口

- [ ] 依賴：PR5，而且 `sum(increase(traefik_router_requests_total{router="cli-proxy-api-rtr@docker"}[7d]))` 為 0。2026-12-13 的值是 1145。
- [ ] 檔案：見上方檔案表。
- [ ] 變更：
  - 從 `compose/apps/cliproxyapi.yml` 刪除 `cli-proxy-api-rtr` 的 labels，保留管理頁 router 與 service。
  - 從 `secrets/cli-proxy-api-config.yaml` 刪除舊的共用 `api-keys` 項目與 `openai-compatibility` 的 Strata 區塊，然後重建 `cli-proxy-api`。
  - 把 `verify.sh` 的 `models` 與 `chat` 改成經 new-api。`strata` 改讀新增的 `secrets/strata-api-key`，權限設為 600。同時更新 `SKILL.md` 與 `features/cliproxyapi.md`。
- [ ] 結果：cliproxyapi 只能從 Docker 網路內部存取，只接受 new-api 的 key。Strata key 只存在 new-api。
- [ ] Unit：`docker compose -f docker-compose-app.yml config --quiet` 通過。`bash -n verify.sh` 通過。
- [ ] Live：
  - `$S route cliproxy /v1/models internal` 回 404。
  - `$S route cliproxyapi / internal` 仍回 303 到 OAuth。
  - `$S newapi-chat gpt-5.6-luna`、`$S newapi-chat qwen4-35b-a3b` 與 `$S newapi-messages claude-sonnet-5-5-low` 都回 `PONG`。
  - `$S doctor` 全部 `OK`。
- [ ] Perf：重跑 PR3 的量測，baseline 是 PR3 的結果。中位數變慢超過 150 ms 判定失敗。

## PR7：ASR channel（已 merge，#14）

- [ ] 依賴：PR2，而且 AI Server 已部署 OpenAI 相容的 `/v1/audio/transcriptions`。
- [ ] 檔案：見上方檔案表。
- [ ] 變更：新增 `verify.sh newapi-audio <model> [format]`。這個子命令在執行時用 Python `wave` 產生 2 秒的 16 kHz wav，需要其他格式時用 ffmpeg 轉檔，repo 不放二進位 fixture。在 new-api 建立 channel `asr`，類型為 OpenAI，base URL 指向 AI Server 的 ASR 埠，並用 `model_mapping` 指定對外的模型名稱。
- [ ] 結果：用戶端用 new-api token 呼叫 `https://llm.novis.page/v1/audio/transcriptions`。
- [ ] Unit：`bash -n verify.sh` 通過。
- [ ] Live：
  - `$S newapi-audio <model> wav` 與 `$S newapi-audio <model> mp3` 回 200，JSON 中有 `text`。
  - `$S newapi-audio <model> webm` 的結果寫進文件。原型的結果是 500 `count_token_failed`。如果結果仍是 500，文件要註明用戶端必須先轉成其他格式再上傳。
- [ ] Perf：指標是 10 次 2 秒 wav 轉寫請求的總時間中位數。Baseline 是同一時段直連 ASR 的相同請求。多 200 ms 以上判定失敗。

## 尚未驗證的項目

- Traefik OAuth 後面的 new-api UI 尚未驗證。原型沒有掛 Traefik router，所以 `SESSION_COOKIE_SECURE=true`、OriginGuard 與 OAuth cookie 是否能一起運作，要到 PR1 才知道。
- `/v1/messages` 經 OpenAI 類型的 channel 時，new-api 會先把 Anthropic 格式轉成 Chat Completions，再送給 cliproxyapi。純文字請求已驗證可行。tool use、thinking block 和 `cache_control` 經過轉換後是否保留，尚未驗證。如果 PR5 遷移 Claude Code 這類用戶端時發現問題，就為 `claude-*` 模型另建一個 Anthropic 類型的 channel，指向 cliproxyapi，讓請求以原格式送出。
- `v1.0.0-rc.52` 是 release candidate。原型期間，管理 API 的登入方式已改成短效 access token。升級可能改變 UI 或設定鍵名。
- PR7 已用真實 ASR 服務驗證。結果見 `docs/app/new-api.md` 的 `LocalASR` 一節。
