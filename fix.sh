# 1. Pastikan tunnel WARP IPv4 aktif
if ! ping -4 -c 1 -W 2 1.1.1.1 >/dev/null 2>&1; then
  systemctl restart wg-quick@warp
  sleep 2
fi

# 2. Ganti mirror internal AWS EC2 yang 503 di IPv6 ke mirror resmi Ubuntu
sed -i -E 's|https?://[a-z0-9-]+\.ec2\.archive\.ubuntu\.com/ubuntu|http://archive.ubuntu.com/ubuntu|g' \
  /etc/apt/sources.list /etc/apt/sources.list.d/*.sources /etc/apt/sources.list.d/*.list 2>/dev/null || true

# 3. Paksa apt selalu memakai jalur IPv4 WARP yang stabil
cat << 'EOF' > /etc/apt/apt.conf.d/99network-tuning
Acquire::ForceIPv4 "true";
Acquire::http::Timeout "15";
Acquire::https::Timeout "15";
Acquire::Retries "3";
Acquire::Queue-Mode "access";
EOF

# 4. Bersihkan cache apt lama, update, dan instal Docker
apt-get clean
rm -rf /var/lib/apt/lists/*
apt-get update -y
apt-get install -y --fix-missing docker.io
apt-get install -y docker-compose-v2 2>/dev/null || true

# 5. Sinkronkan aturan firewall & MTU antara Docker dan WireGuard WARP
systemctl enable --now docker
systemctl restart wg-quick@warp
systemctl restart docker

# 6. Verifikasi Docker Container IPv4 & akses repositori redroid-script
echo "=== UJI DOCKER CONTAINER IPV4 ==="
docker run --rm alpine sh -c "ping -c 2 1.1.1.1 && wget -qO- https://api.ipify.org; echo"
echo "=== UJI GIT REPOSITORY ==="
git ls-remote https://github.com/ayasa520/redroid-script.git HEAD
