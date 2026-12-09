#!/bin/bash
# /config/scripts/orange/install.sh
# Appelé à chaque démarrage depuis /config/scripts/vyos-postconfig-bootup.script
# (une fois la config VyOS appliquée). /etc et /usr ne survivent pas aux
# mises à jour d'image : on recrée donc tout à chaque boot depuis /config.
. /config/scripts/orange/orange.env
D=/config/scripts/orange

chmod 600 $D/orange.env
install -m 755 $D/orange-dhcp6-script /usr/local/sbin/orange-dhcp6-script

# 1) DHCPv4 : on garde le dhclient de VyOS, on lui ajoute un ExecStartPre
#    qui injecte l'option 90 et pose les filtres CoS 6.
mkdir -p "/etc/systemd/system/dhclient@${WAN_IF}.service.d"
cat > "/etc/systemd/system/dhclient@${WAN_IF}.service.d/20-orange.conf" <<UNIT
[Service]
ExecStartPre=/bin/bash $D/orange-dhcp4-patch.sh ${WAN_IF}
UNIT

# 2) DHCPv6 : dhclient -6 dédié (le client WIDE dhcp6c de VyOS ne sait pas
#    envoyer les options 11/15/16).
cat > /etc/systemd/system/orange-dhcp6.service <<UNIT
[Unit]
Description=DHCPv6-PD Orange sur ${WAN_IF}
After=vyos-router.service
StartLimitIntervalSec=0

[Service]
Type=exec
ExecStartPre=/bin/bash $D/orange-dhcp6-conf.sh
ExecStart=/sbin/dhclient -6 -P -d -nw -cf /run/orange/dhclient6_${WAN_IF}.conf -pf /run/orange/dhclient6_${WAN_IF}.pid -lf /run/orange/dhclient6_${WAN_IF}.leases -sf /usr/local/sbin/orange-dhcp6-script ${WAN_IF}
Restart=always
RestartSec=10
UNIT

systemctl daemon-reload
logger -t orange "install.sh : unités systemd installées"
