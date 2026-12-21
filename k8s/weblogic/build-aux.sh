#!/usr/bin/env bash
# Buduje obraz pomocniczy (WDT + model) i ładuje go do magazynu obrazów CRI-O na k1-k3.
# Użycie: ./build-aux.sh 1.4
set -euo pipefail
V=${1:?Podaj wersje, np. 1.4}
cd "$(dirname "$0")"
IMG=localhost/lab-wls-aux:$V
TAR=/tmp/lab-wls-aux-$V.tar

podman build -t "$IMG" -f Containerfile .
rm -f "$TAR"                      # podman save nie nadpisuje istniejacego pliku
podman save -o "$TAR" "$IMG"

for n in k1 k2 k3; do
  echo "== $n"
  scp -q "$TAR" "$n.lab.internal:/tmp/"
  ssh "$n.lab.internal" "sudo podman load -q -i $TAR && rm -f $TAR && sudo crictl images | grep lab-wls-aux"
done
rm -f "$TAR"
