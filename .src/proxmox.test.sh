#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Almost every assignment here is an input of the sourced script under test -
# CONFIG, PLATFORM, REPLACE and the rest - which shellcheck cannot see being
# read, so SC2034 is off for the whole file.
# shellcheck disable=SC2034

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )

# Nothing here talks to a Proxmox host: under PROXMOX_DRY_RUN=1 'upload' and
# 'run_batch' print instead of acting, and 'remote_state' is replaced below.
export PROXMOX_DRY_RUN=1
export PROXMOX_HOST="root@pve-test"

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/proxmox.sh"

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib-test.sh"

# proxmox.sh runs under 'set -e'; expect_rc needs a non-zero return not to end
# the test run.
set +e

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
OUTPUT_DIR="${TMP}"

MOCK_RESOURCES='[]'

# The one read-only round trip, answered locally. Everything the decisions below
# depend on comes from here.
remote_state() {
  printf '{"resources":%s,"nextid":"131","storage":{"path":"/var/lib/vz"}}\n' \
    "${MOCK_RESOURCES}"
}

# What a run would send to the host, in order. The trace goes to stderr, so that
# a caller can pipe the result of a command and still see what produced it.
trace() {
  { "$@" >/dev/null; } 2>&1
}

# raise() ends the process, so anything asserted to fail runs in a subshell.
fails() {
  ( "$@" ) >/dev/null 2>&1
}

# The artefact lives in a temporary directory, whose name changes every run.
create_trace() {
  trace action_create | sed "s|${TMP}/|/output/|"
}
guest_kind() {
  echo "${GUEST_TYPE} ${CLI}"
}

# --------------------------------------------------------------- reading the keys

CONFIG='{"hostname":"my-system","proxmox":{"cores":8,"onboot":false}}'

expect "cfg: value from the config" "8" cfg cores 2
expect "cfg: default when absent" "2" cfg memory 2
expect "cfg: absent and no default" "" cfg memory
expect "cfg_flag: false is a value, not an absence" "0" cfg_flag onboot true
expect "cfg_flag: default applies when absent" "1" cfg_flag unprivileged true
expect "sys: top-level key" "my-system" sys '.hostname'

CONFIG='{"proxmox":{"onboot":"maybe"}}'
expect_rc "cfg_flag: rejects a non-boolean" 1 fails cfg_flag onboot true

# ------------------------------------------------------- quoting for the remote

expect "remote_cmd: plain words are left alone" \
  "qm start 131" remote_cmd qm start 131
expect "remote_cmd: a ';' is quoted for the remote shell" \
  "qm set 131 --boot 'order=scsi0;ide2'" \
  remote_cmd qm set 131 --boot 'order=scsi0;ide2'
expect "remote_cmd: a space survives" \
  "pct set 131 --description 'two words'" \
  remote_cmd pct set 131 --description 'two words'

# ------------------------------------------------------------------- the target

CONFIG='{"hostname":"my-system"}'
PLATFORM="x86_64"
expect_rc "resolve_target: succeeds with a host in the environment" 0 fails resolve_target

PROXMOX_HOST=""
expect_rc "resolve_target: no host anywhere is an error" 1 fails resolve_target
PROXMOX_HOST="root@pve-test"

resolve_target
expect "resolve_target: a non-lxc platform is a VM" "qemu qm" guest_kind
expect "resolve_target: the name comes from the hostname" "my-system" \
  echo "${GUEST_NAME}"

PLATFORM="lxc"
resolve_target
expect "resolve_target: platform lxc is a container" "lxc pct" guest_kind

CONFIG='{"hostname":"my-system","proxmox":{"name":"other-name"}}'
resolve_target
expect "resolve_target: proxmox.name wins over the hostname" "other-name" \
  echo "${GUEST_NAME}"

# ----------------------------------------------------------------- the artefact

CONFIG='{"hostname":"my-system"}'
IMAGE_NAME="CuOS-my-system"

PLATFORM="lxc"; resolve_target; resolve_artefact
expect "resolve_artefact: lxc takes the container export" \
  "${TMP}/CuOS-my-system.tar.gz" echo "${ARTEFACT}"

PLATFORM="x86_64"; resolve_target
: >"${TMP}/CuOS-my-system.img"
resolve_artefact
expect "resolve_artefact: falls back to the disk image" "img" \
  echo "${ARTEFACT_KIND}"
: >"${TMP}/CuOS-my-system.iso"
resolve_artefact
expect "resolve_artefact: the installer wins when both exist" "iso" \
  echo "${ARTEFACT_KIND}"

PROXMOX_ARTEFACT="img"
resolve_artefact
expect "resolve_artefact: --artefact forces the choice" "img" \
  echo "${ARTEFACT_KIND}"
PROXMOX_ARTEFACT="qcow2"
expect_rc "resolve_artefact: rejects an unknown kind" 1 fails resolve_artefact
PROXMOX_ARTEFACT=""

# --------------------------------------------- the container's Proxmox network

PLATFORM="lxc"

expect "mask_to_prefix: dotted-decimal" "24" mask_to_prefix 255.255.255.0
expect "mask_to_prefix: an unusual but valid mask" "20" mask_to_prefix 255.255.240.0
expect "mask_to_prefix: all ones" "32" mask_to_prefix 255.255.255.255
expect "mask_to_prefix: a prefix length passes through" "26" mask_to_prefix 26
expect_rc "mask_to_prefix: rejects a non-contiguous mask" 1 fails \
  mask_to_prefix 255.0.255.0
expect_rc "mask_to_prefix: rejects nonsense" 1 fails mask_to_prefix not-a-mask

# CuOS configures no network inside a container (init.sh, configure_network),
# so the "network" section is Proxmox's to use.
CONFIG='{"hostname":"c","network":[{"ip-address":"10.0.0.5","network-mask":"255.255.255.0","gateway":"10.0.0.1","dns-server":"10.0.0.1"}]}'
resolve_placement
expect "lxc_net: the address comes from the network section" \
  "name=eth0,bridge=vmbr0,ip=10.0.0.5/24,gw=10.0.0.1,ip6=manual" lxc_net 0
expect "lxc_nameserver: one resolver from the network section" "10.0.0.1" \
  lxc_nameserver

CONFIG='{"hostname":"c","network":[{"dns-server":["10.0.0.1","10.0.0.2"]}]}'
resolve_placement
expect "lxc_nameserver: a list becomes a space-separated one" "10.0.0.1 10.0.0.2" \
  lxc_nameserver

CONFIG='{"hostname":"c","network":[{"dns-server":["10.0.0.1","10.0.0.2"]},{"dns-server":"10.0.0.2"},{"dns-server":"10.1.0.1"}]}'
resolve_placement
expect "lxc_nameserver: every entry's resolvers, in order and each once" \
  "10.0.0.1 10.0.0.2 10.1.0.1" lxc_nameserver

CONFIG='{"hostname":"c","network":[{"dhcp":true}]}'
resolve_placement
expect "lxc_net: dhcp in the network section" \
  "name=eth0,bridge=vmbr0,ip=dhcp,ip6=manual" lxc_net 0

CONFIG='{"hostname":"c","network":[{"ip-address":"10.0.0.5"}]}'
resolve_placement
expect_rc "lxc_net: an address without a mask is an error" 1 fails lxc_net 0

CONFIG='{"hostname":"c"}'
resolve_placement
expect "lxc_net: no network at all -> DHCP" \
  "name=eth0,bridge=vmbr0,ip=dhcp,ip6=manual" lxc_net 0
expect "lxc_nameserver: nothing to say" "" lxc_nameserver

CONFIG='{"hostname":"c","network":[{"ip-address":"10.0.0.5","network-mask":"255.255.255.0"}],"proxmox":{"bridge":"vmbr1","nets":[{"ip":"192.168.0.9/24","gateway":"192.168.0.1"}]}}'
resolve_placement
expect "lxc_net: proxmox.nets wins over the network section" \
  "name=eth0,bridge=vmbr1,ip=192.168.0.9/24,gw=192.168.0.1,ip6=manual" lxc_net 0

CONFIG='{"hostname":"c","proxmox":{"nets":[{"ip":"10.0.0.5"}]}}'
resolve_placement
expect_rc "lxc_net: an ip without a prefix length is an error" 1 fails lxc_net 0

CONFIG='{"hostname":"c","proxmox":{"nets":[{"raw":"name=eth0,bridge=vmbr9,ip=dhcp"}]}}'
resolve_placement
expect "lxc_net: raw is passed through verbatim" \
  "name=eth0,bridge=vmbr9,ip=dhcp" lxc_net 0

CONFIG='{"hostname":"c","network":[{"dhcp":true},{"name":"lan","mac-address":"BC:24:11:00:00:02","ip-address":"192.168.50.2","network-mask":24}],"proxmox":{"nets":["vmbr0",{"bridge":"vmbr1","tag":50}]}}'
resolve_placement
expect "lxc_net: name, MAC and VLAN tag of a second interface" \
  "name=lan,bridge=vmbr1,hwaddr=BC:24:11:00:00:02,tag=50,ip=192.168.50.2/24,ip6=manual" \
  lxc_net 1

# ------------------------------------------------------ the VM's Proxmox network

PLATFORM="x86_64"

CONFIG='{"hostname":"v"}'
resolve_placement
expect "vm_net: only the bridge by default" "virtio,bridge=vmbr0" vm_net 0

CONFIG='{"hostname":"v","network":[{"ip-address":"10.0.0.5","network-mask":"255.255.255.0","mac-address":"bc:24:11:00:00:01"}],"proxmox":{"nets":[{"bridge":"vmbr1","tag":"7"}]}}'
resolve_placement
expect "vm_net: the MAC from the network section, bridge and tag from proxmox.nets" \
  "virtio=bc:24:11:00:00:01,bridge=vmbr1,tag=7" vm_net 0

CONFIG='{"hostname":"v","proxmox":{"nets":[{"ip":"10.0.0.5/24"}]}}'
resolve_placement
expect_rc "vm_net: an address in proxmox.nets is an error for a VM" 1 fails vm_net 0

CONFIG='{"hostname":"v","proxmox":{"nets":[{"tag":4095}]}}'
resolve_placement
expect_rc "vm_net: a VLAN id out of range is an error" 1 fails vm_net 0

CONFIG='{"hostname":"v","network":[{"mac-address":"bc:24:11:00:01"}]}'
resolve_placement
expect_rc "vm_net: a malformed MAC is an error" 1 fails vm_net 0

# ------------------------------------------------------ all interfaces together

net_args() {
  resolve_target && resolve_placement && resolve_networks \
    && printf '%s\n' "${NET_ARGS[*]}"
}

PLATFORM="x86_64"
CONFIG='{"hostname":"v","network":[{"dhcp":true},{"ip-address":"10.1.0.2","network-mask":24}]}'
expect "resolve_networks: one interface per network entry" \
  "--net0 virtio,bridge=vmbr0 --net1 virtio,bridge=vmbr0" net_args

CONFIG='{"hostname":"v","network":[{"dhcp":true}],"proxmox":{"bridge":"vmbr5","nets":[null,"vmbr1","vmbr2"]}}'
expect "resolve_networks: proxmox.nets alone adds interfaces, proxmox.bridge is the default" \
  "--net0 virtio,bridge=vmbr5 --net1 virtio,bridge=vmbr1 --net2 virtio,bridge=vmbr2" net_args

CONFIG='{"hostname":"v","proxmox":{"nets":"vmbr1"}}'
expect_rc "resolve_networks: proxmox.nets must be a list" 1 fails net_args

CONFIG='{"hostname":"v","proxmox":{"nets":[42]}}'
expect_rc "resolve_networks: an element is a bridge name or an object" 1 fails net_args

for key in net0 ip gateway; do
  CONFIG="{\"hostname\":\"v\",\"proxmox\":{\"${key}\":\"x\"}}"
  expect_rc "resolve_networks: proxmox.${key} is rejected, not ignored" 1 fails net_args
done

PLATFORM="lxc"
CONFIG='{"hostname":"c","network":[{"ip-address":"10.0.0.5","network-mask":24,"gateway":"10.0.0.1"},{"ip-address":"10.1.0.5","network-mask":24,"gateway":"10.1.0.1"}]}'
expect_rc "resolve_networks: a container with two gateways is an error" 1 fails net_args

CONFIG='{"hostname":"c","network":[{"ip-address":"10.0.0.5","network-mask":24,"gateway":"10.0.0.1","dns-server":"10.0.0.1"},{"ip-address":"10.1.0.5","network-mask":24}]}'
expect "resolve_networks: a container with two interfaces" \
  "--net0 name=eth0,bridge=vmbr0,ip=10.0.0.5/24,gw=10.0.0.1,ip6=manual --net1 name=eth1,bridge=vmbr0,ip=10.1.0.5/24,ip6=manual" \
  net_args

# -------------------------------------------------------------- what gets issued

CONFIG='{"hostname":"my-system","proxmox":{"memory":2048,"cores":2,"disk_size":32}}'
PLATFORM="x86_64"
PROXMOX_ARTEFACT="iso"
resolve_target

EXPECTED_VM="scp /output/CuOS-my-system.iso root@pve-test:/var/lib/vz/template/iso/CuOS-my-system.iso
ssh root@pve-test bash -s <<'EOS'
set -eux
qm create 131 --name my-system --memory 2048 --cores 2 --sockets 1 --ostype l26 --net0 virtio,bridge=vmbr0 --scsihw virtio-scsi-pci --scsi0 local:32 --ide2 local:iso/CuOS-my-system.iso,media=cdrom --boot 'order=scsi0;ide2' --agent 1 --onboot 1
qm start 131
EOS"

expect "create: a VM from an installer ISO" "${EXPECTED_VM}" create_trace

CONFIG='{"hostname":"my-system","proxmox":{"memory":2048,"cores":2,"disk_size":20}}'
PROXMOX_ARTEFACT="img"
resolve_target
# 1636 MB, the size the image factory writes for x86_64. The disk the import
# creates is exactly this large, and the grow is what gives /data room for an
# application image.
dd if=/dev/zero of="${TMP}/CuOS-my-system.img" bs=1M count=1 seek=1635 \
  status=none

EXPECTED_IMG="scp /output/CuOS-my-system.img root@pve-test:/var/tmp/CuOS-my-system.img
ssh root@pve-test bash -s <<'EOS'
set -eux
qm create 131 --name my-system --memory 2048 --cores 2 --sockets 1 --ostype l26 --net0 virtio,bridge=vmbr0 --scsihw virtio-scsi-pci --scsi0 local:0,import-from=/var/tmp/CuOS-my-system.img --boot order=scsi0 --agent 1 --onboot 1
qm disk resize 131 scsi0 20G
rm -f /var/tmp/CuOS-my-system.img
qm start 131
EOS"

expect "create: a VM from a disk image, grown to disk_size" "${EXPECTED_IMG}" \
  create_trace

resize_line() {
  trace action_create | grep -E "^qm disk resize" || true
}
CONFIG='{"hostname":"my-system","proxmox":{"memory":2048,"cores":2,"disk_size":1}}'
resolve_target
expect "create: a disk_size below the image's own size is not a shrink" \
  "" resize_line

CONFIG='{"hostname":"my-system","proxmox":{"disk_size":"20G"}}'
resolve_target
expect_rc "resolve_placement: disk_size must be a number of GB" 1 \
  fails resolve_placement

CONFIG='{"hostname":"my-system","proxmox":{"memory":2048,"cores":2,"disk_size":32}}'
PROXMOX_ARTEFACT="iso"
resolve_target

agent_flag() {
  trace action_create | grep -oE -- '--agent [01]'
}
CONFIG='{"hostname":"my-system","proxmox":{"memory":2048,"cores":2,"disk_size":32,"agent":false}}'
resolve_target
expect "create: proxmox.agent false leaves the guest agent off" \
  "--agent 0" agent_flag

CONFIG='{"hostname":"my-system","network":[{"ip-address":"10.0.0.5","network-mask":"255.255.255.0","gateway":"10.0.0.1","dns-server":"10.0.0.1"}],"proxmox":{"memory":2048,"cores":4,"disk_size":20}}'
PLATFORM="lxc"
PROXMOX_ARTEFACT=""
resolve_target
: >"${TMP}/CuOS-my-system.tar.gz"

EXPECTED_LXC="scp /output/CuOS-my-system.tar.gz root@pve-test:/var/lib/vz/template/cache/CuOS-my-system.tar.gz
ssh root@pve-test bash -s <<'EOS'
set -eux
pct create 131 local:vztmpl/CuOS-my-system.tar.gz --hostname my-system --storage local --rootfs local:20 --memory 2048 --cores 4 --net0 name=eth0,bridge=vmbr0,ip=10.0.0.5/24,gw=10.0.0.1,ip6=manual --features nesting=1 --unprivileged 0 --onboot 1 --nameserver 10.0.0.1
pct start 131
EOS"

expect "create: an LXC container from a container export" "${EXPECTED_LXC}" \
  create_trace

started_line() {
  trace action_create | grep -E "^pct start"
}
NO_START=1
expect "create: --no-start leaves the guest stopped" "" started_line
NO_START=0

# ----------------------------------------------------- existing guests are safe

MOCK_RESOURCES='[{"type":"lxc","name":"my-system","vmid":124,"status":"running"}]'
expect_rc "create: an existing guest of the same name is an error" 1 fails action_create

REPLACE=1
ASSUME_YES=1

replace_teardown() {
  trace action_create | grep -E "^pct (stop|destroy)"
}
expect "create: --replace stops and destroys the existing guest first, in the
         same batch as the create" \
  "pct stop 124
pct destroy 124 --purge" replace_teardown

expect "create: --replace reuses the id that guest already had" \
  "pct start 124" started_line

MOCK_RESOURCES='[{"type":"qemu","name":"someone-elses-vm","vmid":124,"status":"running"}]'
PROXMOX_VMID=124
expect_rc "create: an id held by an unrelated guest is never taken" 1 fails action_create
PROXMOX_VMID=""
REPLACE=0

# ---------------------------------------------------------- destroy and status

MOCK_RESOURCES='[{"type":"lxc","name":"my-system","vmid":124,"status":"stopped"}]'

expect "destroy: a stopped guest is not stopped again" \
  "ssh root@pve-test bash -s <<'EOS'
set -eux
pct destroy 124 --purge
EOS" trace action_destroy

expect "status: reports the state" \
  "my-system: pct 124 on root@pve-test is stopped" action_status

MOCK_RESOURCES='[]'
expect_rc "status: a missing guest exits non-zero" 1 fails action_status
expect_rc "destroy: a missing guest is an error" 1 fails action_destroy

# -------------------------------------------------------------------- the trace

# It goes into output/NAME.proxmox.log, and CONFIG carries the passwords.
MOCK_RESOURCES='[]'
CONFIG="$(printf '%s' "${CONFIG}" | jq '.fleet_secret = "CANARY"')"
(
  set -x
  action_create
) >/dev/null 2>"${TMP}/trace"
expect "trace: there is one" "yes" \
  bash -c 'grep -q "^+.*action_create" "$1" && echo yes' _ "${TMP}/trace"
expect "trace: the configuration is not in it" "0" grep -c CANARY "${TMP}/trace"

summary
