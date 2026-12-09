#!/bin/bash
# Lancé en ExecStartPre du service orange-dhcp6 : génère la conf dhclient -6.
. /config/scripts/orange/orange.env
IF=$WAN_IF
mkdir -p /run/orange
# Forcer un Solicit propre à chaque démarrage : sans ça, dhclient -6 relit un ancien
# bail et tente un Rebind du /56 périmé. Si Orange ne répond pas au Rebind, aucun
# BOUND6 n'est émis et le préfixe n'est jamais posé sur le LAN. On purge donc le bail.
rm -f /run/orange/dhclient6_${IF}.leases /config/scripts/orange/dhclient6_${IF}.leases
/bin/bash /config/scripts/orange/orange-cos6.sh "$IF"
# attendre une adresse link-local valide (non tentative) sur le WAN
for i in $(seq 1 60); do
    ip -6 addr show dev "$IF" scope link 2>/dev/null | grep -q 'inet6 fe80' && \
    ! ip -6 addr show dev "$IF" scope link | grep -q tentative && break
    sleep 1
done
# attendre que le bail IPv4 soit actif : Orange ne délègue le préfixe (IA_PD) qu'une fois
# la ligne authentifiée en DHCPv4. Sans cette attente, un Solicit trop précoce au boot
# repart sans préfixe. On patiente jusqu'à 120 s pour une adresse globale "dynamic".
for i in $(seq 1 120); do
    ip -4 addr show dev "$IF" scope global 2>/dev/null | grep -q 'inet .* dynamic' && break
    sleep 1
done
if [ -n "$OPT11_HEX" ]; then
    AUTH=$(printf '%s' "$OPT11_HEX" | tr -dc '0-9a-fA-F' | sed 's/\(..\)/\1:/g;s/:$//')
elif [ -n "$OPT90_HEX" ]; then
    # Pas d'option 11 capturée : l'option 11 DHCPv6 a la même charge que l'option 90 DHCPv4
    AUTH=$(printf '%s' "$OPT90_HEX" | tr -dc '0-9a-fA-F' | sed 's/\(..\)/\1:/g;s/:$//')
else
    AUTH=$(/usr/bin/python3 /config/scripts/orange/orange-auth.py) || exit 1
fi
UC_HEX=$(printf '%s' "${USER_CLASS#+}" | od -An -tx1 -v | tr -s ' \n' ':' | sed 's/^://;s/:$//')
UC_LEN=$(printf '%02x' $(( ${#USER_CLASS} - 1 )))
cat > /run/orange/dhclient6_${IF}.conf <<CONF
option dhcp6.auth code 11 = string;
option dhcp6.userclass code 15 = string;
option dhcp6.vendorclass code 16 = string;

interface "${IF}" {
    send dhcp6.client-id 00:03:00:01:${LIVEBOX_MAC};
    send dhcp6.vendorclass 00:00:04:0e:00:05:73:61:67:65:6d;
    send dhcp6.userclass 00:${UC_LEN}:${UC_HEX};
    send dhcp6.auth ${AUTH};
    also request dhcp6.auth, dhcp6.vendor-opts;
}
CONF
logger -t orange-dhcp6 "configuration générée"
exit 0
