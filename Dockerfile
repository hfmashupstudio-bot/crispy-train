
FROM alpine:3.20

LABEL maintainer="Atyro Cloud Technologies"
LABEL version="2.2"

WORKDIR /vm

RUN apk add --no-cache \
    qemu-system-x86_64 \
    qemu-img \
    bash \
    curl \
    novnc \
    websockify \
    supervisor \
    xorriso \
    tigervnc

ENV RAM=4096 \
    CPU=4 \
    DISK=50 \
    VNC_PASS=admin \
    ROOT_PASS=root

RUN curl -fsSL -o /vm/ubuntu.img \
    https://cloud-images.ubuntu.com/jammy/current/jammy-server-cloudimg-amd64.img

RUN cat > /start.sh << 'SCRIPT'
#!/bin/bash
set -e

echo "=========================================="
echo " Atyro Cloud Technologies - Ubuntu VM"
echo "=========================================="
echo "RAM: ${RAM}MB | CPU: ${CPU} | DISK: ${DISK}GB"
echo "VNC: http://localhost:6080/vnc.html"
echo "SSH: ssh root@localhost -p 2222"
echo "VM IP: 10.0.2.15"
echo "Gateway: 10.0.2.2"
echo "Network: QEMU User Networking"
echo "=========================================="

KVM_OPTS=""

if [ -e /dev/kvm ] && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
    KVM_OPTS="-enable-kvm -cpu host"
    echo "[KVM] Hardware acceleration ENABLED"
else
    KVM_OPTS="-cpu qemu64"
    echo "[KVM] Software emulation ENABLED"
fi

if [ ! -f /vm/disk.qcow2 ]; then
    echo "[DISK] Creating ${DISK}GB disk..."
    qemu-img convert -f qcow2 -O qcow2 /vm/ubuntu.img /vm/disk.qcow2
    qemu-img resize /vm/disk.qcow2 ${DISK}G
else
    echo "[DISK] Existing disk detected"
fi

cat > /tmp/user-data << USERDATA
#cloud-config
hostname: atyro-vm
users: []

chpasswd:
  expire: false
  users:
    - name: root
      password: ${ROOT_PASS}
      type: text

ssh_pwauth: true
disable_root: false

ssh:
  permit_root_login: true
  password_authentication: true

packages:
  - openssh-server
  - iproute2
  - net-tools
  - iputils-ping
  - curl
  - wget

runcmd:
  - echo "root:${ROOT_PASS}" | chpasswd
  - passwd -u root
  - sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config
  - sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication yes/' /etc/ssh/sshd_config
  - systemctl restart ssh || systemctl restart sshd

growpart:
  mode: auto
  devices: ['/']
resize_rootfs: true
USERDATA

cat > /tmp/meta-data << METADATA
instance-id: atyro-vm
local-hostname: atyro-vm
METADATA

xorriso -as mkisofs \
    -output /vm/seed.iso \
    -volid cidata \
    -joliet -rock \
    /tmp/user-data /tmp/meta-data 2>/dev/null

mkdir -p /root/.vnc
echo "${VNC_PASS}" | vncpasswd -f > /root/.vnc/passwd
chmod 600 /root/.vnc/passwd

echo "[NETWORK] Starting QEMU private networking..."

exec qemu-system-x86_64 \
  ${KVM_OPTS} \
  -m ${RAM} \
  -smp ${CPU},cores=${CPU},threads=1,sockets=1 \
  -machine type=q35 \
  -drive file=/vm/disk.qcow2,if=virtio,format=qcow2,cache=writeback,aio=threads,discard=unmap \
  -drive file=/vm/seed.iso,if=virtio,media=cdrom \
  -netdev user,id=net0,hostfwd=tcp::2222-:22 \
  -device virtio-net-pci,netdev=net0 \
  -vnc 0.0.0.0:0,password-secret=vncsec \
  -object secret,id=vncsec,data=${VNC_PASS} \
  -smbios type=0,vendor="Atyro Cloud Technologies",version="2.2" \
  -smbios type=1,manufacturer="Atyro Cloud Technologies",product="Atyro Cloud Technologies",version="2.2",family="Atyro Cloud" \
  -smbios type=2,manufacturer="Atyro Cloud Technologies",product="Atyro Cloud Technologies" \
  -smbios type=3,manufacturer="Atyro Cloud Technologies" \
  -device virtio-balloon-pci \
  -device virtio-rng-pci \
  -rtc base=utc,clock=host \
  -serial mon:stdio \
  -boot order=c \
  -name "Atyro-VM"
SCRIPT

RUN chmod +x /start.sh

RUN cat > /etc/supervisord.conf << 'SUPERVISOR'
[supervisord]
nodaemon=true
user=root
logfile=/dev/stdout
logfile_maxbytes=0
loglevel=info

[program:novnc]
command=websockify --web=/usr/share/novnc/ 6080 localhost:5900
autostart=true
autorestart=true
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0
priority=100

[program:qemu]
command=/bin/bash /start.sh
autostart=true
autorestart=false
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0
priority=200
stopasgroup=true
killasgroup=true
SUPERVISOR

EXPOSE 6080 2222

CMD ["/usr/bin/supervisord", "-c", "/etc/supervisord.conf"]
