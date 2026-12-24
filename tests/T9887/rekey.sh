#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Control-plane regression for T9887. OpenAI Codex assisted with this test.
# Run in a disposable Linux VM. No physical NICs or router configuration.
# Invoke with timeout 30 unshare -mnpf --mount-proc bash rekey.sh ROOT BUILD MODE REQID
set -euo pipefail
r=$(realpath "${1:?extracted build root}")
fix=$(realpath "${2:?review binaries}")
[[ "$r" != / && -f "$r/usr/bin/vpp" ]]
[[ $$ == 1 && $(ip -o link show | awk '{print $2}') == lo: ]]
mode=$3
case "$mode" in normal|reverse|wildcard|no-refresh|ipv6|recreate|ipv6-recreate|ipv6-wildcard|pinned|gap|ambiguous|selectors|out-first|pin-only) ;; *) exit 2;; esac
req=${4:-17}
[[ $req == 17 || $req == 273 ]] || exit 2
lib=$r/usr/lib/x86_64-linux-gnu
mount --make-rprivate /
mount -t tmpfs tmpfs "$r/sys"
mkdir -p "$r/sys/devices/system"
mount --bind /sys/devices/system "$r/sys/devices/system"
mount -o remount,ro,bind "$r/sys/devices/system"
mount -t proc proc "$r/proc"
mount -t tmpfs tmpfs "$r/run"
mount -t tmpfs tmpfs "$r/dev"
mkdir "$r/run/vpp" "$r/dev/shm" "$r/dev/net"
for node in null zero random urandom net/tun vhost-net; do
  touch "$r/dev/$node"
  mount --bind "/dev/$node" "$r/dev/$node"
done
plugin=$fix/linux_nl_plugin.so
if [[ -f $fix/liblcp.so.25.10.0 ]]; then mount --bind "$fix/liblcp.so.25.10.0" "$lib/liblcp.so.25.10.0"; fi
mount --bind "$plugin" "$lib/vpp_plugins/linux_nl_plugin.so"
kind=ipsec

cat >"$r/run/startup" <<VPP
unix {
  nodaemon
  cli-listen /run/vpp/cli.sock
}
cpu { main-core 0 corelist-workers 1-4 }
plugins {
  plugin default { disable }
  plugin af_packet_plugin.so { enable }
  plugin ping_plugin.so { enable }
  plugin acl_plugin.so { enable }
  plugin linux_cp_plugin.so { enable }
  plugin mss_clamp_plugin.so { enable }
  plugin linux_nl_plugin.so { enable }
}
linux-xfrm-nl {
  enable-route-mode-ipsec
  interface $kind
}
VPP
if [[ $mode == pinned ]];then
  echo 'linux-xfrm-workers { inbound-worker 2 outbound-worker 0 }' >>"$r/run/startup"
fi
ulimit -c 0
log=$r/run/vpp.log
chroot "$r" /usr/bin/vpp -c /run/startup >"$log" 2>&1 &
vp=$!
trap 'kill "$vp" 2>/dev/null || true' EXIT
cli(){ chroot "$r" /usr/bin/vppctl "$@" | tr -d '\r'; }
for i in {1..60}; do [[ -S "$r/run/vpp/cli.sock" ]] && break; sleep .2; done

cli show threads | grep vpp_wk_3 >/dev/null
ip link add test0 type veth peer name sink0
ip link set sink0 up
ip link set test0 up
cli create host-interface name test0 >/dev/null
cli set interface state host-test0 up
cli lcp create host-test0 host-if pair0
ip link set pair0 up
if [[ $mode == ipv6* ]];then
  base=2001:db8:2::
  localnet=2001:db8:3::/64
  othernet=2001:db8:4::2/128
  ip -6 addr add 2001:db8:2::1/64 dev pair0 nodad
else
  base=192.0.2.
  localnet=198.51.100.0/24
  othernet=203.0.113.2/32
  ip addr add 192.0.2.1/24 dev pair0
fi
for i in {1..40}; do
  addr=$(cli show interface address host-test0)
  [[ $addr == *"${base}1/"* ]] && break
  sleep .1
done
[[ $addr == *"${base}1/"* ]] || { echo 'interface address not mirrored';exit 1; }
add(){
  ip xfrm state add src "${base}$1" dst "${base}$2" proto esp spi "$3" mode tunnel reqid "$req" replay-window 32 aead 'rfc4106(gcm(aes))' "0x$(od -An -N36 -tx1 /dev/urandom | tr -d ' \n')" 128
}
policy(){
  local spi=(spi "$1")
  if [[ $mode == *wildcard || $mode == no-refresh || $mode == ambiguous ]];then spi=();fi
  ip xfrm policy update src "$localnet" dst "$othernet" dir out tmpl src "${base}1" dst "${base}2" proto esp "${spi[@]}" reqid "$req" mode tunnel
}
del(){
  ip xfrm state delete src "${base}$1" dst "${base}$2" proto esp spi "$3"
}
withdraw(){
  ip xfrm policy delete src "$localnet" dst "$othernet" dir out
}
bound(){
  cli show ipsec protect | awk '
    /^ipsec/ {iface=$1}
    $1=="output-sa:" {dir="out"}
    $1=="input-sa:" {dir="in"}
    $2=="sa" {print iface,dir,$6}' | LC_ALL=C sort | xargs
}
expect(){
  local seen want='' id
  local -a words
  read -r -a words <<<"$1"
  for ((id=0; id < ${#words[@]}; id+=2)); do
    want+="ipsec$req ${words[id]} ${words[id+1]} "
  done
  want=$(echo "$want" | xargs)
  for i in {1..45}; do
    seen=$(bound)
    if [[ $seen == "$want" ]]; then echo "$2: [$seen]"; return; fi
    sleep .1
  done
  echo "$2 expected [$want] observed [$seen]"
  return 1
}
interface(){
  local found
  for i in {1..45}; do
    found=$(cli show interface | awk -v n="ipsec$req" '$1==n {print $3}')
    [[ $found == "$1" ]] && return
    sleep .1
  done
  echo "ipsec$req expected [$1] observed [$found]"
  return 1
}
states(){
  local seen
  for i in {1..45}; do
    seen=$(cli show ipsec sa | awk '$2=="sa"{print $6}' | sort -n | xargs)
    [[ $seen == "$1" ]] && return
    sleep .1
  done
  echo "expected SA pool [$1] observed [$seen]"
  return 1
}
if [[ $mode == out-first ]]; then
  add 1 2 102
  states '102'
  policy 102
  add 2 1 101
else
  add 2 1 101
  add 1 2 102
  policy 102
fi
expect 'in 101 out 102' original
if [[ $mode == selectors ]]; then
  othernet=203.0.113.3/32
  policy 102
  withdraw
  states '101 102'
  expect 'in 101 out 102' shared
  othernet=203.0.113.2/32
fi
if [[ $mode == gap ]]; then
  withdraw
  expect '' withdrawn
fi
add 2 1 103
add 1 2 104
states '101 102 103 104'
if [[ $mode == gap ]]; then
  expect '' 'SA adds during withdrawal'
else
  expect 'in 101 in 103 out 102' overlap
fi
if [[ $mode == *recreate ]]; then
  withdraw
  expect '' withdrawn
  interface up
fi
if [[ $mode == ambiguous ]]; then
  add 1 2 106
  states '101 102 103 104 106'
  del 1 2 102
  expect '' 'no arbitrary output'
  del 1 2 106
  states '101 103 104'
  policy 104
elif [[ $mode == pin-only ]]; then
  del 1 2 102
  expect '' 'no wildcard fallback on an explicit selector'
  policy 104
elif [[ $mode != no-refresh ]]; then
  policy 104
fi
if [[ $mode == *wildcard || $mode == no-refresh ]]; then
  expect 'in 101 in 103 out 102' 'wildcard holds current output'
else
  expect 'in 101 in 103 out 104' 'policy chose replacement'
fi
if [[ $mode == reverse ]]; then
  del 2 1 101
  del 1 2 102
else
  if [[ $mode != ambiguous && $mode != pin-only ]]; then del 1 2 102; fi
  del 2 1 101
fi
[[ $(ip xfrm state count | awk '{print $NF}') == 2 ]]
expect 'in 103 out 104' final
states '103 104'
interface up
# A one-way sink deliberately cannot reply. Count actual ESP frames on
# the far end of the veth, independent of the protection display.
if [[ $mode == wildcard || $mode == no-refresh || $mode == recreate || $mode == gap ]]; then
  cli set ip neighbor host-test0 192.0.2.2 02:22:33:44:55:66
  timeout 7 chroot "$r" /usr/bin/tcpdump -Z root -p -nn -i sink0 -c 3 \
    'ip proto 50 and dst 192.0.2.2' >"$r/run/observed" 2>"$r/run/ready" &
  cap=$!
  for i in {1..100}; do
    grep -q 'listening on' "$r/run/ready" && break
    sleep .02
  done
  grep -q 'listening on' "$r/run/ready"
  cli ping 203.0.113.2 source host-test0 repeat 3 interval 0.05 >/dev/null
  wait "$cap" || { cat "$r/run/ready"; exit 1; }
  [[ $(grep -cF 'ESP(spi=0x00000068,' "$r/run/observed") == 3 ]]
  echo 'Observed three ESP packets on replacement SPI 104'
fi
owners(){
  cli show ipsec sa detail | awk '
    /^\[[0-9]+\] sa / {spi=$6; id=$3; dir=($0~/inbound/?"inbound":"outbound")}
    $1==dir && /thread-index:/ {split($2,v,":"); print spi,dir,v[2],id}' | sort -n
}

if [[ $mode == pinned ]];then
  [[ $(owners|cut -d' ' -f1-3|xargs) == '103 inbound 3 104 outbound 1' ]] || { echo 'thread mismatch';exit 1; }
fi
withdraw
expect '' 'last selector withdrawn'
del 1 2 104
del 2 1 103
states ''
interface ''
kill -0 "$vp"
echo "PASS $mode $req"
