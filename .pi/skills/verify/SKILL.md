---
name: verify
description: >
  Read-only verification of the live home server gateway in /opt/docker and the
  LAN ASR service on desktop (192.168.0.160:8000): Traefik routes and middleware
  chains (OAuth / no-auth), CLIProxyAPI /v1/models and chat completions (cloud
  models and the local model on AI Server 192.168.0.160), the new-api gateway at
  llm.<domain> (/v1/models, chat, streaming, /v1/messages), Pi-hole /
  tailscale-dns internal DNS, and the SenseVoiceSmall + ChineseErrorCorrector4 +
  OpenCC ASR API. Use after changing Traefik labels or rules, cliproxyapi
  config, Pi-hole DNS settings, ASR/corrector/OpenCC config, or whenever asked
  to prove a route, chain, DNS answer, LLM endpoint, or ASR pipeline works.
  Drives the real services with curl, dig, docker compose config/ps/logs, the
  Traefik API, and Prometheus queries.
---

# verify：唯讀驅動正在運行的 home server

這台主機是正式環境，沒有隔離副本。本 skill 只觀察，不改變任何服務。

## 硬性邊界

允許：

- `curl` 經 Traefik 內網 HTTPS 路由（`websecure-internal` 443）、外網入口 444 的負向測試、Traefik API `127.0.0.1:${TRAEFIK_PORT}/api`。
- `POST /v1/chat/completions` 到 cliproxy，以及 `POST /v1/chat/completions`、`POST /v1/messages` 到 new-api（使用者已同意，屬正常 API 使用）。
- `GET /health`、`/v1/models` 與 `POST /v1/audio/transcriptions`、`/v1/correct` 到 `desktop` ASR 服務（`http://192.168.0.160:8000`），以及 `ssh desktop docker logs funasr-api` 唯讀查詢。
- `dig` 對 `127.0.0.1`、`${LAN_IP}`、`${TAILSCALE_DNS_IP}`。
- `docker compose ... config --quiet` / `ps` / `logs`、`docker inspect`。
- Prometheus HTTP API 的 `/api/v1/query`。

禁止（未經使用者明確同意）：

- `docker compose up/down/restart/pull/rm`、`docker restart/stop/kill/exec`。
- 編輯 `appdata/traefik/rules/`（Traefik 會 watch 並立即套用）、`secrets/`、`${DATADIR}/` 下任何檔案。
- Pi-hole 管理 API 寫入、gravity 更新、`pihole` CLI。
- 壓力測試或 rate-limit 爆量測試。
- 把 API key、`docker compose config` 的完整輸出（含已插值的密碼）寫進 evidence 或對話。

驗證需要上述任一禁止動作時，停下來回報缺少的前置條件並詢問使用者。

## Launch

沒有 launch。所有服務由使用者以 Compose 常駐管理，本 skill 不啟動也不停止任何容器。「ready」的定義就是 Doctor 全部 `OK`。

每次驗證先建立 evidence 目錄：

```bash
cd /opt/docker
S=.pi/skills/verify/scripts/verify.sh
eval "$($S init)"     # 設定 VERIFY_RUN=/opt/docker/.pi/artifacts/verify/<YYYYmmdd-HHMMSS>
```

## Doctor

```bash
$S doctor             # 全部 OK 才 exit 0
```

檢查項目：8 個容器（socket-proxy、traefik、oauth、pihole、cli-proxy-api、new-api、tailscale-dns、prometheus）為 running 且非 unhealthy；traefik 執行中映像與 compose 定義一致；Traefik API 可達且 router / middleware errors 為 0；兩份 compose `config --quiet` 通過；Pi-hole 把 `traefik.${DOMAINNAME_1}` 解析到 `${LAN_IP}`；`*.${DOMAINNAME_1}` 憑證剩餘超過 7 天；cliproxy API key 與 `secrets/new-api-verify-token` 可讀；Prometheus 能查到 `up{job="traefik"}=1`。

任何結果異常時先重跑 doctor。出現 `FAIL` 就回報該行，不要繼續驅動，也不要自行修復。

## Drive

所有驅動都透過 `scripts/verify.sh`。功能腳本見 [`features/README.md`](features/README.md)，每個功能檔列出完整步驟與預期結果。

| 子命令 | 作用 |
|--------|------|
| `route <host> [path] [internal\|external\|tailscale\|http]` | 經指定入口 GET，印出 status、redirect、安全標頭數（x/6）並存 headers/body |
| `router <name@provider>` | Traefik API 單一 router（rule、entryPoints、middlewares、status） |
| `routers` | 所有非 internal router 與其 middlewares 表 |
| `dns <name> [server] [type]` | dig 一次，印出 status 與答案 |
| `models [--nokey]` | cliproxy `/v1/models`，依 `owned_by` 統計 |
| `chat <model> [--stream]` | cliproxy chat completion，prompt 固定為 `Reply with exactly: PONG` |
| `newapi-models [--nokey]` | new-api `https://llm.${DOMAINNAME_1}/v1/models`，依 `owned_by` 統計（無 channel 時印 `0 models`） |
| `newapi-chat <model> [--stream]` | new-api chat completion，prompt 同 `chat`；key 來自 `secrets/new-api-verify-token` |
| `newapi-messages <model>` | new-api Anthropic 格式 `/v1/messages`，印出 type、content、stop、error |
| `strata` | 直接查 AI Server `192.168.0.160:11433/v1/models`，區分上游故障與 proxy 故障 |
| `prom '<promql>'` | Prometheus instant query |
| `compose` | 相關服務 `docker compose ps` |
| `asr-health` | `desktop` ASR 服務 `/health` 與 `/v1/models`（SenseVoice、corrector、OpenCC 狀態） |
| `asr-transcribe [wav] [--correct] [--verbose]` | `POST /v1/audio/transcriptions`（預設下載 FunASR 樣本音檔到 `$VERIFY_RUN`） |
| `asr-correct <text>` | `POST /v1/correct` 直接測試簡體糾錯模型 |
| `asr-logs [lines]` | 透過 `ssh desktop` 唯讀檢查 `funasr-api` 的 `[asr]`/`[correct]`/`[opencc]` 分層 log |

`<host>` 可寫子網域標籤（`cliproxy`）、`@`（apex）或完整 FQDN。網域、LAN IP、Tailscale IP、Traefik port 由 `.env` 讀取（不 source）。

## Evidence

- 位置：`$VERIFY_RUN`，即 `/opt/docker/.pi/artifacts/verify/<run-id>/`（已被 `.gitignore` 的 `.pi/artifacts/` 排除）。
- 每個子命令寫 `<HHMMSS-mmm>-<label>.*` 並在 `log.tsv` 追加一行（時間、動作、結果）。
- 證明標準：
  - 走真實使用者路徑：經 Traefik 主機名稱與 443，不直連容器 port（`strata` 只用來定位上游，不能當 cliproxy 的證明）。
  - 同時記錄動作與結果：request body、response headers/body、status code。
  - 驗證副作用：Traefik router 指標以 `prom` 查詢前後差值（scrape 間隔造成延遲，等 30 秒再查）。
  - OAuth 保護的證明是「未登入時拿到 303 到 `auth.${DOMAINNAME_1}/portals/main/signin` 且 body 不含後端內容」。本 skill 沒有登入後的瀏覽器 session，不宣稱驗證過登入後的頁面。
- Evidence 不得含 API key。腳本以 `-H @<(...)` 傳 key，不寫入檔案也不出現在 process args。

## Cleanup

本 skill 不建立任何 instance，沒有東西要停止。Cleanup 只有：

```bash
unset VERIFY_RUN
```

不要刪除 `$VERIFY_RUN`，那是證據。舊 run 目錄由使用者決定是否清除。

## Helpers

- `scripts/verify.sh`：唯一的 helper，可執行。不帶參數執行會印出用法並 exit 2。需要 `curl`、`dig`、`jq`、`openssl`、`python3`（含 PyYAML）、`docker`，以及讀取 `secrets/cli-proxy-api-config.yaml` 與 `secrets/new-api-verify-token` 的權限。可用 `VERIFY_DOCKERDIR` 覆寫專案根目錄（預設由腳本路徑推得）。
