# new-api

[new-api](https://github.com/QuantumNous/new-api) 是這台 home server 的 LLM gateway。用戶端只連 new-api，它再轉送到各個上游。設計背景與 PR 順序見 [new-api gateway 計畫](../plans/2026-12-13-new-api-gateway.md)。

## 架構

```
API Client ─HTTPS + new-api token─▶ Traefik (`websecure-internal`, /v1)
Browser ────HTTPS + OAuth ────────▶ Traefik (`websecure-internal`, 其他路徑)
                                     └▶ new-api (port 3000)
                                          ├─ data: ${DATADIR}/new-api/data（SQLite：one-api.db）
                                          ├─ logs: ${DATADIR}/new-api/logs
                                          └─ channels ─▶ 見下方「Channel」
```

| 容器 | Host | 網路 | 直接對外埠 |
|------|------|------|------------|
| `new-api` | `llm.${DOMAINNAME_1}` | `t3_proxy` | 無 |

資料庫使用 SQLite，沒有設定 `SQL_DSN` 與 `REDIS_CONN_STRING`，所以不需要 PostgreSQL 或 Redis。單一節點、低流量，不需要多節點元件。

## 認證

| Router | 規則 | Middleware | 認證 |
|--------|------|------------|------|
| `new-api-rtr` | ``Host(`llm.${DOMAINNAME_1}`) && PathPrefix(`/v1`)``，`priority=100` | `chain-no-auth@file` | new-api token（`Authorization: Bearer sk-...` 或 `x-api-key`） |
| `new-api-ui-rtr` | ``Host(`llm.${DOMAINNAME_1}`)``，`priority=10` | `chain-oauth@file` | Traefik OAuth，再用 new-api root 帳號登入 |

- API 路由不經 OAuth，因為 API 用戶端無法走瀏覽器登入。沒有 key 或 key 錯誤時，new-api 回 401 JSON。
- API 路由不能加 `middlewares-buffering`，否則 SSE streaming 會失效。
- 只開放 `/v1`。`/v1beta` 等到有用戶端需要時再加。
- 只掛 `websecure-internal`，不開放外網。DNS 已由 Pi-hole 與 tailscale-dns 的 wildcard 涵蓋。
- `SESSION_SECRET` 在 `secrets/new-api.env`（見 `secrets/README.md`）。`TRUSTED_PROXIES=192.168.90.254` 是 Traefik 在 `t3_proxy` 的固定 IP。

## 資料掛載

| 主機路徑 | 容器路徑 | 內容 |
|----------|----------|------|
| `${DATADIR}/new-api/data` | `/data` | SQLite 資料庫 `one-api.db`（含 `-wal`、`-shm`） |
| `${DATADIR}/new-api/logs` | `/app/logs` | new-api 日誌 |

## 初次部署

1. 建立執行時資料目錄：

   ```bash
   mkdir -p "${DATADIR}/new-api/data" "${DATADIR}/new-api/logs"
   ```

2. 建立 `secrets/new-api.env`：

   ```bash
   echo "SESSION_SECRET=$(openssl rand -hex 32)" > secrets/new-api.env
   chmod 600 secrets/new-api.env
   ```

3. 啟動服務：

   ```bash
   docker compose -f docker-compose-app.yml up -d new-api
   ```

4. 開啟 `https://llm.${DOMAINNAME_1}`，通過 Traefik OAuth 後建立 root 帳號。
5. 在系統設定啟用自用模式（`SelfUseModeEnabled`）。啟用後，沒有設定價格的模型也可以呼叫。
6. 在 UI 為每個用戶端各簽發一把 token。

## Channel

| Channel | 類型 | 上游 | 狀態 |
|---------|------|------|------|
| `cliproxyapi` | OpenAI（type 1） | `http://cli-proxy-api:8317` | 已建立（id 1），group `default` |
| `strata` | OpenAI（type 1） | `http://192.168.0.160:11433` | 已建立（id 2），group `default` |
| `LocalASR` | OpenAI（type 1） | `http://192.168.0.160:8000` | 已建立（id 3），group `default` |
| `idlab-vllm` | OpenAI（type 1） | `http://100.83.39.100:11432` | 已建立（id 4），group `default` |

Channel 以 UI 手動建立。每個 channel 建立後，請把設定值補到這張表。

### `cliproxyapi`

- Key：`secrets/cli-proxy-api-config.yaml` 中 `api-keys` 以 `newapi-` 開頭的那一把。這把 key 只給 new-api 使用。
- 模型：在 UI 用「抓取模型」從 cliproxyapi 取得，再移除 `qwen4-35b-a3b`。`qwen4-35b-a3b` 由 `strata` channel 提供。如果兩個 channel 列出同一個模型，new-api 會在兩者間分流。
- cliproxyapi 新增帳號或模型後，要在這個 channel 重新抓取模型，new-api 才會列出新模型。

### `strata`

- Key：Strata 的 API key，與 `secrets/cli-proxy-api-config.yaml` 的 `openai-compatibility` 區塊相同。
- 模型：`qwen4-35b-a3b`。`model_mapping` 為 `{"qwen4-35b-a3b": "qwen4-35b-a3b-ud-q4_k_xl"}`，用戶端沿用原本的模型名稱。
- Strata 不看請求中的模型名稱，一律用目前載入的模型回答。2026-12-13 載入的是 `qwen4-35b-a3b-gsq-rco-iq3_xxs`，回應的 `model` 欄位也是這個名稱。經 cliproxyapi 呼叫時結果相同。
- 請求不經過 cliproxyapi。

### `LocalASR`

- 上游是 AI Server 的 FunASR 服務，提供 OpenAI 相容的 `POST /v1/audio/transcriptions`。
- Key：填 `none`。ASR 只綁 LAN IP，不需要認證，也不檢查 `Authorization` header。new-api 要求 key 欄位不可空白。
- 模型：`sensevoice`（ASR 加 OpenCC `s2twp`，輸出繁體中文）與 `sensevoice-correct`（中間多一步錯字校正，每句約多 5 秒）。對外名稱與上游相同，不需要 `model_mapping`。
- 用戶端用 new-api token 呼叫 `https://llm.${DOMAINNAME_1}/v1/audio/transcriptions`，multipart 欄位為 `file` 與 `model`。
- 音訊格式：wav、mp3、m4a 回 200。webm 回 500 `count_token_failed`，因為 new-api 無法解析 webm 長度。瀏覽器 MediaRecorder 預設輸出 webm，這類用戶端要先轉成其他格式再上傳。iPhone 捷徑「錄製音訊」輸出 m4a，可以直接上傳。
- UI 的「測試」按鈕對這個 channel 一定顯示失敗：它送的是 `/v1/chat/completions`，ASR 沒有這個端點，回 404 `{"detail":"Not Found"}`。這不影響轉寫，也不會停用 channel。檢查這個 channel 請用 `verify.sh newapi-audio sensevoice`。
- 延遲：2026-12-13 以 2 秒 wav 各測 10 次，直連 ASR 中位數 0.131 秒，經 new-api 中位數 0.173 秒，多 42 ms。

## 系統設定

| 設定 | 值 | 原因 |
|------|----|------|
| 自用模式（`SelfUseModeEnabled`） | 開啟 | 沒有設定價格的模型也可以呼叫 |
| `global.thinking_model_blacklist` | `["re:.*"]` | new-api 預設把模型名稱結尾的 `-low`、`-medium`、`-high` 轉成 reasoning effort 並刪掉後綴，`claude-sonnet-5-5-low` 會變成 `claude-sonnet-5-5`，cliproxyapi 回 `unknown provider`。cliproxyapi 自己處理這些後綴 |

`global.thinking_model_blacklist` 在 UI 的「系統設定」中設定。

## 常用指令

```bash
# 查看狀態與日誌
docker compose -f docker-compose-app.yml ps new-api
docker compose -f docker-compose-app.yml logs -f new-api

# 更新映像（先在 .env 調整 NEW_API_VERSION）
docker compose -f docker-compose-app.yml pull new-api
docker compose -f docker-compose-app.yml up -d new-api
```

## 備份

`${DATADIR}/new-api/data/` 的 `one-api.db`、`one-api.db-wal`、`one-api.db-shm` 含各 channel 的上游 key（明文）、用戶端 token 與 root 密碼雜湊。請當成 secret 處理，權限與備份位置比照 `secrets/`。

SQLite 使用 WAL 模式，備份請先停止容器再複製整個 `data/` 目錄：

```bash
docker compose -f docker-compose-app.yml stop new-api
cp -a "${DATADIR}/new-api/data" <backup-dir>/new-api-data
docker compose -f docker-compose-app.yml start new-api
```

另外備份 `secrets/new-api.env`。日誌可依保留需求選擇備份。
