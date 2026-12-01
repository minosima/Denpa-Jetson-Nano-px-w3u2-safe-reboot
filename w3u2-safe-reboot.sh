#!/bin/bash
# w3u2-safe-reboot.sh — PX-W3U2 が再起動後に incomplete になる問題への対策手順を自動化する
#
# 手順 (2026-12-01 に実機で確認: 予防 3 回連続成功、incomplete 状態からの復旧 1 回成功):
#   1. PX-W3U2 (0b06:0004) を sysfs から検出し、Nano 本体のハブのどのポートに
#      いるかを自動で割り出す (例: デバイス 1-2.1.1 → ハブ 1-2 のポート 1)
#   2. Docker を止める (エージェントがチューナーを解放する)
#   3. uhubctl でそのポートを OFF にする
#   4. 間を空けずに再起動する (OFF は約 1 分で自動復帰するため)
#
# 使い方:
#   ./w3u2-safe-reboot.sh          検出結果を表示し、確認してから実行
#   ./w3u2-safe-reboot.sh --yes    確認なしで実行
#   ./w3u2-safe-reboot.sh --check  検出だけ行い、何も操作しない
#
# 注意:
#   - Docker を止めるので、実行中は denpa の視聴・録画が止まる。
#   - uhubctl の場所指定はゆるく、もう一方のハブの同じ番号のポートも
#     切れることがある (実測)。そちらに SSD がいたら中止する。

set -u

UHUBCTL="$HOME/uhubctl/uhubctl"
CHECK_ONLY=0
ASSUME_YES=0
for a in "$@"; do
  case "$a" in
    --check) CHECK_ONLY=1 ;;
    --yes)   ASSUME_YES=1 ;;
    *) echo "不明なオプションです: $a" >&2; exit 2 ;;
  esac
done

# --- 1. PX-W3U2 を検出する ---
found=""
count=0
for d in /sys/bus/usb/devices/*/; do
  v=$(cat "$d/idVendor"  2>/dev/null) || continue
  p=$(cat "$d/idProduct" 2>/dev/null) || continue
  if [ "$v" = "0b06" ] && [ "$p" = "0004" ]; then
    count=$((count + 1))
    if [ -z "$found" ]; then
      found=$(basename "$d")
    fi
  fi
done

if [ -z "$found" ]; then
  echo "PX-W3U2 (0b06:0004) が見つかりません。中止します。" >&2
  exit 1
fi

# デバイス名から「ハブ位置」と「ポート番号」を取り出す
#   1-2.1.1 → ハブ 1-2, ポート 1 / 1-2.2.1.1 → ハブ 1-2, ポート 2
hub=${found%%.*}
rest=${found#*.}
port=${rest%%.*}

echo "PX-W3U2 を検出しました: デバイス $found (機能 $count 個)"
echo "対象: ハブ $hub のポート $port"
if [ "$count" -ge 2 ]; then
  echo "現在の状態: 機能が 2 個見えています (ready 相当)"
else
  echo "現在の状態: 機能が 1 個だけです (incomplete 相当 — 復旧を試みます)"
fi

# --- 安全確認: uhubctl のゆるい一致でもう一方のハブの同番号ポートが切れる ---
other=""
case "$hub" in
  1-2) other="2-1" ;;
  2-1) other="1-2" ;;
esac
if [ -n "$other" ] && [ -e "/sys/bus/usb/devices/$other.$port" ]; then
  ov=$(cat "/sys/bus/usb/devices/$other.$port/idVendor"  2>/dev/null)
  op=$(cat "/sys/bus/usb/devices/$other.$port/idProduct" 2>/dev/null)
  echo "注意: もう一方のハブ $other のポート $port にもデバイスがいます (vid=$ov pid=$op)。"
  echo "      uhubctl のゆるい一致で、そちらも一緒に切れる可能性があります。"
  if [ "$ov" = "13fd" ]; then
    echo "そのデバイスは SSD です。危険なので中止します。" >&2
    exit 1
  fi
fi

if [ "$CHECK_ONLY" = "1" ]; then
  echo "--check: 検出のみで終了します。実際の操作はしていません。"
  exit 0
fi

if [ ! -x "$UHUBCTL" ]; then
  echo "uhubctl が見つかりません: $UHUBCTL" >&2
  exit 1
fi

# --- 確認 ---
if [ "$ASSUME_YES" != "1" ]; then
  printf "Docker を止め、ポート %s を OFF にして、すぐに再起動します。よろしいですか? [y/N] " "$port"
  read -r ans
  case "$ans" in
    y|Y) ;;
    *) echo "中止しました。"; exit 0 ;;
  esac
fi

# --- 2. Docker を止める ---
echo "Docker を止めます..."
sudo systemctl stop docker

# --- 3. ポートを OFF にする ---
echo "ハブ $hub のポート $port を OFF にします..."
cd "$(dirname "$UHUBCTL")"
sudo "$UHUBCTL" -l "$hub" -p "$port" -a off
sudo "$UHUBCTL" -l "$hub" -p "$port"

# --- 4. すぐに再起動する ---
echo "すぐに再起動します。"
sudo reboot
