#!/usr/bin/env python3
# Génère la valeur d'authentification Orange (option DHCPv4 90 / DHCPv6 11).
# Format : 11 octets à zéro + 1a 09 00 00 05 58 01 03 41
#          + 01 <len> login(fti/...) + 3c 12 <sel 16 o> + 03 13 <octet> md5(octet+mdp+sel)
# Usage : orange-auth.py                (lit LOGIN/PASSWORD dans orange.env)
#         orange-auth.py fti/xxxx motdepasse
import hashlib, os, sys

def load_env(path):
    env = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith('#') or '=' not in line:
                continue
            k, v = line.split('=', 1)
            env[k.strip()] = v.strip().strip('"').strip("'")
    return env

def option90(login, password, salt=None, byte=None):
    salt = salt if salt is not None else os.urandom(16)
    byte = byte if byte is not None else os.urandom(1)[0]
    l = login.encode()
    digest = hashlib.md5(bytes([byte]) + password.encode() + salt).digest()
    data = (bytes(11) + bytes.fromhex('1a0900000558010341')
            + bytes([0x01, 2 + len(l)]) + l
            + bytes([0x3c, 2 + len(salt)]) + salt
            + bytes([0x03, 2 + 1 + len(digest)]) + bytes([byte]) + digest)
    return ':'.join(f'{b:02x}' for b in data)

if __name__ == '__main__':
    if len(sys.argv) == 3:
        login, password = sys.argv[1], sys.argv[2]
    else:
        env = load_env(os.environ.get('ORANGE_ENV', '/config/scripts/orange/orange.env'))
        login, password = env['LOGIN'], env['PASSWORD']
    if not login.startswith('fti/'):
        sys.exit("LOGIN doit commencer par fti/")
    print(option90(login, password))
