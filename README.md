# vyos-orange : remplacer la Livebox par un routeur VyOS sur la fibre Orange

Ce projet permet de **brancher un routeur [VyOS](https://vyos.io) directement sur l'ONT Orange** (fibre FTTH) à la place de la Livebox 4, avec **Internet en IPv4 et en IPv6** (préfixe délégué /56).

Orange impose une série de contraintes protocolaires (VLAN 832, options DHCP 60/61/77/90, DHCPv6 avec options 11/15/16, marquage CoS 6…). VyOS en gère une partie nativement, mais pas tout. Ce dépôt fournit une poignée de scripts qui comblent les manques, sans modifier VyOS lui-même : ils vivent dans `/config` et sont réinstallés à chaque démarrage, donc ils **survivent aux mises à jour d'image**.

> **Périmètre** : Internet uniquement. La TV et la téléphonie (VoIP) Orange ne sont pas prises en charge.

## Sommaire

- [Prérequis](#prérequis)
- [1. Ce qu'Orange exige, et ce que VyOS sait faire](#1-ce-quorange-exige-et-ce-que-vyos-sait-faire)
- [2. Contenu du dépôt](#2-contenu-du-dépôt)
- [3. Authentification : calcul ou rejeu](#3-authentification--calcul-ou-rejeu)
- [4. Installation](#4-installation)
- [5. Vérifications](#5-vérifications)
- [6. Dépannage](#6-dépannage)
- [Sources et remerciements](#sources-et-remerciements)
- [Avertissement](#avertissement)
- [Licence](#licence)

## Prérequis

- Un abonnement **fibre Orange** (ou Sosh) avec ONT séparé (le boîtier fibre relié à la Livebox en Ethernet).
- Un routeur sous **VyOS rolling** récent (développé sur une rolling de décembre 2026, arm64 ; amd64 devrait se comporter à l'identique). `python3` et `dhclient` sont présents de base dans VyOS.
- Deux interfaces : une côté ONT (WAN, `eth1` dans les exemples) et une côté LAN (`eth0`).
- Vos **identifiants de connexion Orange** :
  - l'identifiant `fti/xxxxxxx` (courrier d'Orange) ;
  - **soit** le mot de passe de connexion associé, **soit** une capture réseau (Wireshark) des requêtes DHCP de votre Livebox (voir le mode rejeu, section 3).
- L'**adresse MAC de votre Livebox** (étiquette sous la box).
- Un accès au routeur depuis le LAN (SSH).

## 1. Ce qu'Orange exige, et ce que VyOS sait faire

| Exigence Orange | Valeur | VyOS natif ? |
|---|---|---|
| VLAN | 832 | oui (`vif 832`) |
| MAC WAN | celle de la Livebox (recommandé) | oui (`mac`) |
| Option 60 (vendor class) | `sagem` | oui (`dhcp-options vendor-class-id`) |
| Option 61 (client-id) | `01:` + MAC Livebox | oui (`dhcp-options client-id`, envoyé en hexa s'il contient des `:`) |
| Option 77 (user class) | `+FSVDSL_livebox.Internet.softathome.Livebox4` | **non** : la CLI refuse le `+`, injectée par `orange-dhcp4-patch.sh` (voir notes) |
| Option 90 (authentification) | calculée à partir de `fti/…` + mot de passe | **non** : script `orange-dhcp4-patch.sh` |
| CoS/PCP 6 sur DHCP, ARP, DHCPv6, ICMPv6 uniquement | | **à moitié** : `egress-qos` existe sur le vif, mais rien pour ne marquer que ces paquets : script `orange-cos6.sh` (tc) |
| DHCPv6 : DUID-LL (option 1), options 11, 15, 16 | | **non** : le client DHCPv6 de VyOS est WIDE dhcp6c, qui ne sait pas envoyer les options 11/15/16. On lance un `dhclient -6` à part (service `orange-dhcp6`) |
| Prefix delegation /56 | | fait par `orange-dhcp6-script` (un /64 posé sur le LAN) |
| Route IPv6 par défaut | `fe80::ba0:bab` sur le VLAN 832 | oui (route statique) |

Le principe : on garde le client DHCPv4 de VyOS (routes, distance, DNS restent gérés par VyOS) et on lui ajoute simplement les options 77 et 90 au démarrage, via un `ExecStartPre` systemd. Pour l'IPv6, un `dhclient -6` dédié obtient le préfixe et pose un /64 sur le LAN. Tous les fichiers vivent dans `/config/scripts/orange/`.

## 2. Contenu du dépôt

| Fichier | Rôle |
|---|---|
| `scripts/orange.env` | **À éditer** : login `fti/…`, mot de passe ou valeur capturée, MAC Livebox, interfaces |
| `scripts/orange-auth.py` | Calcule l'option 90 / option 11 (sel aléatoire à chaque démarrage du client) |
| `scripts/orange-cos6.sh` | Filtres tc : DHCPv4, ARP, DHCPv6, ICMPv6 en priorité interne 6 → PCP 6 |
| `scripts/orange-dhcp4-patch.sh` | Injecte les options 77 et 90 dans `/run/dhclient/dhclient_eth1.832.conf` avant chaque démarrage de dhclient |
| `scripts/orange-dhcp6-conf.sh` | Génère la conf `dhclient -6` (DUID-LL, options 11/15/16) |
| `scripts/orange-dhcp6-script` | Pose `<préfixe>::1/64` sur le LAN et relance radvd quand le préfixe change |
| `scripts/install.sh` | Crée le drop-in systemd de `dhclient@eth1.832` et le service `orange-dhcp6` |

> ⚠️ Une fois rempli, `orange.env` contient des secrets. Ne le committez jamais avec vos vraies valeurs, et ne publiez pas vos captures réseau.

## 3. Authentification : calcul ou rejeu

### Mode A : calcul (avec le mot de passe)

Renseignez `LOGIN` et `PASSWORD` dans `orange.env` et laissez `OPT90_HEX` vide. Une valeur fraîche est calculée à chaque démarrage du client DHCP.

Structure de l'option 90 :

```
00 × 11                                  en-tête RFC 3118 (vide)
1a 09 00 00 05 58 01 03 41               bloc fixe
01 <2+len(login)> <login "fti/xxxxxxx">
3c 12 <sel : 16 octets aléatoires>
03 13 <octet aléatoire> <MD5(octet + mot_de_passe + sel)>
```

Le script est validé contre les vecteurs de test du générateur de référence ([OtaK/orange-option-90-generator](https://github.com/OtaK/orange-option-90-generator), port Rust du jsfiddle de kgersen). Pour afficher une valeur à la main : `python3 orange-auth.py fti/xxxxxxx motdepasse`. La même valeur sert pour l'option 11 en DHCPv6.

Le mot de passe attendu est celui de la **connexion** (courrier Orange, ~~ou celui qui figure dans l'interface de la Livebox~~), pas celui de l'Espace Client.

### Mode B : rejeu (sans mot de passe, depuis une capture)

Le hash de l'option 90 est un MD5 à sens unique de `octet + mot_de_passe + sel`. On **ne peut donc pas** retrouver le mot de passe depuis une capture, ni recalculer une valeur fraîche. En revanche, on peut **rejouer à l'identique** la valeur capturée : le sel, l'octet et le hash restent figés, et Orange les valide côté serveur. En pratique cela fonctionne, avec deux réserves : le champ anti-rejeu reste constant (toléré à ce jour), et si Orange durcit le contrôle, il faudra le vrai mot de passe pour régénérer la valeur. Dès que vous l'avez, repassez en mode A (videz `OPT90_HEX`, remplissez `PASSWORD`).

À capturer : une requête DHCP de la **Livebox** (DISCOVER ou REQUEST) et, si possible, son SOLICIT/REQUEST DHCPv6.

**Option 90 (DHCPv4), dans Wireshark :**
1. Filtre d'affichage : `dhcp.option.type == 90`
2. Sélectionnez une requête de la Livebox, dépliez *Dynamic Host Configuration Protocol* → *Option: (90) Authentication*.
3. Clic droit sur la ligne *Option 90* → **Copy → … as a Hex Stream**.
4. Collez le résultat dans `OPT90_HEX` de `orange.env`. La valeur doit commencer par `00000000000000000000001a0900000558010341`, suivi de `01`, d'un octet de longueur, puis de `6674692f` (c'est `fti/`).

En ligne de commande (tshark), même résultat :
```
tshark -r capture.pcapng -Y "dhcp.option.type==90" -T fields -e dhcp.option.value
```

**Option 11 (DHCPv6), si capturée :**
1. Filtre : `dhcpv6.option.type == 11`
2. Dépliez *DHCPv6* → *Authentication*, clic droit → **Copy → … as a Hex Stream**, collez dans `OPT11_HEX`.
```
tshark -r capture.pcapng -Y "dhcpv6.option.type==11" -T fields -e dhcpv6.auth
```
Sans capture DHCPv6, laissez `OPT11_HEX` vide : les scripts réutilisent alors `OPT90_HEX` pour l'option 11 (même charge utile).

Profitez de la même capture pour vérifier, et reporter dans `orange.env` / la config VyOS :
- l'**option 61** (client-id) → confirme la MAC de la Livebox (`LIVEBOX_MAC`) ;
- l'**option 77** (user class) → doit correspondre à `USER_CLASS` (casse exacte) ;
- le **DUID** DHCPv6 (option 1) → doit être `00:03:00:01:` + la MAC Livebox.

> 🔒 Une capture de la Livebox contient vos identifiants d'authentification Orange (l'option 90/11 équivaut à une signature de votre mot de passe). Gardez-la pour vous.

## 4. Installation

Les exemples utilisent `eth1` côté ONT, `eth0` côté LAN et `192.168.1.1` comme adresse LAN du routeur : adaptez à votre matériel. Les adresses MAC et identifiants montrés sont des valeurs d'exemple.

### 4.1 Copier les scripts

Depuis votre poste, sur le LAN :

```
scp -r scripts vyos@192.168.1.1:/tmp/orange
```

Sur le routeur :

```
sudo mkdir -p /config/scripts/orange
sudo cp /tmp/orange/* /config/scripts/orange/
sudo nano /config/scripts/orange/orange.env      # login, MAC Livebox, puis OPT90_HEX (rejeu) OU PASSWORD (calcul)
sudo chmod 600 /config/scripts/orange/orange.env
sudo chmod 755 /config/scripts/orange/*.sh /config/scripts/orange/orange-dhcp6-script

# Test (uniquement en mode A, avec PASSWORD) : doit afficher une longue chaîne 00:00:...:1a:09:...
# En mode rejeu (OPT90_HEX rempli), sautez cette ligne.
sudo python3 /config/scripts/orange/orange-auth.py

# Lancement à chaque boot : TOUT en postconfig (une fois la config appliquée et /config
# monté). RIEN en preconfig : il tourne très tôt et s'est montré peu fiable pour lancer
# un script de /config. dhclient@eth1.832 est démarré par VyOS pendant l'application de
# la config (sans encore le drop-in) ; install.sh recrée le drop-in, puis on redémarre
# dhclient pour qu'il reparte avec les options 90/77 + CoS. Bref creux WAN au boot.
sudo tee -a /config/scripts/vyos-postconfig-bootup.script >/dev/null <<'HOOK'
/bin/bash /config/scripts/orange/install.sh
systemctl restart dhclient@eth1.832.service
systemctl restart orange-dhcp6.service
HOOK

# Première fois, sans reboot
sudo /bin/bash /config/scripts/orange/install.sh
sudo systemctl restart dhclient@eth1.832.service orange-dhcp6.service
```

### 4.2 Configuration VyOS

Remplacez `aa:bb:cc:dd:ee:ff` par la MAC de votre Livebox, la même que dans `orange.env`.

Le bloc ci-dessous suppose que le WAN était jusque-là sur `eth1` non taggé (par exemple derrière la Livebox). Les parties NAT et firewall sont des **exemples** : numéros de règles et noms de groupes dépendent de votre configuration. L'essentiel est de remplacer partout `eth1` par `eth1.832` comme interface WAN.

```
configure

# --- WAN : on quitte eth1 non taggé ---
delete interfaces ethernet eth1 address
delete interfaces ethernet eth1 dhcp-options
delete interfaces ethernet eth1 dhcpv6-options
delete interfaces ethernet eth1 ipv6
set interfaces ethernet eth1 description 'ONT Orange'
set interfaces ethernet eth1 mac 'aa:bb:cc:dd:ee:ff'

# --- VLAN 832 + DHCPv4 ---
set interfaces ethernet eth1 vif 832 description 'WAN Orange'
set interfaces ethernet eth1 vif 832 egress-qos '6:6'
set interfaces ethernet eth1 vif 832 address 'dhcp'
set interfaces ethernet eth1 vif 832 dhcp-options client-id '01:aa:bb:cc:dd:ee:ff'
set interfaces ethernet eth1 vif 832 dhcp-options vendor-class-id 'sagem'
set interfaces ethernet eth1 vif 832 dhcp-options default-route-distance '1'
# NOTE : pas de "dhcp-options user-class" ici (option 77) : voir les notes,
#        elle est injectée par orange-dhcp4-patch.sh.

# --- IPv6 : route par défaut vers le routeur Orange ---
set protocols static route6 ::/0 next-hop fe80::ba0:bab interface 'eth1.832'

# --- IPv6 LAN : annonces de routeur (radvd) ---
set service router-advert interface eth0 prefix ::/64

# --- NAT (exemple : adaptez le numéro de règle) ---
set nat source rule 100 outbound-interface name 'eth1.832'
set nat source rule 100 translation address 'masquerade'

# --- Firewall (exemple) : toute règle qui visait eth1 doit viser eth1.832 ---
# set firewall ipv4 input filter rule <n> inbound-interface name 'eth1.832'
# set firewall ipv6 input filter rule <n> inbound-interface name 'eth1.832'
# En IPv6, autorisez en entrée UDP 547 -> 546 sur eth1.832 (réponses DHCPv6)
# ainsi que l'ICMPv6, indispensables à dhclient -6 et au voisinage IPv6.

commit
save
exit

sudo systemctl start orange-dhcp6.service
```

> ⚠️ **Vérifiez votre firewall avant de brancher l'ONT.** Dès qu'une IP publique est obtenue, toute règle d'entrée trop large (SSH, interface web…) devient accessible depuis Internet. Restreignez l'administration aux interfaces internes.

### Notes

- **`egress-qos '6:6'`** : la priorité interne 6 est traduite en PCP 6 sur le VLAN (format `interne:PCP`). VyOS limite les deux chiffres à 0-7 (le message d'erreur qui indique « 0-9 » est faux, la vraie contrainte est `[:0-7 ]`). Ce n'est pas gênant : le trafic forwardé LAN→WAN garde une priorité interne 0 (→ PCP 0, débit plein), et les filtres tc de `orange-cos6.sh` sont les seuls à poser la priorité 6, uniquement sur DHCP, ARP, DHCPv6 et ICMPv6. Les priorités internes non mappées retombent à PCP 0.
- **Option 77 (user-class) injectée par le hook, pas par la CLI.** Orange attend `+FSVDSL_livebox.Internet.softathome.Livebox4`, où le `+` est en réalité l'octet de longueur (0x2b = 43, la taille de la chaîne qui suit). VyOS ne sait pas l'émettre : sa CLI refuse le `+` (« Invalid value »), et la seule autre forme acceptée, l'hexa `2b:46:…`, produit une ligne `send user-class 2b:46:…;` que dhclient rejette (« semicolon expected »). On ne met donc **pas** `user-class` dans la config VyOS ; `orange-dhcp4-patch.sh` ajoute directement `send user-class "+FSVDSL…";`, la forme que dhclient accepte. `vendor-class-id 'sagem'` et `client-id '01:…'` passent sans souci par la CLI. Pour un autre profil (Pro, Livebox 5/6…), changez `USER_CLASS` dans `orange.env`.
- Le DHCPv4 passe par une socket brute : il n'est pas filtré par le firewall. Les réponses DHCPv6 (UDP 547 vers 546), elles, doivent être autorisées en entrée pour `dhclient -6`.
- `router-advert interface eth0 prefix ::/64` suffit : radvd annonce automatiquement le /64 global que le script pose sur `eth0`. Une éventuelle ULA déjà configurée sur le LAN reste en place.
- **Pas de `dhcpv6-options` sur `eth1.832`** : la délégation est faite par le service `orange-dhcp6`. Si vous en remettez, le dhcp6c de VyOS se battra avec `dhclient -6` sur le port 546.
- **Bail DHCPv6 éphémère (important).** Le bail de `dhclient -6` est stocké sous `/run` (effacé à chaque boot) et purgé à chaque démarrage du service par `orange-dhcp6-conf.sh`. S'il était persistant, dhclient tenterait un *Rebind* de l'ancien /56 au lieu d'un *Solicit* neuf ; sans réponse d'Orange au Rebind, aucun `BOUND6` n'est émis et le préfixe n'est jamais posé sur le LAN. On force donc un Solicit propre à chaque fois.
- Si une commande VyOS sur `eth0` fait disparaître l'adresse IPv6 globale, `sudo systemctl restart orange-dhcp6` la remet.

## 5. Vérifications

```
# VLAN, MAC et mapping QoS
ip -d link show eth1.832          # attendu : egress-qos-map { 6:6 }, MAC Livebox
sudo tc -s filter show dev eth1.832 egress   # les compteurs doivent monter

# Options 77/90 bien injectées
sudo grep -E 'rfc3118|user-class' /run/dhclient/dhclient_eth1.832.conf
journalctl -b -u dhclient@eth1.832 --no-pager | tail -30

# Bail IPv4
show dhcp client leases
show interfaces ethernet eth1 vif 832
show ip route 0.0.0.0/0

# DHCPv6 / préfixe délégué
systemctl status orange-dhcp6 --no-pager
journalctl -b -t orange-dhcp6 --no-pager
sudo grep -A3 iaprefix /run/orange/dhclient6_eth1.832.leases
ip -6 addr show dev eth0           # attendu : une adresse globale 2a01:cb…::1/64
show ipv6 route ::/0

# CoS 6 sur le fil (cherchez "vlan 832, p 6" sur DHCP/ARP/NS, "p 0" sur le reste)
sudo tcpdump -eni eth1 -c 30 'vlan 832 and (arp or port 67 or port 68 or port 546 or port 547 or icmp6)'

# Connectivité
ping -c3 1.1.1.1
ping -6 -c3 2606:4700:4700::1111
```

Depuis un PC du LAN : il doit recevoir une IPv6 en `2a01:cb…` par SLAAC, et https://test-ipv6.com doit donner 10/10.

## 6. Dépannage

| Symptôme | Cause probable |
|---|---|
| Aucun OFFER | option 90 (login ou mot de passe), MAC/client-id, ou CoS absente : vérifiez les compteurs tc et le tcpdump |
| IP en 172.16.x.x ou 172.19.x.x | « parking » Orange : une option est incohérente. Corrigez, puis `sudo systemctl restart dhclient@eth1.832` |
| IPv4 OK mais aucun `iaprefix` | option 11, DUID (`00:03:00:01:` + MAC Livebox) ou user-class ; regardez `journalctl -t orange-dhcp6` et `sudo tcpdump -vvni eth1.832 port 546 or port 547` |
| IPv6 sur le LAN mais pas de sortie | route `::/0 via fe80::ba0:bab` absente ou règle firewall IPv6 |

Après modification de `orange.env` : `sudo systemctl restart dhclient@eth1.832 orange-dhcp6`.

Conseil : gardez la Livebox à portée de main pendant le premier essai, elle se rebranche en 30 secondes. Administrez le routeur depuis le LAN : un WAN cassé ne vous coupe pas l'accès.

## Sources et remerciements

Ce travail s'appuie largement sur celui de la communauté, en particulier des membres de [lafibre.info](https://lafibre.info) :

- Exigences protocolaires Orange (CoS 6, DUID-LL, option 61 obligatoire, parking) : https://lafibre.info/remplacer-livebox/durcissement-du-controle-de-loption-9011-et-de-la-conformite-protocolaire/
- Structure de l'option 90 : https://lafibre.info/remplacer-livebox/cacking-nouveau-systeme-de-generation-de-loption-90-dhcp/ et https://github.com/OtaK/orange-option-90-generator (d'après le jsfiddle de kgersen)
- dhclient v4/v6 sous Linux avec Orange (Vincent Bernat) : https://vincent.bernat.ch/en/blog/2019-orange-livebox-linux
- Options DHCPv6 15/16, CoS : https://cyayon.github.io/orange/Bring%20Your%20Own%20Router%20Orange%20ISP.html
- Commandes VyOS `dhcp-options` / `vif` : https://docs.vyos.io/en/1.5/configuration/interfaces/ethernet.html et les modèles de `vyos-1x` (branche current : `data/templates/dhcp-client/ipv4.j2`, `interface-definitions/include/interface/vif.xml.i`)
- VyOS conserve WIDE dhcp6c : https://clone.vyos.dev/T7807

## Avertissement

Projet personnel, non affilié à Orange ni à VyOS. Remplacer la Livebox n'est pas une configuration supportée par Orange : en cas de souci sur la ligne, rebranchez la Livebox avant de contacter l'assistance. Les exigences d'Orange évoluent et ces scripts peuvent cesser de fonctionner du jour au lendemain. Utilisation à vos risques, sans aucune garantie.

N'utilisez que **vos propres** identifiants de connexion.

## Licence

Distribué sous licence [MIT](LICENSE). Contributions et retours bienvenus (issues, pull requests), notamment pour d'autres versions de VyOS ou de Livebox.
