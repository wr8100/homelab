#!/usr/bin/env bash
# Tworzy maszynę RHEL 9 w sieci "lab" jako nakładkę qcow2 na obraz bazowy.
# Użycie: ./create-vm.sh <nazwa> <ostatni-oktet-IP> <RAM-MB> <vCPU> [dysk-GB]
# Przykład: ./create-vm.sh idm1 10 4096 2
# Wymaga zmiennych RH_ORG i RH_KEY (np. z pliku .env, chmod 600, poza Gitem).
set -euo pipefail

NAME=${1:?nazwa}; OCTET=${2:?oktet}; MEM=${3:?RAM-MB}; CPU=${4:?vCPU}; DISK=${5:-30}
DOMAIN=lab.internal
NET=10.10.10
IMG_DIR=/var/lib/libvirt/images
BASE=${BASE_IMAGE:-$IMG_DIR/rhel9-base.qcow2}
# DNS dla maszyn: domyślnie IdM (idm1). Dla samego idm1 lub gdy IdM nie działa: LAB_DNS=10.10.10.1
DNS=${LAB_DNS:-$NET.10}
: "${RH_ORG:?ustaw RH_ORG (Organization ID z console.redhat.com)}"
: "${RH_KEY:?ustaw RH_KEY (nazwa klucza aktywacyjnego)}"
SSH_KEY=$(cat ~/.ssh/id_ed25519.pub)
# Stały MAC wyliczony z adresu IP – karta jest dopasowywana po MAC, nie po nazwie
MAC=$(printf '52:54:00:10:10:%02x' "$OCTET")

if sudo virsh dominfo "$NAME" &>/dev/null; then
  echo "Maszyna $NAME już istnieje" >&2; exit 1
fi

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

sudo qemu-img create -f qcow2 -F qcow2 -b "$BASE" "$IMG_DIR/$NAME.qcow2" "${DISK}G"

cat > "$WORK/user-data" <<UD
#cloud-config
hostname: $NAME
fqdn: $NAME.$DOMAIN
prefer_fqdn_over_hostname: true
users:
  - name: $USER
    groups: wheel
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys: [$SSH_KEY]
rh_subscription:
  activation-key: $RH_KEY
  org: "$RH_ORG"
write_files:
  - path: /etc/hosts
    append: true
    content: |
      $NET.$OCTET $NAME.$DOMAIN $NAME
timezone: Europe/Warsaw
package_upgrade: true
packages: [qemu-guest-agent]
runcmd:
  - [systemctl, enable, --now, qemu-guest-agent]
UD

cat > "$WORK/network-config" <<NC
version: 2
ethernets:
  primary:
    match: {macaddress: "$MAC"}
    set-name: eth0
    addresses: [$NET.$OCTET/24]
    routes: [{to: 0.0.0.0/0, via: $NET.1}]   # cloud-init 24.4 w RHEL 9 nie zna "to: default"
    nameservers: {addresses: [$DNS], search: [$DOMAIN]}
NC

sudo virt-install --name "$NAME" --memory "$MEM" --vcpus "$CPU" --cpu host-passthrough \
  --disk "$IMG_DIR/$NAME.qcow2",bus=virtio --import --osinfo rhel9.0 \
  --network network=lab,model=virtio,mac="$MAC" \
  --cloud-init user-data="$WORK/user-data",network-config="$WORK/network-config" \
  --graphics none --noautoconsole

# virt-install kasuje tymczasowe ISO cloud-init, ale zostawia je w konfiguracji maszyny,
# przez co kolejny "virsh start" by się nie udał. Usuwamy je z konfiguracji trwałej.
# "virsh change-media --eject" segfaultuje w tej wersji libvirt, stąd detach-disk.
CI_DEV=$(sudo virsh domblklist "$NAME" | awk '/cloudinit\.iso/{print $1}')
if [ -n "$CI_DEV" ]; then
  sudo virsh detach-disk "$NAME" "$CI_DEV" --config >/dev/null
fi

echo "Utworzono $NAME ($NET.$OCTET). Status: ssh $NAME.$DOMAIN 'cloud-init status --wait'"
