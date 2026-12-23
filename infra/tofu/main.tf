
locals {

  ssh_key = trimspace(file(pathexpand(var.ssh_public_key_file)))



  # Adres i stały MAC wyliczane z ostatniego oktetu (MAC = oktet w hex)

  vms = {

    for name, vm in var.vms : name => merge(vm, {

      ip = "${var.net_prefix}.${vm.octet}"

      mac = format("52:54:00:10:10:%02x", vm.octet)

    })

  }

}



# Dysk systemowy: nakładka copy-on-write na obraz bazowy RHEL

resource "libvirt_volume" "disk" {

  for_each = local.vms

  name = "${each.key}.qcow2"

  pool = var.pool

  capacity = each.value.disk

  capacity_unit = "GiB"

  target = { format = { type = "qcow2" } }

  backing_store = {

    path = var.base_image

    format = { type = "qcow2" }

  }

}



# Dane cloud-init (ISO z etykietą cidata, źródło NoCloud)

resource "libvirt_cloudinit_disk" "seed" {

  for_each = local.vms

  name = "${each.key}-cidata"

  meta_data = yamlencode({ instance-id = each.key, local-hostname = each.key })

  user_data = templatefile("${path.module}/templates/user-data.yaml.tftpl", {

    name = each.key

    domain = var.domain

    ip = each.value.ip

    admin_user = var.admin_user

    ssh_key = local.ssh_key

    rh_org = var.rh_org

    rh_key = var.rh_key

  })

  network_config = templatefile("${path.module}/templates/network-config.yaml.tftpl", {

    mac = each.value.mac

    ip = each.value.ip

    gateway = "${var.net_prefix}.1"

    dns = var.dns

    domain = var.domain

  })

}



# ISO cloud-init jako wolumen w puli – zostaje podpięte do maszyny

resource "libvirt_volume" "seed" {
  # Plik źródłowy ISO leży w /tmp i znika po restarcie laptopa. Bez tego OpenTofu
  # odtwarzałby ISO istniejących maszyn, a cloud-init czyta je tylko przy pierwszym starcie.
  lifecycle {
    ignore_changes = [create]
  }

  for_each = local.vms

  name = "${each.key}-cidata.iso"

  pool = var.pool

  target = { format = { type = "iso" } }

  create = { content = { url = libvirt_cloudinit_disk.seed[each.key].path } }

}



resource "libvirt_domain" "vm" {
  lifecycle {
    ignore_changes = [running, devices.channels]
  }

  for_each = local.vms

  name = each.key

  type = "kvm"

  memory = each.value.memory

  memory_unit = "MiB"

  vcpu = each.value.vcpu

  autostart = each.value.autostart

  running = true



  cpu = { mode = "host-passthrough" }

  # ACPI i APIC: bez nich jądro Linuksa na q35 nie wystartuje (virt-install dodaje je sam)
  features = {
    acpi = true
    apic = {}
  }



  os = {

    type = "hvm"

    type_arch = "x86_64"

    type_machine = "q35"

    boot_devices = [{ dev = "hd" }]

  }



  devices = {

    disks = [

      {

        device = "disk"

        driver = { name = "qemu", type = "qcow2", discard = each.value.discard ? "unmap" : null }

        target = { dev = "vda", bus = "virtio" }

        source = { volume = { pool = var.pool, volume = libvirt_volume.disk[each.key].name } }

      },

      {

        device = "cdrom"

        read_only = true

        driver = { name = "qemu", type = "raw" }

        target = { dev = "sda", bus = "sata" }

        source = { volume = { pool = var.pool, volume = libvirt_volume.seed[each.key].name } }

      },

    ]



    interfaces = [

      {

        mac = { address = each.value.mac }

        model = { type = "virtio" }

        source = { network = { network = var.network } }

      },

    ]



    # Kanał dla qemu-guest-agent

    channels = [

      {

        source = { unix = { mode = "bind" } }

        target = { virt_io = { name = "org.qemu.guest_agent.0" } }

      },

    ]

  }

}

