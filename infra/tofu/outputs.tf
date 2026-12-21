
output "vms" {

  description = "Adresy IP i MAC maszyn"

  value = { for k, v in local.vms : k => { ip = v.ip, mac = v.mac } }

}

