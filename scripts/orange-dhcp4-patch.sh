#!/bin/bash
# Lancé en ExecStartPre de dhclient@eth1.832 : ajoute l'option 90 et l'option 77
# (user-class avec son octet de longueur) au fichier généré par VyOS.
. /config/scripts/orange/orange.env
IF=${1:-$WAN_IF}
CONF=/run/dhclient/dhclient_${IF}.conf
[ -f "$CONF" ] || exit 0
/bin/bash /config/scripts/orange/orange-cos6.sh "$IF"
if [ -n "$OPT90_HEX" ]; then
    # Mode rejeu : on normalise la chaîne capturée en hexa séparé par ':'
    OPT90=$(printf '%s' "$OPT90_HEX" | tr -dc '0-9a-fA-F' | sed 's/\(..\)/\1:/g;s/:$//')
else
    OPT90=$(/usr/bin/python3 /config/scripts/orange/orange-auth.py) || exit 1
fi
# Option 77 : VyOS ne peut pas l'émettre correctement (le '+' est refusé par la CLI,
# et la forme hexa produit une ligne que dhclient rejette). On l'injecte donc ici.
sed -i '/send user-class/d' "$CONF"
sed -i '/rfc3118-authentication/d' "$CONF"
sed -i '1a option rfc3118-authentication code 90 = string;' "$CONF"
# après "require" (et donc après "request", sinon "also request" serait écrasé)
sed -i "/require subnet-mask;/a\\    send user-class \"${USER_CLASS}\";\\n    send rfc3118-authentication ${OPT90};\\n    also request rfc3118-authentication;" "$CONF"
logger -t orange-dhcp4 "options 77 + 90 ajoutées à $CONF"
exit 0
