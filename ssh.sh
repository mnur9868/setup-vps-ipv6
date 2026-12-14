#!/bin/bash
set -e

# === SESUAIKAN PASSWORD ROOT DI SINI ===
ROOT_PASSWORD="test123"

if [ "$EUID" -ne 0 ]; then
  echo "Jalankan script ini dengan akses root/sudo: sudo bash setup_ssh_root_only.sh"
  exit 1
fi

# 1. Atur password root & buka kunci akun di /etc/shadow
echo "root:${ROOT_PASSWORD}" | chpasswd

# 2. Override konfigurasi cloud-init di sshd_config.d (prioritas tertinggi)
if [ -d /etc/ssh/sshd_config.d ]; then
  cat <<EOF > /etc/ssh/sshd_config.d/00-enable-root-password.conf
PermitRootLogin yes
PasswordAuthentication yes
KbdInteractiveAuthentication yes
EOF
  sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/g' /etc/ssh/sshd_config.d/*.conf 2>/dev/null || true
  sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication yes/g' /etc/ssh/sshd_config.d/*.conf 2>/dev/null || true
  sed -i 's/^#*KbdInteractiveAuthentication.*/KbdInteractiveAuthentication yes/g' /etc/ssh/sshd_config.d/*.conf 2>/dev/null || true
fi

# 3. Ubah konfigurasi utama di /etc/ssh/sshd_config
sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/g' /etc/ssh/sshd_config
sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication yes/g' /etc/ssh/sshd_config
sed -i 's/^#*KbdInteractiveAuthentication.*/KbdInteractiveAuthentication yes/g' /etc/ssh/sshd_config
sed -i 's/^#*ChallengeResponseAuthentication.*/ChallengeResponseAuthentication yes/g' /etc/ssh/sshd_config

grep -q "^PermitRootLogin yes" /etc/ssh/sshd_config || echo "PermitRootLogin yes" >> /etc/ssh/sshd_config
grep -q "^PasswordAuthentication yes" /etc/ssh/sshd_config || echo "PasswordAuthentication yes" >> /etc/ssh/sshd_config

# 4. Validasi konfigurasi sebelum restart
sshd -t

# 5. Restart layanan SSH
systemctl restart ssh 2>/dev/null || systemctl restart sshd

echo "Berhasil! Login SSH password aktif khusus untuk user: root"
