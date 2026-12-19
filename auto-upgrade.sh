#!/bin/sh
set -eu

# 必須使用 root 執行
if [ "$(id -u)" -ne 0 ]; then
    echo "請使用 root 執行"
    exit 1
fi

# cron 的 PATH 沒有 /usr/sbin，找不到 reboot
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C.UTF-8

# Slack Webhook 設定
. /root/.slack-webhook.env

# 1：沒有更新也重新開機（舊行為）；0：有更新或系統要求時才重開
ALWAYS_REBOOT=${ALWAYS_REBOOT:-0}
# Slack 訊息最多列幾個套件
MAX_LINES=40

HOSTNAME=$(hostname)
TIME=$(TZ=Asia/Taipei date '+%Y-%m-%d %H:%M:%S')
BEFORE=$(mktemp)
AFTER=$(mktemp)

# 參數是訊息內容，換行要先寫成 \n
notify() {
    PAYLOAD=$(printf '{"text":"%s"}' "$1")
    echo "Sending Slack notification..."
    curl --fail --silent --show-error \
        --retry 3 \
        --connect-timeout 5 \
        --max-time 15 \
        -X POST \
        -H "Content-Type: application/json" \
        --data "$PAYLOAD" \
        "$SLACK_WEBHOOK_URL" || echo "Slack 通知失敗"
}

# 中途失敗（apt 出錯、網路斷）也要通知
trap 'rc=$?; rm -f "$BEFORE" "$AFTER"; if [ "$rc" -ne 0 ]; then notify "❌ Ubuntu 自動更新失敗\n主機：$HOSTNAME\n時間：$TIME\n結束代碼：$rc，請上主機看 log"; fi' EXIT

# 更新前的套件版本
dpkg-query -W -f='${Package} ${Version}\n' | sort > "$BEFORE"

# 更新 Ubuntu（--with-new-pkgs 等同 apt upgrade，新核心這類新套件也會裝）
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get upgrade -y -q --with-new-pkgs \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold

# 更新後的套件版本，比對出這次實際升級或新裝的
dpkg-query -W -f='${Package} ${Version}\n' | sort > "$AFTER"
CHANGES=$(join -a 2 -e '(新裝)' -o '2.1,1.2,2.2' "$BEFORE" "$AFTER" \
    | awk '$2 != $3 { print "• " $1 "  " $2 " → " $3 }')
COUNT=$(printf '%s\n' "$CHANGES" | grep -c . || true)

# 還沒裝的（Ubuntu 分批推送的 phased update，或被 hold 住的）
PENDING=$(apt list --upgradable 2>/dev/null | grep -c 'upgradable from' || true)

if [ -f /var/run/reboot-required ]; then
    NEED_REBOOT=1
else
    NEED_REBOOT=0
fi

if [ "$COUNT" -gt 0 ]; then
    LIST=$(printf '%s\n' "$CHANGES" | head -n "$MAX_LINES")
    if [ "$COUNT" -gt "$MAX_LINES" ]; then
        LIST="$LIST
…另外還有 $((COUNT - MAX_LINES)) 個"
    fi
    LIST_JSON=$(printf '%s\n' "$LIST" | awk 'BEGIN { ORS = "\\n" } 1')
    LIST_JSON=${LIST_JSON%\\n}  # 去掉最後多出來的 \n
    MSG="✅ Ubuntu 更新完成：$COUNT 個套件\n主機：$HOSTNAME\n時間：$TIME\n\n$LIST_JSON"
else
    MSG="☑️ Ubuntu 沒有可更新的套件\n主機：$HOSTNAME\n時間：$TIME"
fi

if [ "$PENDING" -gt 0 ]; then
    MSG="$MSG\n\n⏳ 尚未安裝：$PENDING 個（分批推送或被 hold，下次再裝）"
fi

if [ "$NEED_REBOOT" -eq 1 ]; then
    REBOOT=1
    MSG="$MSG\n\n🔄 系統要求重新開機，準備 reboot"
elif [ "$COUNT" -gt 0 ] || [ "$ALWAYS_REBOOT" -eq 1 ]; then
    REBOOT=1
    MSG="$MSG\n\n🔄 準備 reboot"
else
    REBOOT=0
    MSG="$MSG\n\n不重新開機"
fi

notify "$MSG"

if [ "$REBOOT" -eq 1 ]; then
    echo "Rebooting..."
    reboot
fi
