# Maszyny zarządzane przez OpenTofu. idm1 (.10) powstała ze skryptu create-vm.sh.
# .21–.23 = Kubernetes, .31–.33 = HashiCorp (faza 3), .40–.49 = pula testowa, .51–.53 = Ambari
vms = {
  k1   = { octet = 21, memory = 6144, vcpu = 2, disk = 40, autostart = false }
  k2   = { octet = 22, memory = 6144, vcpu = 2, disk = 40, autostart = false }
  k3   = { octet = 23, memory = 6144, vcpu = 2, disk = 40, autostart = false }
  sat1 = { octet = 15, memory = 10240, vcpu = 4, disk = 100, autostart = false }
  nfs1 = { octet = 16, memory = 2048, vcpu = 1, disk = 40, autostart = false }

  # Klaster Hadoop (Ambari, dystrybucja ODP); działa zamiast k1–k3 i sat1 (lab start ambari)
  am1 = { octet = 51, memory = 8192, vcpu = 2, disk = 40, autostart = false, discard = true }
  aw1 = { octet = 52, memory = 6144, vcpu = 2, disk = 40, autostart = false, discard = true }
  aw2 = { octet = 53, memory = 6144, vcpu = 2, disk = 40, autostart = false, discard = true }
}
