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
TOKEN = "cfat_p5glVYrkeEhTg5hdSQnChzDsUGUGNA2Qay20MTjZb9eb8bca"
TG_TOKEN = "8980601689:AAHQnG_cSWSsFN39PtlrZCTVHmm114nYXdw"
TG_CHAT_ID = "8363048123"
DOMAINS = ("enter.44s4.qzz.io", "out.44s4.qzz.io")
STATE = Path("/var/lib/nyanpass-ddns")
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

def public_ip(version):
    urls = (("https://api.ipify.org", "https://checkip.amazonaws.com") if version == 4
            else ("https://api6.ipify.org", "https://icanhazip.com"))
    for url in urls:
        try:
            raw = subprocess.check_output([
                "/usr/bin/curl", "-q", f"-{version}", "--noproxy", "*", "-fsS",
                "--connect-timeout", "4", "--max-time", "8", url
            ], timeout=10, stderr=subprocess.DEVNULL)
            address = ipaddress.ip_address(raw.decode("ascii").strip())
            if (address.version == version and address.is_global and not address.is_multicast
                    and not getattr(address, "ipv4_mapped", None) and "%" not in str(address)):
                return str(address)
        except (ValueError, OSError, subprocess.SubprocessError):
            continue
    return None


def matches(record, data):
    return (all(record.get(k) == data[k] for k in ("type", "name", "ttl", "proxied"))
            and ipaddress.ip_address(record["content"]) == ipaddress.ip_address(data["content"]))


def sync_record(name, kind, address):
    records = api("GET", f"?type={kind}&name.exact={name}&match=all&per_page=2")
    if len(records) > 1:
        raise RuntimeError(f"存在多条同名 {kind} 记录，未自动覆盖")
    data = dict(type=kind, name=name, content=address, ttl=60, proxied=False)
    if records:
        old = records[0]
        if old.get("name") != name or old.get("type") != kind:
            raise RuntimeError("返回的记录名称或类型不匹配，跳过更新")
        if matches(old, data):
            return
        updated = api("PATCH", "/" + old["id"], data)
    else:
        updated = api("POST", "", data)
    if not matches(updated, data):
        raise RuntimeError("接口返回与目标不一致，等待重试")
    print(f"{name} {kind} -> {address}（灰云，TTL=60）", flush=True)


def notify(synced):
    if not synced:
        return
    lines = []
    changed = {}
    for kind, address in synced.items():
        path = STATE / ("last-notified-ip" if kind == "A" else "last-notified-ipv6")
        previous = path.read_text(encoding="utf-8").strip() if path.exists() else ""
        if previous != address:
            changed[path] = address
            label = "IPv4" if kind == "A" else "IPv6"
            lines.append(f"{label}：{previous or '首次启用'} -> {address}")
    if not changed:
        return
    text = "\n".join([
        "nyanpass：DDNS 同步确认",
        "服务器：" + socket.gethostname(),
        *lines,
        *[f"已同步 {kind}：{', '.join(names)}" for kind, names in TARGETS.items() if kind in synced],
        "模式：灰云；TTL：60 秒",
        "时间：" + datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
    ])
    result = request("https://api.telegram.org/bot" + TG_TOKEN + "/sendMessage",
                     "POST", {"chat_id": TG_CHAT_ID, "text": text})
    if result.get("ok") is not True:
        raise RuntimeError(str(result.get("description", result)))
    for path, address in changed.items():
        tmp = path.with_suffix(".tmp")
        tmp.write_text(address + "\n", encoding="utf-8")
        tmp.chmod(0o600)
        tmp.replace(path)
    print("Telegram 通知已发送。", flush=True)


TARGETS = {"A": DOMAINS, "AAAA": (DOMAINS[0],)}


def main():
    synced = {}
    failed = False
    for kind, names in TARGETS.items():
        version = 4 if kind == "A" else 6
        address = public_ip(version)
        if not address:
            print(f"无法获取公网 IPv{version}，保留原 {kind} 记录，下一分钟重试。", file=sys.stderr)
            failed = True
            continue
        ok = True
        for name in names:
            try:
                sync_record(name, kind, address)
            except Exception as e:
                print(f"{name} {kind}: {safe_error(e)}", file=sys.stderr)
                ok = False
                failed = True
        if ok:
            synced[kind] = address
    try:
        notify(synced)
    except Exception as e:
        print("Telegram 通知未完成，下轮重试：" + safe_error(e), file=sys.stderr)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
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
TimeoutStartSec=120s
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
  echo '首次 DNS 同步未全部完成，定时器将每分钟重试，请检查上方错误。' >&2
else
  journalctl -u nyanpass-ddns.service --since "$started" -o cat --no-pager
fi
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
echo '配置完成：双节点独立安装并开机自启；enter 和 out 更新 IPv4，仅 enter 更新 IPv6；灰云 TTL=60；开机及每分钟检查。'
echo 'Telegram：按 IPv4、IPv6 分别确认首次同步和地址变更，通知失败下轮重试。'
echo '运行日志：journalctl -u nyanpass-ddns.service -n 30 --no-pager'
