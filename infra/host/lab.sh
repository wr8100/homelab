#!/usr/bin/env bash
# lab.sh – włączanie, wyłączanie i stan labu
# Użycie: lab.sh start [k8s|sat|ambari|base] | stop | restart [wariant] | status
# base = sama sieć i idm1 (np. przed tofu apply)
set -euo pipefail

export LIBVIRT_DEFAULT_URI=qemu:///system
NET=lab
IDM=idm1
IDM_IP=10.10.10.10
K8S=(k1 k2 k3)
SAT=sat1
NFS=nfs1
AMBARI=(am1 aw1 aw2)
SAT_URL=https://sat1.lab.internal/users/login
AMBARI_URL=http://am1.lab.internal:8080
STOP_TIMEOUT=180
WAIT_TIMEOUT=600

log()   { printf '%s  %s\n' "$(date +%T)" "$*"; }
state() { virsh domstate "$1" 2>/dev/null | head -1; }

wait_until() {
  local desc=$1 t=$2; shift 2
  local end=$((SECONDS + t))
  log "czekam: $desc"
  until "$@" >/dev/null 2>&1; do
    (( SECONDS >= end )) && { log "UWAGA: minęło $t s, nadal brak: $desc"; return 1; }
    sleep 5
  done
  log "gotowe: $desc"
}

idm_dns_ok() { dig +short +time=2 +tries=1 @"$IDM_IP" "$IDM.lab.internal" | grep -F "$IDM_IP" >/dev/null; }
api_ok()     { kubectl get --raw /readyz --request-timeout=3s; }
sat_ok()     { [[ $(curl -sk -o /dev/null -w '%{http_code}' --max-time 5 "$SAT_URL") == 200 ]]; }
ambari_ok()  { [[ $(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$AMBARI_URL/") == 200 ]]; }
net_active() { virsh net-info "$NET" | grep -E "^Active:\s+yes" >/dev/null; }
nfs_ok()   { timeout 2 bash -c "</dev/tcp/$NFS.lab.internal/2049" 2>/dev/null; }
wait_nfs() { local i; for i in $(seq 60); do nfs_ok && { log "NFS na $NFS gotowy"; return 0; }; sleep 2; done; log "UWAGA: NFS na $NFS nie odpowiada po 120 s (pody z wolumenami NFS nie wstaną)"; return 1; }
defined()  { virsh dominfo "$1" >/dev/null 2>&1; }

# Warianty k8s, sat i ambari wykluczają się: razem przekraczają pamięć laptopa
refuse_if_running() {
  local vm
  for vm in "$@"; do
    if [[ $(state "$vm") == running ]]; then
      log "BŁĄD: działa $vm; razem z wybranym wariantem przekroczy pamięć laptopa. Najpierw: lab stop"; exit 1
    fi
  done
}

start_vm() {
  if [[ $(state "$1") == running ]]; then log "$1 już działa"
  else log "start $1"; virsh start "$1" >/dev/null; fi
}

stop_group() {
  local vm running=()
  for vm in "$@"; do
    [[ $(state "$vm") == running ]] || continue
    log "zamykanie $vm"
    virsh shutdown "$vm" --mode agent,acpi >/dev/null 2>&1 || virsh shutdown "$vm" >/dev/null
    running+=("$vm")
  done
  local end=$((SECONDS + STOP_TIMEOUT))
  for vm in "${running[@]}"; do
    until [[ $(state "$vm") == "shut off" ]]; do
      if (( SECONDS >= end )); then
        log "UWAGA: $vm nie zamknął się w $STOP_TIMEOUT s, wymuszam (virsh destroy)"
        virsh destroy "$vm" >/dev/null; break
      fi
      sleep 3
    done
    log "$vm wyłączony"
  done
}

start_base() {
  net_active || { log "start sieci $NET"; virsh net-start "$NET" >/dev/null; }
  start_vm "$IDM"
  wait_until "DNS na $IDM" "$WAIT_TIMEOUT" idm_dns_ok || log "kontynuuję bez potwierdzenia DNS"
}

cmd_start() {
  case "${1:-k8s}" in
    k8s)
      refuse_if_running "$SAT" "${AMBARI[@]}"
      start_base
      start_vm "$NFS"; wait_nfs || true
      for vm in "${K8S[@]}"; do start_vm "$vm"; done
      wait_until "API Kubernetesa (api.lab.internal:8443)" "$WAIT_TIMEOUT" api_ok || exit 1
      kubectl wait --for=condition=Ready node --all --timeout=300s >/dev/null \
        || log "UWAGA: nie wszystkie węzły są Ready"
      kubectl get nodes
      log "lab (k8s) działa" ;;
    sat)
      refuse_if_running "${K8S[@]}" "${AMBARI[@]}"
      start_base
      start_vm "$SAT"
      wait_until "panel Foremana ($SAT_URL)" "$WAIT_TIMEOUT" sat_ok || exit 1
      log "lab (sat) działa: https://sat1.lab.internal" ;;
    ambari)
      refuse_if_running "${K8S[@]}" "$SAT"
      for vm in "${AMBARI[@]}"; do
        defined "$vm" || { log "BŁĄD: brak maszyny $vm, najpierw tofu apply w infra/tofu"; exit 1; }
      done
      start_base
      for vm in "${AMBARI[@]}"; do start_vm "$vm"; done
      wait_until "panel Ambari ($AMBARI_URL)" "$WAIT_TIMEOUT" ambari_ok || exit 1
      log "lab (ambari) działa: $AMBARI_URL (usługi Hadoopa wstają same jeszcze kilka minut)" ;;
    base)
      start_base
      log "działa sieć $NET i $IDM" ;;
    *) echo "Nieznany wariant: $1 (k8s|sat|ambari|base)"; exit 1 ;;
  esac
}

cmd_stop() {
  stop_group "${K8S[@]}" "$SAT" "${AMBARI[@]}"   # najpierw maszyny zależne od DNS na idm1
  stop_group "$NFS"                # po węzłach k8s: mają zamontowany NFS (opcja hard)
  stop_group "$IDM"
  net_active && { log "stop sieci $NET"; virsh net-destroy "$NET" >/dev/null; }
  log "lab wyłączony"
}

cmd_status() {
  printf 'sieć %-6s aktywna: %s, autostart: %s\n' "$NET" \
    "$(virsh net-info "$NET" | awk '/^Active/{print $2}')" \
    "$(virsh net-info "$NET" | awk '$1=="Autostart:"{print $2}')"
  for vm in "$IDM" "$NFS" "${K8S[@]}" "$SAT" "${AMBARI[@]}"; do
    defined "$vm" || { printf '%-5s %s\n' "$vm" "nie istnieje"; continue; }
    printf '%-5s %-9s autostart: %s\n' "$vm" "$(state "$vm")" \
      "$(virsh dominfo "$vm" | awk '$1=="Autostart:"{print $2}')"
  done
  if api_ok >/dev/null 2>&1; then kubectl get nodes; else echo "API Kubernetesa niedostępne"; fi
  if sat_ok; then echo "Foreman: https://sat1.lab.internal działa"; else echo "Foreman niedostępny"; fi
  if ambari_ok; then echo "Ambari: $AMBARI_URL działa"; else echo "Ambari niedostępne"; fi
}

case "${1:-}" in
  start)   cmd_start "${2:-k8s}" ;;
  stop)    cmd_stop ;;
  restart) cmd_stop; cmd_start "${2:-k8s}" ;;
  status)  cmd_status ;;
  *) echo "Użycie: $(basename "$0") start [k8s|sat|ambari|base] | stop | restart [wariant] | status"; exit 1 ;;
esac
