#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# UNIVERSAL IPV4 OVER IPV6-ONLY VPS SETUP & OPTIMIZER (100% NATIVE IPV6 BOOTSTRAP)
# Perbaikan PMTU IPv6-to-IPv4 (Max 1380) | Anti-Bentrok | Auto-Heal | Docker Ready
# ==============================================================================

export LC_ALL=C
export DEBIAN_FRONTEND=noninteractive

if [ "$(id -u)" -ne 0 ]; then
  echo "[FATAL] Harap jalankan script ini sebagai root."
  exit 1
fi

if ! command -v apt-get >/dev/null 2>&1; then
  echo "[FATAL] Script ini dirancang untuk sistem berbasis Debian / Ubuntu."
  exit 1
fi

echo "=================================================================="
echo " [1/8] Membuka Kunci DNS & Menyiapkan Resolver IPv6 Native"
echo "=================================================================="

chattr -i /etc/resolv.conf 2>/dev/null || true

if systemctl is-active --quiet systemd-resolved 2>/dev/null; then
  systemctl stop systemd-resolved 2>/dev/null || true
  systemctl disable systemd-resolved 2>/dev/null || true
fi

rm -f /etc/resolv.conf
cat << 'DNS_BOOT' > /etc/resolv.conf
nameserver 2606:4700:4700::1111
nameserver 2606:4700:4700::1001
options timeout:2 attempts:2 rotate
DNS_BOOT

if ! ping -6 -c 2 -W 3 2606:4700:4700::1111 >/dev/null 2>&1; then
  echo "[FATAL] Koneksi IPv6 utama VPS tidak merespons. Periksa firewall outbound IPv6 provider."
  exit 1
fi
echo "[OK] Jalur IPv6 native terverifikasi aktif dan cepat."

echo "=================================================================="
echo " [2/8] Instalasi Paket Inti & Pemuatan Modul Kernel"
echo "=================================================================="

apt-get update -y
apt-get install -y --no-install-recommends \
  wireguard-tools \
  iptables \
  iproute2 \
  iputils-ping \
  curl \
  ca-certificates \
  git \
  kmod \
  e2fsprogs \
  procps \
  python3

cat << 'MOD_EOF' > /etc/modules-load.d/99-warp-ipv4.conf
wireguard
ip_tables
iptable_nat
iptable_mangle
xt_TCPMSS
xt_MASQUERADE
nf_conntrack
MOD_EOF

while read -r mod; do
  [ -n "$mod" ] && modprobe "$mod" 2>/dev/null || true
done < /etc/modules-load.d/99-warp-ipv4.conf

echo "[OK] Paket dan modul kernel siap."

echo "=================================================================="
echo " [3/8] Optimasi Kernel Sysctl (BBR, Forwarding, RP Filter, Buffers)"
echo "=================================================================="

cat << 'SYS_EOF' > /etc/sysctl.d/99-ipv4-warp.conf
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr

net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1

net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.default.rp_filter = 2

net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_base_mss = 1024

fs.file-max = 2097152
net.core.somaxconn = 65535
net.core.netdev_max_backlog = 16384
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.ipv4.tcp_rmem = 4096 87380 16777216
net.ipv4.tcp_wmem = 4096 65536 16777216
net.ipv4.ip_local_port_range = 1024 65535
net.ipv4.tcp_tw_reuse = 1
SYS_EOF

sysctl --system >/dev/null
echo "[OK] Parameter kernel berhasil dioptimalkan."

echo "=================================================================="
echo " [4/8] Registrasi Cloudflare WARP via IPv6 Native (Tanpa GitHub)"
echo "=================================================================="

mkdir -p /etc/wireguard
chmod 700 /etc/wireguard

ACCOUNT_JSON="/etc/wireguard/warp-account.json"
PRIV_KEY_FILE="/etc/wireguard/warp-private.key"

if [ ! -s "$ACCOUNT_JSON" ] || [ ! -s "$PRIV_KEY_FILE" ]; then
  echo "[INFO] Membuat pasangan kunci WireGuard & mendaftar ke API Cloudflare IPv6..."
  PRIV_KEY=$(wg genkey)
  PUB_CLIENT=$(printf '%s' "$PRIV_KEY" | wg pubkey)
  TOS_DATE=$(date -u +"%Y-%m-%dT%H:%M:%S.000Z")

  PAYLOAD=$(printf '{"key":"%s","install_id":"","fcm_token":"","tos":"%s","model":"PC","serial_number":"","locale":"en_US"}' "$PUB_CLIENT" "$TOS_DATE")

  HTTP_OK=0
  for attempt in 1 2 3 4 5; do
    if curl -6 -fsSL --max-time 15 \
      -X POST "https://api.cloudflareclient.com/v0a2158/reg" \
      -H "Content-Type: application/json; charset=UTF-8" \
      -H "User-Agent: okhttp/3.12.1" \
      -H "CF-Client-Version: a-6.30-3596" \
      -d "$PAYLOAD" -o "$ACCOUNT_JSON"; then
      if grep -q '"public_key"' "$ACCOUNT_JSON"; then
        printf '%s\n' "$PRIV_KEY" > "$PRIV_KEY_FILE"
        chmod 600 "$PRIV_KEY_FILE" "$ACCOUNT_JSON"
        HTTP_OK=1
        break
      fi
    fi
    echo "[WARN] Percobaan registrasi ke-${attempt} gagal, mengulang dalam 3 detik..."
    sleep 3
  done

  if [ "$HTTP_OK" -ne 1 ]; then
    rm -f "$ACCOUNT_JSON"
    echo "[FATAL] Gagal mendaftar ke api.cloudflareclient.com melalui IPv6."
    exit 1
  fi
fi

PRIV_KEY=$(tr -d ' \n\r' < "$PRIV_KEY_FILE")

read -r IPV4_ADDR PUB_KEY INIT_EP < <(python3 - "$ACCOUNT_JSON" << 'PY_PARSE'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    data = json.load(f)
cfg = data["config"]
v4 = cfg["interface"]["addresses"]["v4"]
if "/" not in v4:
    v4 = f"{v4}/32"
peer = cfg["peers"][0]
pub = peer["public_key"]
ep_v6 = peer["endpoint"].get("v6", "[2606:4700:d0::a29f:c001]:2408")
if not ep_v6.startswith("["):
    ep_v6 = "[2606:4700:d0::a29f:c001]:2408"
print(v4, pub, ep_v6)
PY_PARSE
)

if [ -z "$PRIV_KEY" ] || [ -z "$IPV4_ADDR" ] || [ -z "$PUB_KEY" ]; then
  echo "[FATAL] Data kredensial WARP tidak lengkap."
  exit 1
fi

echo "[OK] Akun WARP aktif | IPv4 Internal: ${IPV4_ADDR}"

echo "=================================================================="
echo " [5/8] Menyusun Konfigurasi WireGuard Anti-Bentrok & Docker NAT"
echo "=================================================================="

rm -f /etc/systemd/system/wg-quick@warp.service.d/restart.conf
rmdir /etc/systemd/system/wg-quick@warp.service.d 2>/dev/null || true

cat << WG_EOF > /etc/wireguard/warp.conf
[Interface]
PrivateKey = ${PRIV_KEY}
Address = ${IPV4_ADDR}
MTU = 1380
Table = auto
PostUp = iptables -t mangle -C POSTROUTING -o %i -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || iptables -t mangle -A POSTROUTING -o %i -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
PostUp = iptables -t mangle -C FORWARD -o %i -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || iptables -t mangle -A FORWARD -o %i -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
PostUp = iptables -t nat -C POSTROUTING -o %i -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -o %i -j MASQUERADE
PostUp = iptables -C FORWARD -i docker0 -o %i -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i docker0 -o %i -j ACCEPT
PostUp = iptables -C FORWARD -i br-+ -o %i -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i br-+ -o %i -j ACCEPT
PostUp = iptables -C FORWARD -i %i -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i %i -m state --state RELATED,ESTABLISHED -j ACCEPT
PostDown = while iptables -t mangle -D POSTROUTING -o %i -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null; do :; done
PostDown = while iptables -t mangle -D FORWARD -o %i -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null; do :; done
PostDown = while iptables -t nat -D POSTROUTING -o %i -j MASQUERADE 2>/dev/null; do :; done
PostDown = while iptables -D FORWARD -i docker0 -o %i -j ACCEPT 2>/dev/null; do :; done
PostDown = while iptables -D FORWARD -i br-+ -o %i -j ACCEPT 2>/dev/null; do :; done
PostDown = while iptables -D FORWARD -i %i -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null; do :; done

[Peer]
PublicKey = ${PUB_KEY}
AllowedIPs = 0.0.0.0/0
Endpoint = ${INIT_EP}
PersistentKeepalive = 25
WG_EOF

chmod 600 /etc/wireguard/warp.conf

if [ -f /etc/default/ufw ]; then
  sed -i 's/^DEFAULT_FORWARD_POLICY=.*/DEFAULT_FORWARD_POLICY="ACCEPT"/' /etc/default/ufw
  if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    ufw reload >/dev/null 2>&1 || true
  fi
fi

systemctl daemon-reload
systemctl reset-failed wg-quick@warp 2>/dev/null || true
systemctl enable wg-quick@warp >/dev/null 2>&1
systemctl restart wg-quick@warp

echo "[OK] Interface WireGuard warp berhasil dinyalakan."

echo "=================================================================="
echo " [6/8] Memasang Pencari Endpoint Tercepat, End-to-End PMTU, & Watchdog"
echo "=================================================================="

cat << 'BEST_EOF' > /usr/local/bin/warp-best-endpoint.sh
#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

CONF_FILE="/etc/wireguard/warp.conf"
IFACE="warp"
PORTS=(2408 500 4500 1701 854 2506 7156 8854 4198 5279 894 908)

if [ ! -f "$CONF_FILE" ]; then
  echo "[ERROR] File $CONF_FILE tidak ditemukan."
  exit 1
fi

PUB_KEY=$(awk -F' = ' '/^PublicKey/{print $2; exit}' "$CONF_FILE")
if [ -z "$PUB_KEY" ]; then
  echo "[ERROR] PublicKey tidak ditemukan di $CONF_FILE."
  exit 1
fi

# Uji PMTU nyata melalui tunnel IPv4 (max 1380 agar paket luar IPv6 <= 1472 byte)
detect_best_mtu() {
  ip link set dev "$IFACE" mtu 1380
  if ping -4 -M do -c 1 -W 1 -s 1352 -I "$IFACE" 1.1.1.1 >/dev/null 2>&1; then
    echo "1380"
    return
  fi

  ip link set dev "$IFACE" mtu 1340
  if ping -4 -M do -c 1 -W 1 -s 1312 -I "$IFACE" 1.1.1.1 >/dev/null 2>&1; then
    echo "1340"
    return
  fi

  echo "1280"
}

generate_candidates() {
  local base_ips=(
    "2606:4700:d0::a29f:c001"
    "2606:4700:d0::a29f:c002"
    "2606:4700:d0::a29f:c003"
    "2606:4700:d0::a29f:c004"
    "2606:4700:d0::a29f:c005"
    "2606:4700:d0::a29f:c006"
    "2606:4700:d0::a29f:c007"
    "2606:4700:d0::a29f:c008"
    "2606:4700:d0::a29f:c009"
    "2606:4700:d0::a29f:c00a"
    "2606:4700:d1::a29f:c001"
    "2606:4700:d1::a29f:c002"
    "2606:4700:d1::a29f:c003"
    "2606:4700:d1::a29f:c004"
    "2606:4700:d1::a29f:c005"
    "2606:4700:d1::a29f:c006"
    "2606:4700:d1::a29f:c007"
    "2606:4700:d1::a29f:c008"
    "2606:4700:d1::a29f:c009"
    "2606:4700:d1::a29f:c00a"
  )

  for ip in "${base_ips[@]}"; do
    echo "$ip"
  done

  for _ in $(seq 1 12); do
    printf "2606:4700:d0::%x:%x\n" $((RANDOM % 65535)) $((RANDOM % 65535))
    printf "2606:4700:d1::%x:%x\n" $((RANDOM % 65535)) $((RANDOM % 65535))
  done
}

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

echo "[INFO] Memindai 44 kandidat Anycast IPv6 Cloudflare secara paralel..."
generate_candidates | sort -u | xargs -P 22 -I {} bash -c '
  export LC_ALL=C
  ip="$1"
  out=$(ping -6 -c 3 -W 1 -i 0.2 "$ip" 2>/dev/null || true)
  loss=$(echo "$out" | grep -oE "[0-9]+% packet loss" | grep -oE "[0-9]+" || echo "100")
  rtt=$(echo "$out" | awk -F"/" "/rtt|round-trip/{print \$5}")
  if [ "$loss" -eq 0 ] && [ -n "$rtt" ]; then
    printf "%08.2f %s\n" "$rtt" "$ip"
  fi
' _ {} > "$TMP_DIR/ranked.txt"

if [ ! -s "$TMP_DIR/ranked.txt" ]; then
  echo "9999.00 2606:4700:d0::a29f:c001" > "$TMP_DIR/ranked.txt"
  echo "9999.01 2606:4700:d1::a29f:c001" >> "$TMP_DIR/ranked.txt"
fi

sort -n "$TMP_DIR/ranked.txt" | head -n 6 > "$TMP_DIR/top.txt"

if ! ip link show "$IFACE" >/dev/null 2>&1; then
  systemctl start "wg-quick@${IFACE}"
fi

BEST_IP=""
BEST_PORT=""
BEST_RTT=""

while read -r rtt ip; do
  for port in "${PORTS[@]}"; do
    wg set "$IFACE" peer "$PUB_KEY" endpoint "[${ip}]:${port}"
    if ping -4 -c 2 -W 1 -i 0.2 -I "$IFACE" 1.1.1.1 >/dev/null 2>&1; then
      CUR_HS=$(wg show "$IFACE" latest-handshakes 2>/dev/null | awk '{print $2}')
      CUR_HS=${CUR_HS:-0}
      if [ "$CUR_HS" -gt 0 ]; then
        TUNNEL_RTT=$(ping -4 -c 3 -W 1 -i 0.2 -I "$IFACE" 1.1.1.1 2>/dev/null | awk -F'/' '/rtt|round-trip/{print $5}')
        if [ -n "$TUNNEL_RTT" ]; then
          BEST_IP="$ip"
          BEST_PORT="$port"
          BEST_RTT="$TUNNEL_RTT"
          break 2
        fi
      fi
    fi
  done
done < "$TMP_DIR/top.txt"

if [ -z "$BEST_IP" ]; then
  echo "[ERROR] Semua kandidat gagal handshake. Periksa firewall UDP keluar pada provider VPS."
  exit 1
fi

BEST_MTU=$(detect_best_mtu)
ip link set dev "$IFACE" mtu "$BEST_MTU"

sed -i "s|^Endpoint = .*|Endpoint = [${BEST_IP}]:${BEST_PORT}|" "$CONF_FILE"
sed -i "s|^MTU = .*|MTU = ${BEST_MTU}|" "$CONF_FILE"

echo "[OK] Endpoint tercepat aktif: [${BEST_IP}]:${BEST_PORT} | RTT Tunnel: ${BEST_RTT} ms | MTU: ${BEST_MTU}"
BEST_EOF

chmod +x /usr/local/bin/warp-best-endpoint.sh
/usr/local/bin/warp-best-endpoint.sh

cat << 'WD_EOF' > /usr/local/bin/warp-watchdog.sh
#!/usr/bin/env bash
if ! ping -4 -c 2 -W 2 -I warp 1.1.1.1 >/dev/null 2>&1; then
  logger -t warp-watchdog "Tunnel IPv4 terputus, mencari endpoint tercepat baru..."
  /usr/local/bin/warp-best-endpoint.sh
fi
WD_EOF
chmod +x /usr/local/bin/warp-watchdog.sh

cat << 'WDS_EOF' > /etc/systemd/system/warp-watchdog.service
[Unit]
Description=Cloudflare WARP IPv4 Tunnel Auto-Heal Watchdog
After=wg-quick@warp.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/warp-watchdog.sh
WDS_EOF

cat << 'WDT_EOF' > /etc/systemd/system/warp-watchdog.timer
[Unit]
Description=Jalankan WARP Watchdog setiap 2 menit

[Timer]
OnBootSec=45s
OnUnitActiveSec=2min
Unit=warp-watchdog.service

[Install]
WantedBy=timers.target
WDT_EOF

systemctl daemon-reload
systemctl enable --now warp-watchdog.timer >/dev/null 2>&1

echo "=================================================================="
echo " [7/8] Konfigurasi Docker & Docker Compose Dual-Stack + Anti-Overlap"
echo "=================================================================="

OPT_MTU=$(awk -F' = ' '/^MTU/{print $2; exit}' /etc/wireguard/warp.conf)
[ -z "$OPT_MTU" ] && OPT_MTU=1380

mkdir -p /etc/docker
cat << DKR_EOF > /etc/docker/daemon.json
{
  "mtu": ${OPT_MTU},
  "ipv6": true,
  "fixed-cidr-v6": "fd00:dead:beef::/48",
  "ip6tables": true,
  "dns": ["1.1.1.1", "8.8.8.8", "2606:4700:4700::1111"],
  "max-concurrent-downloads": 10,
  "max-concurrent-uploads": 10,
  "default-address-pools": [
    {
      "base": "10.200.0.0/16",
      "size": 24
    }
  ],
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "20m",
    "max-file": "3"
  }
}
DKR_EOF

if command -v docker >/dev/null 2>&1; then
  systemctl restart docker
  echo "[OK] Docker Engine di-restart dengan MTU=${OPT_MTU} dan subnet 10.200.0.0/16."
else
  echo "[OK] /etc/docker/daemon.json siap pakai saat Docker diinstal."
fi

echo "=================================================================="
echo " [8/8] Mengunci DNS Permanen, Tuning APT, Git, GAI, & File Limits"
echo "=================================================================="

cat << 'APT_EOF' > /etc/apt/apt.conf.d/99network-tuning
Acquire::http::Timeout "15";
Acquire::https::Timeout "15";
Acquire::Retries "3";
Acquire::Queue-Mode "access";
APT_EOF

git config --system http.postBuffer 524288000
git config --system http.lowSpeedLimit 1000
git config --system http.lowSpeedTime 30

cat << 'GAI_EOF' > /etc/gai.conf
precedence ::1/128       50
precedence ::/0          40
precedence 2002::/16     30
precedence ::/96         20
precedence ::ffff:0:0/96 10
GAI_EOF

cat << 'LIM_EOF' > /etc/security/limits.d/99-unlimited.conf
* soft nofile 1048576
* hard nofile 1048576
root soft nofile 1048576
root hard nofile 1048576
LIM_EOF

if [ -d /etc/cloud/cloud.cfg.d ]; then
  echo "network: {config: disabled}" > /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
fi

rm -f /etc/resolv.conf
cat << 'DNS_FINAL' > /etc/resolv.conf
nameserver 1.1.1.1
nameserver 8.8.8.8
nameserver 2606:4700:4700::1111
options timeout:2 attempts:2 rotate
DNS_FINAL
chattr +i /etc/resolv.conf 2>/dev/null || true

echo ""
echo "=================================================================="
echo " PENGUJIAN UNIVERSAL OTOMATIS (HASIL AKHIR)"
echo "=================================================================="

ACTIVE_MTU=$(ip -o link show warp | awk '{for(i=1;i<=NF;i++) if($i=="mtu") print $(i+1)}')
IPV4_PUB=$(curl -4 -fsSL --max-time 10 https://api.ipify.org || echo "GAGAL")
IPV6_PUB=$(curl -6 -fsSL --max-time 10 https://api6.ipify.org || echo "GAGAL")
RAW_PING=$(ping -4 -c 2 -W 2 1.1.1.1 >/dev/null 2>&1 && echo "OK (1.1.1.1 terjangkau)" || echo "GAGAL")
GH_WEB=$(curl -4 -fsSI --max-time 12 https://github.com >/dev/null 2>&1 && echo "OK (HTTPS penuh lancar)" || echo "GAGAL")
GH_API=$(curl -4 -fsSL --max-time 12 https://api.github.com/zen >/dev/null 2>&1 && echo "OK (API lancar)" || echo "GAGAL")

echo " * MTU Interface WARP   : ${ACTIVE_MTU}"
echo " * IPv4 Publik (WARP)   : ${IPV4_PUB}"
echo " * IPv6 Publik (Native) : ${IPV6_PUB}"
echo " * Raw IPv4 & ICMP      : ${RAW_PING}"
echo " * GitHub Web (HTTPS)   : ${GH_WEB}"
echo " * GitHub API (HTTPS)   : ${GH_API}"

if command -v docker >/dev/null 2>&1; then
  DOCKER_TEST=$(docker run --rm alpine sh -c "ping -c 1 -W 3 1.1.1.1 >/dev/null 2>&1 && wget -qO- --timeout=8 https://api.ipify.org" 2>/dev/null || echo "GAGAL")
  echo " * Docker Container IPv4: ${DOCKER_TEST}"
fi

echo "=================================================================="
echo " SELESAI! VPS IPv6 Anda kini berfungsi penuh layaknya VPS IPv4."
echo "=================================================================="
