# T9887 route-mode XFRM regression

Use a disposable x86-64 Linux VM with at least five vCPUs numbered from 0.
Run as root. The runner uses new network, mount and PID namespaces. The guest
needs Bash, iproute2, util-linux, coreutils, awk, grep, od, xargs, veth, tun,
vhost-net, AF_PACKET, IPv4 and IPv6 XFRM ESP, and AES-GCM. Load the kernel
modules before starting the tests. The test generates ephemeral SAs locally.

Set ROOT to a trusted extracted VyOS root containing VPP 25.10, vppctl,
tcpdump and matching plugins including ping, AF_PACKET, linux-cp and ACL.
Set BUILD to a directory containing the rebuilt linux_nl_plugin.so. A
matching liblcp.so.25.10.0 in BUILD is overlaid if supplied. Keep ROOT
separate from the running VM root. Only use a disposable test filesystem.

~~~bash
bash tests/T9887/run.sh "$ROOT" "$BUILD"
# Or reproduce just the two failures
for mode in wildcard recreate; do
  timeout 30 unshare -mnpf --mount-proc bash tests/T9887/rekey.sh "$ROOT" "$BUILD" "$mode" 17
done
~~~

The test starts with input SPI 101 and output 102, then overlaps 103 and 104.
A wildcard template keeps 102 until retirement. A withdrawn last selector
must remove protection even if another state arrives. Restoring the policy
must recover the interface and both live inputs. After retirement expect
only input 103 and output 104 in protection and in the VPP SA pool. Finally
withdraw the policy and delete both states. No interface or SA should remain.

The suite also covers request ID 273, reversed retirement, IPv6, a wildcard
without a fresh policy event, two possible replacements, a pinned SPI,
two destination selectors and an outbound-first install. The IPv4 wildcard,
no-refresh, recreate and gap cases send three probes to a one-way veth sink
and verify the outer ESP SPI on each frame. No echo replies are expected.
The optional pinned mode requires the separate worker configuration patch
and is excluded from the standalone runner.

This fixture does not exercise IKE negotiation, netlink dump recovery,
hardware acceleration or bidirectional traffic under load.
