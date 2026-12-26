#!/usr/bin/env bash
set -euo pipefail
umask 077
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
if [ "$(id -u)" -ne 0 ]; then
  echo '请用 root 执行'
  exit 1
fi
if ! command -v apt-get >/dev/null || [ ! -d /run/systemd/system ]; then
  echo '需要 Debian/Ubuntu + systemd'
  exit 1
fi
. /etc/os-release
case "$ID" in
  debian) minimum=11 ;;
  ubuntu) minimum=22.04 ;;
  *) echo '需要 Debian 11+/Ubuntu 22.04+'; exit 1 ;;
esac
if ! dpkg --compare-versions "$VERSION_ID" ge "$minimum"; then
  echo '需要 Debian 11+/Ubuntu 22.04+'
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
apt-get -o Acquire::Retries=3 update -qq </dev/null
apt-get -o DPkg::Lock::Timeout=180 -o Dpkg::Options::=--force-confold install -y -qq --no-install-recommends curl ca-certificates python3 unzip </dev/null

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cat >"$work/ddns" <<'PYTHON'
import ipaddress, json, socket, subprocess, sys, urllib.request, urllib.error
from datetime import datetime, timezone
from pathlib import Path

BASE = "https://api.cloudflare.com/client/v4/zones/69c7033aea63d83d56aed3e5afa79723/dns_records"
TOKEN = "cfat_VxK4TTEMJH606Qq7dtXAkvO1KdB4XyVLT3zu7URU399c09f3"
TG_TOKEN = "8980601689:AAHQnG_cSWSsFN39PtlrZCTVHmm114nYXdw"
TG_CHAT_ID = "8363048123"
DOMAINS = ("enter.44s4.qzz.io", "out.44s4.qzz.io")
STATE = Path("/var/lib/nyanpass-ddns/last-notified-ip")
http = urllib.request.build_opener(urllib.request.ProxyHandler({}))

def request(url, method="GET", data=None, headers=None):
    req = urllib.request.Request(
        url, method=method,
        data=json.dumps(data).encode() if data is not None else None,
        headers={"Content-Type": "application/json", **(headers or {})})
    try:
        with http.open(req, timeout=8) as response:
            return json.load(response)
    except urllib.error.HTTPError as e:
        raise RuntimeError(
            f"HTTP {e.code}: {e.read(2000).decode(errors='replace')}") from None

def api(method, suffix="", data=None):
    result = request(BASE + suffix, method, data,
                     {"Authorization": "Bearer " + TOKEN})
    if result.get("success") is not True:
        raise RuntimeError(str(result.get("errors", result)))
    return result["result"]

def safe_error(error):
    return str(error).replace(TOKEN, "[隐藏]").replace(TG_TOKEN, "[隐藏]")

ip = None
for url in ("https://api.ipify.org", "https://checkip.amazonaws.com"):
    try:
        raw = subprocess.check_output([
            "/usr/bin/curl", "-q", "-4", "--noproxy", "*", "-fsS",
            "--connect-timeout", "4", "--max-time", "8", url
        ], timeout=10, stderr=subprocess.DEVNULL)
        address = ipaddress.IPv4Address(raw.decode().strip())
        if address.is_global and not address.is_multicast:
            ip = str(address)
            break
    except Exception:
        pass
if ip is None:
    sys.exit("无法获取有效公网 IPv4；未修改 DNS。")

status = 0
for name in DOMAINS:
    try:
        records = api("GET", "?type=A&name.exact=" + name + "&match=all&per_page=2")
        if len(records) > 1:
            raise RuntimeError("存在多条同名 A 记录，未自动覆盖")
        data = dict(type="A", name=name, content=ip, ttl=60, proxied=False)
        old = records[0] if records else None
        if old and all(old.get(k) == v for k, v in data.items()):
            continue
        updated = api("PATCH" if old else "POST", "/" + old["id"] if old else "", data)
        if not all(updated.get(k) == v for k, v in data.items()):
            raise RuntimeError("接口返回与目标不一致，等待重试")
        print(name + " -> " + ip + "（灰云，TTL=60）", flush=True)
    except Exception as e:
        print(name + ": " + safe_error(e), file=sys.stderr)
        status = 1
if status:
    sys.exit(status)

try:
    previous = STATE.read_text(encoding="utf-8").strip() if STATE.exists() else ""
    if previous != ip:
        title = "nyanpass：IP 变更后 DNS 同步成功" if previous else "nyanpass：DDNS 首次同步确认"
        text = "\n".join([
            title,
            "服务器：" + socket.gethostname(),
            "上次通知 IP：" + (previous or "首次启用"),
            "当前公网 IPv4：" + ip,
            "入口：" + DOMAINS[0],
            "出口：" + DOMAINS[1],
            "结果：两个域名的 Cloudflare A 记录均已同步",
            "模式：灰云；TTL：60 秒",
            "时间：" + datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
        ])
        result = request("https://api.telegram.org/bot" + TG_TOKEN + "/sendMessage",
                         "POST", {"chat_id": TG_CHAT_ID, "text": text})
        if result.get("ok") is not True:
            raise RuntimeError(str(result.get("description", result)))
        tmp = STATE.with_suffix(".tmp")
        tmp.write_text(ip + "\n", encoding="utf-8")
        tmp.chmod(0o600)
        tmp.replace(STATE)
        print("Telegram 通知已发送。", flush=True)
except Exception as e:
    print("DNS 已同步，Telegram 通知未完成，下轮重试：" + safe_error(e), file=sys.stderr)
PYTHON

python3 -c 'import sys; compile(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1], "exec")' "$work/ddns"
rm -f /etc/cron.d/44s4-ddns /etc/cron.d/nyanpass-ddns
systemctl disable --now nyanpass-ddns.timer 2>/dev/null || true
systemctl stop nyanpass-ddns.service 2>/dev/null || true
install -d -m 755 /usr/local/sbin
install -d -m 700 /var/lib/nyanpass-ddns
install -m 600 "$work/ddns" /usr/local/sbin/.nyanpass-ddns.new
mv -f /usr/local/sbin/.nyanpass-ddns.new /usr/local/sbin/nyanpass-ddns

cat >"$work/nyanpass-ddns.service" <<'SERVICE'
[Unit]
Description=Nyanpass Cloudflare DDNS and Telegram
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
UMask=0077
ExecStart=/usr/bin/python3 -u /usr/local/sbin/nyanpass-ddns
TimeoutStartSec=90s
TimeoutStopSec=3s
StandardOutput=journal
StandardError=journal
SERVICE

cat >"$work/nyanpass-ddns.timer" <<'TIMER'
[Unit]
Description=Nyanpass DDNS every minute

[Timer]
OnBootSec=15s
OnCalendar=*-*-* *:*:00
AccuracySec=1s
Persistent=true

[Install]
WantedBy=timers.target
TIMER

install -m 644 "$work/nyanpass-ddns.service" "$work/nyanpass-ddns.timer" /etc/systemd/system/
systemctl daemon-reload
systemctl reset-failed nyanpass-ddns.service 2>/dev/null || true
started=$(date '+%Y-%m-%d %H:%M:%S')
if ! systemctl start nyanpass-ddns.service; then
  journalctl -u nyanpass-ddns.service --since "$started" --no-pager
  echo '首次 DNS 同步失败，已停止安装，请检查上方错误。'
  exit 1
fi
journalctl -u nyanpass-ddns.service --since "$started" -o cat --no-pager
systemctl enable --now nyanpass-ddns.timer

for name in nyanpass-enter nyanpass-out; do
  if [ -x "/opt/$name/rel_nodeclient" ] && systemctl cat "$name.service" >/dev/null 2>&1; then
    echo "$name 已安装，保留现有节点。"
    continue
  fi
  if [ ! -s "$work/installer" ]; then
    curl -q -fLSs --retry 3 --connect-timeout 10 --max-time 120 https://dl.nyafw.com/download/nyanpass-install.sh -o "$work/installer"
    test -s "$work/installer"
    bash -n "$work/installer"
  fi
  if [ "$name" = nyanpass-enter ]; then
    optimize=1
    args='-t 35318d3d-3701-4ad8-bff3-3cd24eb6f85e -u https://ny1.tvkk.top --connect-host enter.44s4.qzz.io'
  else
    optimize=''
    args='-o -t ad8249b5-c5fc-467d-9375-4658cedf4c18 -u https://ny1.tvkk.top --connect-host out.44s4.qzz.io'
  fi
  log="/var/log/$name-install.log"
  install -m 600 /dev/null "$log"
  echo "正在安装 $name..."
  if ! S="$name" OPTIMIZE="$optimize" bash "$work/installer" rel_nodeclient "$args" </dev/null >"$log" 2>&1; then
    cat "$log"
    exit 1
  fi
  if [ ! -x "/opt/$name/rel_nodeclient" ]; then
    cat "$log"
    echo "$name 安装未完成"
    exit 1
  fi
done

systemctl daemon-reload
systemctl enable --now nyanpass-enter nyanpass-out
sleep 2
for unit in nyanpass-enter nyanpass-out nyanpass-ddns.timer; do
  if ! systemctl is-active --quiet "$unit"; then
    journalctl -u "$unit" -n 30 --no-pager
    exit 1
  fi
done
echo '配置完成：双节点独立安装并开机自启；双域名灰云 TTL=60；开机及每分钟检查公网 IPv4。'
echo 'Telegram：首次 DNS 同步成功后通知；之后 IP 变化且两个域名同步成功再通知，通知失败下轮重试。'
echo '运行日志：journalctl -u nyanpass-ddns.service -n 30 --no-pager'
