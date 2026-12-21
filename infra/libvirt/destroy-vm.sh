#!/usr/bin/env bash
# Usuwa maszynę labu: wyrejestrowuje ją z Red Hata (zwalnia miejsce w limicie
# subskrypcji Developer), zatrzymuje i kasuje jej dysk. Obraz bazowy zostaje nietknięty.
# Użycie: ./destroy-vm.sh <nazwa>
set -euo pipefail
NAME=${1:?nazwa}
DOMAIN=lab.internal

if ! sudo virsh dominfo "$NAME" &>/dev/null; then
  echo "Maszyna $NAME nie istnieje" >&2; exit 1
fi

if ssh -o ConnectTimeout=5 -o BatchMode=yes "$NAME.$DOMAIN" true 2>/dev/null; then
  ssh "$NAME.$DOMAIN" 'sudo subscription-manager unregister' || true
else
  echo "UWAGA: brak połączenia z $NAME – jeśli była zarejestrowana, usuń ją ręcznie" \
       "w console.redhat.com → Inventory." >&2
fi

sudo virsh destroy "$NAME" 2>/dev/null || true
sudo virsh undefine "$NAME" --snapshots-metadata --remove-all-storage
ssh-keygen -R "$NAME.$DOMAIN" &>/dev/null || true
echo "Usunięto $NAME"
