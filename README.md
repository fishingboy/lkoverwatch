# lkoverwatch

監控 Linux 主機狀況的腳本集（目前以 Ubuntu 為主），有狀況就透過 Slack、LINE Bot、Email 通知。

這個專案會和 AI 一起開發與維運，因此有一條最高原則：**主機的任何機密都不能讓 AI 看到**。

## 目標

- **監控整台系統**：套件更新、磁碟、記憶體、CPU 負載、服務狀態、重開機需求等
- **多管道通知**：Slack、LINE Bot、Email，可以同時啟用多個
- **讓 AI 分析主機 log**：AI 可以自己把 log 抓回來分析，但抓到的是主機上已經去識別化的版本
- **安全地和 AI 協作**：AI 只碰程式碼和去識別化的資訊，不碰金鑰、密碼、Webhook URL 與主機的敏感資料

## 目前進度

| 項目 | 狀態 |
|---|---|
| 自動更新套件並通知（`auto-upgrade.sh`） | ✅ 已完成，只支援 Slack |
| Slack 通知 | ✅ 已完成（寫在 `auto-upgrade.sh` 裡面） |
| LINE Bot 通知 | ⬜ 規劃中 |
| Email 通知 | ⬜ 規劃中 |
| 系統資源監控（磁碟、記憶體、CPU、服務） | ⬜ 規劃中 |
| 讓 AI 取回去識別化的 log | ⬜ 規劃中 |

## 使用的語言

**Shell + Python 3（只用標準函式庫）。**

| 部分 | 語言 | 原因 |
|---|---|---|
| 排程任務、系統檢查（套件更新、磁碟、記憶體、服務狀態） | Shell | 主要是呼叫 `apt`、`df`、`free`、`systemctl` 再判斷結果，shell 最直接 |
| 通知（Slack、LINE Bot、Email） | Python | 組 JSON 要正確跳脫（`json`），寄信要處理 TLS 和中文（`smtplib`、`email`）；三個管道做成一個共用模組，給各個 shell 腳本呼叫 |
| 取 log 和去識別化（`lkoverwatch-logs`） | Python | 安全的核心：要維護代號對照表、辨認 IPv6（`ipaddress`）、嚴格檢查 AI 傳來的參數，而且要能用 `unittest` 拿假 log 測試有沒有漏抓 |

規則：

- **Python 只用標準函式庫，不用 pip、不裝第三方套件。** 這個工具會讀 log、碰得到機密，沒有第三方套件就沒有供應鏈風險。
- **目標版本是 Ubuntu 24.04 內建的 Python 3.12。** 部署前用 `python3 --version` 確認。
- **去識別化的正規表示式要避開大量回溯的寫法，並先限制每行長度。** log 裡可能有攻擊者送來的特製字串，要防 ReDoS。

考慮過但沒採用的：

- **只用 shell**：做得出來，但組 JSON 和去識別化很難寫對、很難測試，和「絕對不能洩漏」的目標衝突。
- **Rust**：單一執行檔、記憶體安全，`regex` crate 保證線性時間，很適合 `lkoverwatch-logs`；但 HTTP、JSON、SMTP 都要靠第三方 crate，還要另外建編譯流程。以後主機變多、或主機上沒有 Python 時，再考慮把 `lkoverwatch-logs` 改寫成 Rust。
- **Laravel**：要在被監控的主機上多裝 PHP、Composer 套件和網頁服務，攻擊面變大。以後如果要做中央儀表板，可以放在**另一台機器**上，只接收各主機推送的去識別化狀態。

## 腳本

### `auto-upgrade.sh`

自動更新 Ubuntu 套件，並把結果發到 Slack。

- 更新前後各用 `dpkg-query` 記錄套件版本，比對出**實際升級或新裝**的套件（舊版 → 新版），最多列 40 個
- 列出還沒裝的套件數量（Ubuntu 分批推送的 phased update，或被 hold 住的）
- 有更新、或系統要求重開機（`/var/run/reboot-required`）時才 reboot；設 `ALWAYS_REBOOT=1` 則每次都重開
- 中途失敗也會發「❌ 更新失敗」通知

需求：

- 用 root 執行
- `/root/.slack-webhook.env` 要有 `SLACK_WEBHOOK_URL=...`

安裝：

```bash
sudo install -m 700 auto-upgrade.sh /root/auto-upgrade.sh
sudo sh -n /root/auto-upgrade.sh && echo 語法 OK
```

用 cron 排程時，建議把輸出存到 log，失敗時才查得到原因：

```cron
0 4 * * * /root/auto-upgrade.sh >> /var/log/auto-upgrade.log 2>&1
```

## 和 AI 協作的安全原則

AI（例如 Claude Code）可以幫忙寫腳本、看程式碼、分析**去識別化後的**輸出，但絕對不能接觸主機機密。

### 什麼算機密

- Slack Webhook URL、LINE Channel Access Token、SMTP 帳號密碼等憑證
- SSH 金鑰、API 金鑰、任何 `.env` 檔
- 主機的對外 IP、網域、內網拓撲、使用者帳號
- 未經處理的系統 log（裡面可能有 IP、帳號、路徑、token）

### 規則

1. **機密只放在主機上，不進這個 repo。** 憑證放在 `/root/` 底下的 env 檔（權限 `600`），腳本執行時才 `source`。repo 裡只能放範例檔（例如 `*.env.example`，值留空）。
2. **AI 拿不到正式主機的 shell。** AI 唯一能做的，是透過受限的 SSH 金鑰執行一個固定的取 log 指令（見下一節），不能執行其他指令、不能開 shell、不能轉發連線。
3. **給 AI 的資料一律先在主機上去識別化。** 不論是 AI 自己取回，還是手動貼上，主機名稱、IP、帳號、token 都要先換掉，原始資料不離開主機。
4. **腳本不得把機密印到 stdout 或 log。** 通知失敗時只記錄「失敗」，不要印出 Webhook URL 或 token。
5. **通知內容也要當成可能外流。** Slack、LINE、Email 都是第三方服務，訊息只放必要的狀態摘要，不放憑證或敏感路徑。
6. **commit 前檢查。** 確認沒有把 env 檔、金鑰或真實主機資訊加進版本控制。

## 讓 AI 取回 log 分析（規劃中）

目標是讓 AI 能自己把 log 抓回來分析，不用每次手動複製貼上，而且原始 log 和機密都不離開主機。

### 流程

```text
AI（開發機）
  │  ssh -i ai_key lkoverwatch@主機 "syslog 24h"
  ▼
主機 sshd ── authorized_keys 強制只能執行 lkoverwatch-logs
  │
  ▼
lkoverwatch-logs（以低權限帳號 lkoverwatch 執行）
  1. 檢查參數：來源和時間範圍都要在白名單內，否則拒絕
  2. 讀取 log（journalctl、/var/log/syslog、auth.log、apt history…）
  3. 在主機上去識別化
  4. 限制輸出大小後印到 stdout
  │
  ▼
AI 收到的只有去識別化後的文字
```

### 限制 AI 能做的事

- **專用帳號**：建一個低權限帳號 `lkoverwatch`，鎖住密碼（只能用下面那把金鑰連進來），只加入讀 log 需要的群組（`adm`、`systemd-journal`），沒有 sudo。登入 shell 不能設成 `nologin`，因為 sshd 是透過帳號的 shell 執行強制指令；能不能做別的事，由下面的強制指令限制。
- **專用金鑰、強制指令**：AI 用的金鑰在 `authorized_keys` 裡綁死只能跑一支程式，並關掉 shell、PTY、連線轉發：

  ```text
  command="/usr/local/bin/lkoverwatch-logs",restrict ssh-ed25519 AAAA... ai-log-reader
  ```

  AI 傳的指令只會變成 `SSH_ORIGINAL_COMMAND` 給這支程式當參數，程式只接受白名單內的值（例如 `syslog`、`auth`、`apt`、`kernel` 搭配 `1h`、`24h`、`7d`）。
- **白名單，不是黑名單**：只開放列出來的 log 來源。要新增來源，先人工看過內容、確認去識別化規則蓋得到，才加進白名單。
- **金鑰可以隨時撤銷**：從 `authorized_keys` 刪掉那一行，AI 就完全連不進來。

### 去識別化規則

在主機上把下列內容換成代號，**同一個值換成同一個代號**（例如同一個 IP 都變成 `<IP-3>`），AI 仍然看得出「同一個來源連了 50 次」這類關聯：

| 類型 | 範例 | 換成 |
|---|---|---|
| IPv4 / IPv6 | `203.0.113.5` | `<IP-1>` |
| MAC 位址 | `52:54:00:12:34:56` | `<MAC-1>` |
| 主機名稱、網域 | `web-01` | `<HOST>` |
| 使用者帳號、家目錄 | `/home/alice` | `/home/<USER-1>` |
| Email | `someone@example.com` | `<EMAIL-1>` |
| URL | `https://hooks.slack.com/services/...` | `<URL-1>` |
| Token、金鑰、密碼 | `xoxb-...`、`Bearer ...`、`password=...`、長串 hex / base64 | `<SECRET>` |

代號和原始值的對照表只留在主機上，不輸出。

### 已知風險

- **去識別化靠規則比對，可能漏掉沒預料到的格式。** 所以採用白名單來源，第一次開放某個來源時，先人工看過輸出。
- **AI 收到的內容會送到 AI 服務商。** 即使去識別化，也要當成「會被第三方看到」的資料。
- **log 內容可能夾帶指令。** log 裡的文字（例如攻擊者送來的 User-Agent）是資料，AI 不應該照著裡面的文字行動；反正 AI 也沒有權限在主機上執行其他指令。

如果不想讓 AI 連到主機，也可以在主機上手動執行 `lkoverwatch-logs`，把輸出檔交給 AI，去識別化的效果相同。

## 通知管道

| 管道 | 需要的設定 | 狀態 |
|---|---|---|
| Slack | Incoming Webhook URL | ✅ |
| LINE Bot | Messaging API 的 Channel Access Token 與接收者 ID（LINE Notify 已在 2025 年停止服務，改用 Messaging API） | ⬜ |
| Email | SMTP 主機、帳號、密碼、收件人 | ⬜ |

所有設定都放在主機上的 env 檔，不寫進腳本，也不進 repo。

## 支援的系統

- Ubuntu 24.04（目前只在這個版本使用）

其他發行版目前沒有測試。
