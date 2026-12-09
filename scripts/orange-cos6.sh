#!/bin/bash
# Marque en CoS/PCP 6 uniquement DHCPv4, ARP, DHCPv6 et ICMPv6 sortant sur le VLAN 832.
# Repose sur "egress-qos '6:6'" configuré sur le vif (priorité interne 6 -> PCP 6).
# Le trafic forwardé LAN->WAN garde une priorité interne 0, donc PCP 0 (débit plein).
# Seuls les paquets sélectionnés ci-dessous se voient attribuer la priorité 6.
IF=${1:-eth1.832}
ip link show dev "$IF" >/dev/null 2>&1 || { logger -t orange-cos6 "$IF absent"; exit 0; }
tc qdisc del dev "$IF" clsact 2>/dev/null
tc qdisc add dev "$IF" clsact
tc filter add dev "$IF" egress pref 10 protocol ip   u32 match ip protocol 17 0xff match ip dport 67 0xffff action skbedit priority 0:6
tc filter add dev "$IF" egress pref 20 protocol arp  u32 match u32 0 0 action skbedit priority 0:6
tc filter add dev "$IF" egress pref 30 protocol ipv6 u32 match ip6 protocol 17 0xff match ip6 dport 547 0xffff action skbedit priority 0:6
tc filter add dev "$IF" egress pref 40 protocol ipv6 u32 match ip6 protocol 58 0xff action skbedit priority 0:6
logger -t orange-cos6 "filtres CoS 6 installés sur $IF"
exit 0
