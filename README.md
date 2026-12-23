# RHEL 9 homelab: IdM, highly available Kubernetes, WebLogic JMS and Kafka

> 🇵🇱 Krótko po polsku: to mój lab infrastruktury na jednym laptopie. RHEL 9 w KVM,
> całość jako kod (OpenTofu + Ansible): Red Hat IdM, Kubernetes HA z kubeadm,
> NFS CSI, WebLogic 14.1.2 na operatorze WKO z JMS i mostem do Kafki,
> Foreman/Katello. Opis poniżej jest po angielsku.

A self-built lab that reproduces, on a single 32 GB laptop, the kind of platform
an enterprise RHEL / middleware team runs in production: central identity,
a highly available Kubernetes control plane, shared storage, Oracle WebLogic
with persistent JMS, and an event-streaming bridge to Apache Kafka.

Everything is built as code. Virtual machines come from **OpenTofu** and
**cloud-init**, operating-system configuration from **Ansible** roles, and
cluster workloads from **Helm** charts and plain manifests with pinned versions.

## Highlights

- **Identity first.** Red Hat IdM (FreeIPA) provides DNS, Kerberos, LDAP and a CA
  for the whole lab. Every node is an IdM client; SSH works with Kerberos tickets
  and DNS records are kept as code in the Ansible inventory.
- **Kubernetes 1.36 HA with kubeadm.** Three stacked control-plane nodes (etcd
  quorum 2 of 3), a floating API VIP with **keepalived** (VRRP) and **HAProxy**
  health-checking `/readyz`, **CRI-O** with SELinux enforcing, **Cilium** as CNI.
  Failover of the API VIP and loss of a control-plane node were tested.
- **Storage.** A dedicated NFSv4 server and **csi-driver-nfs** for RWX volumes,
  **local-path-provisioner** for databases and Kafka (which should not run on NFS).
- **Oracle middleware on Kubernetes.** WebLogic 14.1.2 managed by the
  **WebLogic Kubernetes Operator** (Model in Image + WDT), a dynamic cluster of
  managed servers, Oracle Database Free as a JDBC persistent store, and a
  file store on NFS. JMS messages survive pod deletion.
- **JMS → Kafka bridge.** Strimzi-managed Kafka in KRaft mode and a small bridge
  that consumes WebLogic uniform distributed queues and produces to a Kafka
  topic with **at-least-once** delivery (JMS `CLIENT_ACKNOWLEDGE` only after
  Kafka `acks=all`).
- **Content management.** Foreman + Katello (the upstream of Red Hat Satellite)
  with lifecycle environments and synced Kubernetes / CRI-O repositories.
- **No secrets in Git.** Passwords live in an encrypted `ansible-vault` file;
  subscription data, Terraform state, plans and kubeconfigs are git-ignored.

## Architecture

```mermaid
flowchart TB
  subgraph host["Laptop: Fedora, KVM/libvirt, OpenTofu, Ansible, kubectl"]
    direction TB
    subgraph net["libvirt NAT network 'lab' 10.10.10.0/24 (static IPs from cloud-init)"]
      idm1["idm1 .10<br/>Red Hat IdM<br/>DNS · Kerberos · LDAP · CA"]
      sat1["sat1 .15<br/>Foreman + Katello"]
      nfs1["nfs1 .16<br/>NFSv4 server"]
      vip(["API VIP .20:8443<br/>keepalived + HAProxy"])
      subgraph k8s["Kubernetes 1.36: 3 x control plane + worker"]
        k1["k1 .21"]
        k2["k2 .22"]
        k3["k3 .23"]
      end
    end
  end
  vip --> k1 & k2 & k3
  k1 & k2 & k3 -. "Kerberos / SSSD / DNS" .-> idm1
  k1 & k2 & k3 -- "NFS CSI (RWX)" --> nfs1
  k1 & k2 & k3 -. "RPM content" .-> sat1
```

### Machines

| VM | IP | vCPU / RAM | Role |
| --- | --- | --- | --- |
| idm1 | 10.10.10.10 | 2 / 4 GB | Red Hat IdM: BIND DNS, Kerberos KDC, 389 DS, Dogtag CA |
| sat1 | 10.10.10.15 | 4 / 10 GB | Foreman + Katello (Satellite upstream) |
| nfs1 | 10.10.10.16 | 1 / 2 GB | NFSv4-only export for Kubernetes nodes |
| k1–k3 | 10.10.10.21–23 | 2 / 6 GB each | kubeadm control plane + worker, keepalived + HAProxy |
| am1 | 10.10.10.51 | 2 / 8 GB | Ambari Server, PostgreSQL, HDFS/YARN masters |
| aw1–aw2 | 10.10.10.52–53 | 2 / 6 GB each | DataNode, NodeManager, ZooKeeper |

The memory budget is tight on purpose: the Kubernetes set (idm1, nfs1, k1–k3),
the Satellite set (idm1, sat1) and the Hadoop set (idm1, am1, aw1–aw2) do not
run at the same time. A helper script
(`infra/host/lab.sh`) starts and stops them in dependency order (IdM first for
DNS, NFS before nodes, waits for the API `/readyz`) and refuses to start two
sets together.

### Hadoop cluster

`am1`, `aw1` and `aw2` run HDFS, YARN and ZooKeeper managed by Apache Ambari 3
(ODP distribution). The cluster is built from a blueprint over the Ambari REST
API. Service identities and keytabs come from the existing IdM, and Apache
Ranger takes users, groups and logins from IdM over LDAPS. Kerberos answers who
the user is, Ranger decides what they may do and keeps the audit trail.

Spark runs on YARN next to a single Kafka broker. `playbooks/ambari-demo.yml`
shows the whole path as an ordinary IdM user: messages to Kafka, a Structured
Streaming job on YARN, Parquet files in HDFS, with every permission granted by
a Ranger policy.
`playbooks/ambari-hive-demo.yml` puts a Hive table on those files: one user sees
the data with a masked column, another is refused.

### Networks

| Network | Range | Notes |
| --- | --- | --- |
| Lab (libvirt NAT) | 10.10.10.0/24 | no DHCP, addresses from cloud-init; MAC derived from IP |
| Kubernetes API VIP | 10.10.10.20 | `api.lab.internal:8443` |
| Pods | 10.244.0.0/16 | Cilium, `ipam.mode=kubernetes`, VXLAN |
| Services | 10.96.0.0/12 | CoreDNS at 10.96.0.10 |

DNS domain and Kerberos realm: `lab.internal` / `LAB.INTERNAL`. The host uses
split DNS (`systemd-resolved`): `lab.internal` and the reverse zone go to IdM,
everything else to the normal resolver. From a pod the chain is
CoreDNS → IdM → libvirt dnsmasq → host resolver.

### Kubernetes control plane

```mermaid
flowchart LR
  client["kubectl / kubelets"] --> vip(["VIP 10.10.10.20:8443<br/>owned by one node (VRRP)"])
  vip --> hap1["HAProxy k1"] & hap2["HAProxy k2"] & hap3["HAProxy k3"]
  hap1 & hap2 & hap3 -- "only if /readyz = 200" --> api1["kube-apiserver k1:6443"] & api2["kube-apiserver k2:6443"] & api3["kube-apiserver k3:6443"]
  api1 --- e1[(etcd)]
  api2 --- e2[(etcd)]
  api3 --- e3[(etcd)]
```

- keepalived moves the VIP based on node priority and `track_process` on HAProxy.
- HAProxy runs in TCP mode, health-checks `/readyz` every 2 s
  (`fall 2`, `connect 2s`, `retries` + `redispatch`) so a dead API server is
  taken out of rotation within seconds.
- `kubeadm init` / `join --control-plane` are driven by an idempotent Ansible role.

### Middleware and messaging

```mermaid
flowchart LR
  subgraph wls["namespace wls-lab: WebLogic domain lab-wls (WKO, Model in Image)"]
    admin["AdminServer :7001"]
    ms["cluster-1: managed servers 1..3 :8001"]
    q1[["UDQ jms/Zamowienia<br/>JDBC store"]]
    q2[["UDQ jms/Zdarzenia<br/>file store"]]
    bridge["jms-kafka-bridge<br/>(at-least-once)"]
  end
  db[("Oracle Database Free<br/>ns db, local-path")]
  nfs[("NFS RWX PVC<br/>/shared/filestore")]
  kafka[("Kafka 4.x KRaft (Strimzi)<br/>topic zdarzenia, ns kafka")]
  ms --- q1 & q2
  q1 -- "JDBC persistent store" --> db
  q2 -- "file persistent store" --> nfs
  q1 & q2 --> bridge -- "acks=all, key = JMSMessageID" --> kafka
```

- **Two JMS servers on purpose:** one backed by a JDBC store in Oracle for
  critical messages, one backed by a file store on NFS for fast events. This is
  the classic trade-off between transactional durability with the database and
  lower latency with a shared file system.
- **Model in Image:** the domain is described in a WDT model
  (`k8s/weblogic/models/model.yaml`). Passwords are injected from Kubernetes
  secrets (`@@SECRET:...@@`) and never stored in the model or image.
- **The bridge** opens a separate T3 connection to every managed server (UDQ
  members are pinned to servers) and acknowledges a JMS message only after
  Kafka confirms the write. Duplicates are possible after a crash, losses are not.

## Technology stack

| Layer | Technology (pinned version) |
| --- | --- |
| Virtualisation | KVM / libvirt, OpenTofu with `dmacvicar/libvirt` 0.9.9, cloud-init |
| Operating system | RHEL 9 (Red Hat Developer subscription), SELinux enforcing, firewalld |
| Configuration | Ansible, collections `ansible.posix`, `community.general`, `freeipa.ansible_freeipa`, `kubernetes.core` (`ansible/requirements.yml`) |
| Identity | Red Hat IdM (FreeIPA): DNS, Kerberos, LDAP, CA |
| Kubernetes | kubeadm 1.36, CRI-O 1.36, Cilium 1.20 (Hubble), Headlamp |
| HA | keepalived (VRRP) + HAProxy |
| Storage | NFSv4 + csi-driver-nfs 4.13, local-path-provisioner |
| Middleware | WebLogic 14.1.2 (JDK 21), WebLogic Kubernetes Operator 4.3, WDT |
| Database | Oracle Database Free 23 (lite) |
| Messaging | Strimzi 1.3, Apache Kafka 4.3 (KRaft) |
| Content | Foreman + Katello |

Every Helm chart and container image version is pinned in a `*version.txt` or
`image.txt` file next to its values or manifests.

## Repository layout

```
ansible/
  inventory/        hosts, group_vars (network, DNS records as code, versions, vault.yml.example)
  playbooks/        site.yml = idm + base + ipaclient + k8s-nodes + k8s-lb + k8s-cluster; nfs.yml; ambari*.yml (Hadoop)
  roles/            base, k8s_node, k8s_lb (keepalived + HAProxy), k8s_cluster (kubeadm), nfs_server, ambari_*
infra/
  libvirt/          lab network definition, create/destroy scripts for the IdM VM
  tofu/             OpenTofu: VMs, disks with backing images, cloud-init templates
  host/             lab.sh (start/stop/status), split-DNS unit
hadoop/
  demo/             Kafka to HDFS job (Spark Structured Streaming)
k8s/
  cilium-*, headlamp-*, local-path-*     pinned versions and Helm values
  nfs-csi/          StorageClass and RWX test
  oracle-db/        Oracle Database Free StatefulSet
  weblogic/         WKO domain, WDT model, auxiliary image build, JMS test scripts
  kafka/            Strimzi operator values, Kafka cluster and topics
  bridge/           JMS → Kafka bridge
```

## Build order

1. Host: libvirt network from `infra/libvirt/lab-net.xml`, RHEL 9 KVM guest image, split-DNS unit.
2. `idm1` with `infra/libvirt/create-vm.sh`, then `ansible-playbook playbooks/idm.yml`
   (IdM comes first because it provides DNS for everything else).
3. Remaining VMs: `tofu plan -out=tfplan && tofu apply tfplan` in `infra/tofu`
   (Red Hat subscription data is passed through environment variables, never committed).
4. `ansible-playbook playbooks/site.yml` and `playbooks/nfs.yml`.
5. Cluster add-ons and workloads from `k8s/` (Helm + manifests).

## Design decisions worth discussing

- **Stacked etcd vs external etcd:** stacked keeps the lab to three nodes; the
  cost is that losing a node loses both an API server and an etcd member.
- **keepalived + HAProxy on the control-plane nodes** instead of an external
  load balancer: no extra VM, and HAProxy's `/readyz` check catches an API
  server that is up but not ready, which a plain VRRP check would not.
- **Cilium with `ipam.mode=kubernetes`:** the default cluster-pool range
  (10.0.0.0/8) would overlap the lab network.
- **JDBC store vs file store** for JMS, and **at-least-once vs exactly-once**
  delivery in the bridge (exactly-once would need XA or idempotent consumers
  keyed by a business identifier).
- **Kafka on local storage, not NFS:** Kafka relies on fast fsync and its own
  replication; network file systems add latency and locking problems.
- **Foreman/Katello instead of Satellite:** the same content model
  (products, content views, lifecycle environments) without a Satellite subscription.

## Known gaps and roadmap

Deliberately left for later, and listed here openly:

- Not everything is in Ansible yet: Headlamp, local-path, csi-driver-nfs, WKO
  and Strimzi installs, plus some secrets, were applied by hand. Next step is a
  full rebuild from empty VMs.
- etcd snapshots and restore test, `ipa-backup`, a second IdM replica.
- Cluster upgrade 1.36 → 1.37 with `kubeadm upgrade`, node by node.
- Hubble Relay with TLS (cert-manager issuing from the IdM CA), Headlamp with
  OIDC via IdM instead of a broad service-account token, Ingress with TLS.
- CI for the repository: `tofu fmt/validate`, `ansible-lint`, `--check` runs.
- Next phases: HashiCorp Consul, Vault and Nomad; MinIO; NGINX with ModSecurity;
  Prometheus, Grafana and Loki; a small Go operator built with kubebuilder.
