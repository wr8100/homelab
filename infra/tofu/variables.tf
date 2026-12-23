
variable "vms" {

  description = "Maszyny labu: nazwa => parametry"

  type = map(object({

    octet = number

    memory = number

    vcpu = number

    disk = number

    autostart = optional(bool, false)

    # Miejsce zwolnione w VM wraca na dysk laptopa (fstrim)

    discard = optional(bool, false)

  }))

}



variable "rh_org" {

  description = "Red Hat Organization ID"

  type = string

  sensitive = true

}



variable "rh_key" {

  description = "Nazwa klucza aktywacyjnego Red Hat"

  type = string

  sensitive = true

}



variable "admin_user" {

  type = string

  default = "mac"

}



variable "ssh_public_key_file" {

  type = string

  default = "~/.ssh/id_ed25519.pub"

}



variable "pool" {

  type = string

  default = "images"

}



variable "network" {

  type = string

  default = "lab"

}



variable "base_image" {

  type = string

  default = "/var/lib/libvirt/images/rhel9-base.qcow2"

}



variable "domain" {

  type = string

  default = "lab.internal"

}



variable "net_prefix" {

  type = string

  default = "10.10.10"

}



variable "dns" {

  description = "DNS dla maszyn: IdM (idm1)"

  type = string

  default = "10.10.10.10"

}

