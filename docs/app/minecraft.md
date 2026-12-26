# Minecraft Java Edition 伺服器

採 **Velocity Proxy + PicoLimbo + Fabric Backend** 架構（另有 `autostopper-docker` 供隨需啟停後端）（Minecraft `26.4` / Java 25）：

- 玩家連線（TCP `25565`）由 Traefik 轉發至 Velocity，由 [LibreLogin Next](https://modrinth.com/plugin/librelogin-next) 處理正版自動登入與離線帳號驗證。
- 未完成登入的離線玩家會先進入輕量等待區 `minecraft-limbo`（[PicoLimbo](https://github.com/Quozul/PicoLimbo)），驗證通過後再以 Velocity Modern Forwarding 轉送至 Fabric 後端。
- Fabric 後端維持 `online-mode=false`，由 [FabricProxy-Lite](https://modrinth.com/mod/fabricproxy-lite) 驗證 forwarding secret，並以 [Mc2Discord](https://modrinth.com/mod/mc2discord) 強制 Discord 帳號綁定取代傳統白名單。
- Simple Voice Chat 統一走 UDP `25565`（與遊戲同埠），由 Traefik 轉發至 Velocity `25577/udp` 再轉送到後端。

## 架構

```
玩家 (TCP 25565) ─▶ Traefik ─▶ minecraft-velocity (25577/tcp, LibreLogin Next)
語音 (UDP 25565) ─▶ Traefik ─▶ minecraft-velocity (25577/udp, voicechat plugin)
                                  │
                                  ├─ 未登入 ──▶ minecraft-limbo (PicoLimbo, 25565/tcp)
                                  │             [network: minecraft_internal]
                                  │
                                  └─ 已登入 ──▶ minecraft (Fabric 26.4, online-mode=false)
                                                [network: minecraft_internal + default]
```

| 容器 | 角色 | 對外埠 | 加入網路 | 資源上限 |
|------|------|--------|----------|----------|
| `minecraft-velocity` | 玩家入口、LibreLogin Next 混合驗證、MiniMOTD、語音代理 | TCP/UDP `25565`（經 Traefik） | `t3_proxy`、`minecraft_internal` | `1024m` / `1.0` CPU |
| `minecraft-limbo` | 離線玩家登入等待區（PicoLimbo） | 不對外暴露 | `minecraft_internal` | `128m` / `0.5` CPU |
| `autostopper-docker` | 只允許查詢與啟停 `minecraft` 容器的 Docker API proxy | 不對外暴露 | `autostopper_internal` | `64m` / `0.25` CPU |
| `minecraft` | Fabric 26.4 後端、Distant Horizons、Mc2Discord、語音終端 | 不對外暴露 | `default`、`minecraft_internal` | `4608m` / `4.0` CPU |

`minecraft_internal` 設為 `internal: true`，後端與 Limbo 皆不加入 `t3_proxy`。後端僅額外掛 `default` bridge 供啟動時下載 Fabric/Modrinth 模組與 Mc2Discord 連線 Discord API（無 `ports:` 映射）。

## 環境變數（.env）

### 後端 Fabric

| 變數 | 說明 | 預設 |
|------|------|------|
| `MINECRAFT_VERSION` | Minecraft 版本 | `26.4` |
| `MINECRAFT_TYPE` | 伺服器類型 | `FABRIC` |
| `MINECRAFT_MEMORY` | JVM Heap 大小 | `3G` |
| `MINECRAFT_SSD_DATADIR` | 系統碟 SSD 運行資料目錄（世界、DH SQLite、設定、mods） | `/home/novis/ssd-data/minecraft` |
| `MINECRAFT_DATA_SUBDIR` | Minecraft 資料子目錄（同時對應 SSD 運行目錄與 RAID1 備份目錄） | `26.4` |
| `MINECRAFT_IMAGE_TAG` | `itzg/minecraft-server` 映像標籤 | `java25` |
| `MINECRAFT_MODRINTH_MODS` | Fabric 模組清單（逗號分隔；**務必包含 `fabricproxy-lite`**） | 見 `compose/apps/minecraft.yml` |
| `MINECRAFT_JVM_XX_OPTS` | G1GC 調校參數（針對 4C/8T + Java 25 + 3G Heap） | 見 `compose/apps/minecraft.yml` |
| `MINECRAFT_MEMORY_LIMIT` | compose 記憶體上限（Heap + Off-heap 緩衝） | `4608m` |
| `MINECRAFT_CPU_LIMIT` | compose CPU 上限 | `4.0` |

> 後端的 `ONLINE_MODE` 與 `ENFORCE_SECURE_PROFILE` 由 compose 強制設為 `FALSE`，每次啟動會覆寫 `server.properties`，請勿手動改回 `true`。

### Velocity Proxy 與 PicoLimbo

| 變數 | 說明 | 預設 |
|------|------|------|
| `VELOCITY_IMAGE_TAG` | `itzg/mc-proxy` 映像標籤 | `java25` |
| `VELOCITY_VERSION` | Velocity 版本 | `latest` |
| `VELOCITY_MEMORY` | JVM Heap 大小 | `512M` |
| `VELOCITY_MODRINTH_MC_VERSION` | Velocity Modrinth plugin 篩選版本 | `26.3` |
| `VELOCITY_MODRINTH_PLUGINS` | Velocity 端 Modrinth plugin 清單 | `minimotd,simple-voice-chat:alpha,packetevents,luckperms,autostopper:3.0.1` |
| `VELOCITY_MEMORY_LIMIT` | compose 記憶體上限 | `1024m` |
| `VELOCITY_CPU_LIMIT` | compose CPU 上限 | `1.0` |
| `PICOLIMBO_IMAGE_TAG` | `ghcr.io/quozul/picolimbo` 映像標籤 | `v1.16.1-mc26.4.1` |

## Forwarding Secret（三端共用）

Velocity、PicoLimbo 與 FabricProxy-Lite 共用同一個 secret：

```bash
openssl rand -hex 24 | tr -d '\n' > /opt/docker/secrets/velocity_forwarding_secret
chmod 600 /opt/docker/secrets/velocity_forwarding_secret
```

> 必須用 `tr -d '\n'` 去掉尾端換行，否則會出現 `Mismatched secret` 拒連。

三端套用位置：

1. **Velocity**：bind mount `${DOCKERDIR}/secrets/velocity_forwarding_secret:/server/forwarding.secret`（不可改用 Docker Secret，因 `itzg/mc-proxy` init 會執行 `chown`）。
2. **PicoLimbo**：`${DATADIR}/velocity/picolimbo/server.toml` 內的 `[forwarding]` `method = "MODERN"` + `secret`（檔案權限設為 `600`）。
3. **FabricProxy-Lite**：`${MINECRAFT_SSD_DATADIR}/26.4/config/FabricProxy-Lite.toml`（`hackOnlineMode = false`、`hackEarlySend = true`、`secret`）。

## 設定檔位置

| 設定檔 | 路徑 | 是否版控 |
|--------|------|----------|
| Velocity 主設定 | `appdata/velocity/velocity.toml` | ✅ |
| AutoStopper 設定 | `appdata/velocity/autostopper.yml` | ✅ |
| Forwarding secret | `secrets/velocity_forwarding_secret` | ❌（`chmod 600`） |
| Discord Bot token | `secrets/minecraft_discord_bot` | ❌（`chmod 600`） |
| LibreLogin Next 設定與資料庫 | `${DATADIR}/velocity/plugins/librelogin/{config.conf,messages.conf,user-data.db}` | ❌（`chmod 600`） |
| PicoLimbo 設定 | `${DATADIR}/velocity/picolimbo/server.toml` | ❌（含 secret，`chmod 600`） |
| MiniMOTD 設定 | `${DATADIR}/velocity/plugins/minimotd-velocity/main.conf` + `icons/` | ❌ |
| Simple Voice Chat proxy 設定 | `${DATADIR}/velocity/plugins/voicechat/voicechat-proxy.properties` | ❌ |
| FabricProxy-Lite 設定 | `${MINECRAFT_SSD_DATADIR}/26.4/config/FabricProxy-Lite.toml` | ❌（含 secret） |
| Distant Horizons 設定 | `${MINECRAFT_SSD_DATADIR}/26.4/config/DistantHorizons.toml` | ❌ |
| Mc2Discord 設定與綁定清單 | `${MINECRAFT_SSD_DATADIR}/26.4/config/mc2discord.toml`、`m2d-linked-players.json` | ❌ |

## 閒置關服與喚醒

- [AutoStopper](https://modrinth.com/plugin/autostopper) 在後端沒有玩家約 5 分鐘後停止 `minecraft` 容器，有玩家連入時再啟動（約 60 秒）。設定在 `appdata/velocity/autostopper.yml`。
- [velocity-limbo-wait](https://github.com/novis10813/velocity-limbo-wait) 讓玩家在啟動期間停在 `limbo` 並顯示提示，避免 client 逾時。
- `velocity-limbo-wait` 與 `LibreLoginNext` 一樣手動放置 jar：從 [Releases](https://github.com/novis10813/velocity-limbo-wait/releases) 下載到 `${DATADIR}/velocity/plugins/`，刪除舊版後重啟 `minecraft-velocity`。
- `minecraft` 的 `restart` 為 `"no"`：後端當掉或主機重開後，要等下一位玩家連入才會啟動。關服期間 Mc2Discord bot 離線。
- `docker compose up -d` 會把已關閉的後端重新開啟。

## 混合驗證與 Discord 綁定

- **Velocity**：`online-mode = false`、`force-key-authentication = false`、`try = ["limbo"]`，認證交由手動放置的 `LibreLoginNext-0.26.6.jar` 搭配 `PacketEvents`、`LuckPerms` 與 `minecraft-limbo`。
- **IP 限制注意**：Traefik TCP 路由未啟用 PROXY protocol，Velocity 看到的玩家來源 IP 皆為 Traefik 內部閘道（`192.168.90.254`），因此 `librelogin/config.conf` 的 `ip-limit` 必須維持 `-1`，否則會誤擋其他玩家註冊。密碼最短長度設為 `minimum-password-length=8`。
- **Discord 強制綁定**：後端 `white-list=false`，改由 Mc2Discord（`force_link = true`）要求玩家先在 Discord 綁定帳號並自動授予身分組。

## Distant Horizons 調校

`${MINECRAFT_SSD_DATADIR}/26.4/config/DistantHorizons.toml` 已調降背景 LOD 生成與傳輸負載，避免長時間佔滿 CPU 或拖慢多人連線：

- `numberOfThreads = 1`、`threadRunTimeRatio = "0.5"`、`threadPriority = 3`
- `maxGenerationRequestDistance = 1024`、`maxSyncOnLoadRequestDistance = 1536`
- `generationRequestRateLimit = 10`、`syncOnLoadRateLimit = 25`
- `playerBandwidthLimit = 250`、`globalBandwidthLimit = 400`、`enableAdaptiveTransferSpeed = true`

## Simple Voice Chat（單埠 25565）

- 對外僅開 `25565/tcp` 與 `25565/udp`（見 `compose/infrastructure/traefik.yml`）。
- Traefik `voicechat` entrypoint 監聽 `:25565/udp`，轉發至 `minecraft-velocity:25577/udp`。
- Velocity 端 `voicechat-proxy.properties` 維持 `port=-1`（沿用 `25577`）或 `port=25577`。

## 備份

世界備份由伺服器端模組 [Just Enough Backups (JEB)](https://modrinth.com/mod/justenoughbackups-jeb)（`justenoughbackups-jeb`）在 Fabric 內建排程執行，確保區塊寫入一致性，不納入 `restic-backup`。

- 運行世界位於系統碟 SSD（`${MINECRAFT_SSD_DATADIR}/26.4/`）；`/data/backups` 單獨 bind mount 到 RAID1（`${DATADIR}/minecraft/26.4/backups/`）。
- 採增量備份（每 60 分鐘 `PARTIAL`、每 360 分鐘 `FULL` 基線，單執行緒、Deflate level 3），並於 `excludedPaths` 排除三個維度的 `DistantHorizons.sqlite`（LOD 可重算），避免每小時壓縮 1.5 GB 造成容器 page cache 壓力與 I/O 卡頓。
- `.env`、`secrets/`（含 `velocity_forwarding_secret`、`minecraft_discord_bot`）仍由 `restic-backup` 的 `config` 任務每日備份。

## 常用指令

```bash
# 啟動 / 停止
docker compose -f docker-compose-app.yml up -d minecraft minecraft-limbo minecraft-velocity
docker compose -f docker-compose-app.yml stop minecraft-velocity minecraft-limbo minecraft

# 查看 log
docker compose -f docker-compose-app.yml logs -f minecraft
docker compose -f docker-compose-app.yml logs -f minecraft-velocity
docker compose -f docker-compose-app.yml logs -f minecraft-limbo

# 後端 RCON 控制台
docker exec -it minecraft rcon-cli
docker exec minecraft mc-send-to-console "op <玩家ID>"

# Velocity 控制台（Ctrl+P, Ctrl+Q 離開但不關閉）
docker attach minecraft-velocity
```

## 疑難排解

| 症狀 | 可能原因 | 處理 |
|------|----------|------|
| 玩家被踢 `This server requires you to connect with Velocity.` | forwarding secret 不一致或直連後端 | 確認 `velocity_forwarding_secret`、`FabricProxy-Lite.toml`、`picolimbo/server.toml` 三處 secret 完全一致且無換行 |
| 離線玩家在 PicoLimbo 無法執行 `/register` | LuckPerms 未授權或連線逾時過短 | 確認 Velocity 端 LuckPerms 權限與 `librelogin/config.conf` 逾時設定 |
| 其他朋友無法註冊（提示超過 IP 上限） | `librelogin/config.conf` 的 `ip-limit` 被改成正數 | 改回 `ip-limit=-1`（Traefik 轉發下所有玩家共用同一內部 IP） |
| 語音無法連線但遊戲可登入 | Router 未轉發 `25565/udp` 或 Traefik `voicechat` entrypoint 未啟用 | 確認 Router 與 Traefik 皆已放行 `25565/udp` 並指向 Velocity `25577/udp` |
| CPU 長時間飆高（>200%） | Distant Horizons 背景生成過猛 | 調低 `DistantHorizons.toml` 的 `threadRunTimeRatio` 與 `maxGenerationRequestDistance` |

## 參考

- [itzg/docker-minecraft-server](https://github.com/itzg/docker-minecraft-server)
- [itzg/docker-mc-proxy](https://github.com/itzg/docker-mc-proxy)
- [PicoLimbo](https://github.com/Quozul/PicoLimbo)
- [LibreLogin Next](https://modrinth.com/plugin/librelogin-next)
- [FabricProxy-Lite](https://modrinth.com/mod/fabricproxy-lite)
- [Distant Horizons](https://modrinth.com/mod/distanthorizons)
- [Mc2Discord](https://modrinth.com/mod/mc2discord)
