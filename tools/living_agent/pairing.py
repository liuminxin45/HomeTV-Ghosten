"""Per-installation mutual TLS and local provisioning. No global trust-store changes."""

from __future__ import annotations

import csv
import datetime as dt
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import ssl
import subprocess
import time

import psutil
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization as ser
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID


PAIR_URI = 'content://local.ghosten.living.pair/agent'
DEFAULT_PORT = 17854
DEFAULT_ROOT = Path(os.environ.get('LOCALAPPDATA', Path.home() / '.local' / 'share')) / 'GhostenTV' / 'living-agent-v1'
NO_WINDOW = getattr(subprocess, 'CREATE_NO_WINDOW', 0)
SWITCHES = ('identify', 'management', 'titles', 'autoApply', 'importShares', 'metadata')


def private_dir(path: Path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    if os.name == 'nt':
        # Scope the ACL change to this application's own state folder.
        opts = {'check': True, 'creationflags': NO_WINDOW, 'stderr': subprocess.DEVNULL}
        raw = subprocess.check_output(['whoami.exe', '/user', '/fo', 'csv', '/nh'],
                                      creationflags=NO_WINDOW)
        sid = next(csv.reader([raw.decode('utf8', errors='replace')]))[-1]
        if not re.fullmatch(r'S-1-[\d-]+', sid):
            raise ValueError('no-user-sid')
        subprocess.run(['icacls.exe', str(path), '/inheritance:r', '/grant:r', f'*{sid}:(OI)(CI)F'],
                       stdout=subprocess.DEVNULL, **opts)
    else:
        path.chmod(0o700)


def encode(obj):
    return json.dumps(obj, ensure_ascii=False, allow_nan=False, separators=(',', ':')).encode('utf8')


def save(root: Path, config):
    tmp = root / f'.{secrets.token_hex(8)}.tmp'
    try:
        tmp.write_bytes(encode(config))
        # A simultaneous Windows reader can briefly deny an atomic replace.
        # Keep the prior config intact and retry only sharing/access errors.
        for delay in (0.03, 0.08, 0.2, None):
            try:
                tmp.replace(root / 'config.json')
                break
            except PermissionError as exc:
                if delay is None or getattr(exc, 'winerror', None) not in (5, 32, 33):
                    raise
                time.sleep(delay)
    finally:
        tmp.unlink(missing_ok=True)


def load(root: Path):
    cfg = json.loads((root / 'config.json').read_bytes())
    # 1.5.4 had no separate grant for title lookups.
    cfg.setdefault('metadata', False)
    return cfg


def interface_for(host=None, name=None):
    """Resolve only the selected interface. Do not walk to another adapter on failure."""
    for nic, addresses in psutil.net_if_addrs().items():
        if name is not None and name != nic:
            continue
        for addr in addresses:
            if not addr.netmask or (host is not None and host != addr.address):
                continue
            try:
                ip = ipaddress.IPv4Interface(f'{addr.address}/{addr.netmask}')
            except ValueError:
                continue
            if ip.ip.is_loopback or any(ip.ip in ipaddress.ip_network(cidr)
                                        for cidr in ('10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16')):
                return nic, str(ip.ip), str(ip.network)
    raise ValueError('selected-private-ip-unavailable')


def pair(root: Path, host: str, port: int = DEFAULT_PORT, owner='家庭'):
    nic, host, network = interface_for(host=host)
    if not 1024 <= port < 65535:
        raise ValueError('bad-port')
    if (root / 'config.json').exists():
        previous = load(root)
        if not previous.get('revoked'):
            raise ValueError('already-paired')
        if not all(k in previous for k in ('grantRef', 'serverFingerprint', 'adminFingerprint')):
            raise ValueError('unrecognized-state')
    elif root.exists() and any(root.iterdir()):
        raise ValueError('nonempty-state-directory')
    private_dir(root)
    now = dt.datetime.now(dt.timezone.utc)
    name = 'g-' + secrets.token_hex(8) + '.local'

    def key():
        return ec.generate_private_key(ec.SECP256R1())

    def private(k):
        return k.private_bytes(ser.Encoding.PEM, ser.PrivateFormat.PKCS8, ser.NoEncryption())

    def pem(c):
        return c.public_bytes(ser.Encoding.PEM)

    ca_key = key()
    issuer = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, f'Ghosten {name}')])

    def issue(subject, public, *, ca=False, server=False):
        usage = x509.KeyUsage(digital_signature=True, content_commitment=False,
                              key_encipherment=False, data_encipherment=False, key_agreement=False,
                              key_cert_sign=ca, crl_sign=ca, encipher_only=False, decipher_only=False)
        builder = (x509.CertificateBuilder().subject_name(subject).issuer_name(issuer)
                   .public_key(public).serial_number(x509.random_serial_number())
                   .not_valid_before(now - dt.timedelta(minutes=5))
                   .not_valid_after(now + dt.timedelta(days=730))
                   .add_extension(x509.BasicConstraints(ca=ca, path_length=0 if ca else None), critical=True)
                   .add_extension(usage, critical=True)
                   .add_extension(x509.SubjectKeyIdentifier.from_public_key(public), critical=False)
                   .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(ca_key.public_key()), critical=False))
        if not ca:
            eku = ExtendedKeyUsageOID.SERVER_AUTH if server else ExtendedKeyUsageOID.CLIENT_AUTH
            builder = builder.add_extension(x509.ExtendedKeyUsage([eku]), critical=False)
        if server:
            sans = [x509.DNSName(name), x509.IPAddress(ipaddress.ip_address(host))]
            if host != '127.0.0.1':
                sans.append(x509.IPAddress(ipaddress.ip_address('127.0.0.1')))
            builder = builder.add_extension(x509.SubjectAlternativeName(sans), critical=False)
        return builder.sign(ca_key, hashes.SHA256())

    ca = pem(issue(issuer, ca_key.public_key(), ca=True))
    (root / 'ca.pem').write_bytes(ca)
    cfg = {'v': 1, 'host': host, 'port': port, 'serverName': name, 'grantRef': 'g_' + secrets.token_hex(16)}
    tv = dict(cfg, owner=owner, caPem=ca.decode('ascii'))
    cfg.update(nic=nic, network=network, revoked=False, **dict.fromkeys(SWITCHES, False))
    for role in ('server', 'admin', 'tv'):
        k = key()
        subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, name if role == 'server' else role)])
        cert = issue(subject, k.public_key(), server=(role == 'server'))
        cfg[role + 'Fingerprint'] = hashlib.sha256(cert.public_bytes(ser.Encoding.DER)).hexdigest()
        if role == 'tv':
            tv.update(certPem=pem(cert).decode('ascii'), keyPem=private(k).decode('ascii'))
        else:
            (root / (role + '.pem')).write_bytes(pem(cert) + private(k))
    save(root, cfg)
    # CA signing key and TV private key never stored in server state.
    return tv


def tls(root, role):
    if role == 'server':
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.verify_mode = ssl.CERT_REQUIRED
    else:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_verify_locations(cafile=str(root / 'ca.pem'))
    ctx.load_cert_chain(str(root / (role + '.pem')))
    return ctx


def adb_pair(exe, serial, tv=None):
    if not re.fullmatch(r'[0-9A-Za-z_.:-]{1,128}', serial):
        raise ValueError('invalid-adb-serial')

    def run(action, data=b''):
        result = subprocess.run(
            [exe, '-s', serial, 'shell', 'content', action, '--uri', PAIR_URI],
            input=data, capture_output=True, timeout=20, creationflags=NO_WINDOW)
        if result.returncode or re.search(rb'Exception|Error while|adb: error', result.stdout + result.stderr):
            raise ValueError('adb-' + action + '-failed')
        return result.stdout

    if tv is None:
        run('delete')
    else:
        run('write', encode(tv))
    for _ in range(10):
        try:
            receipt = json.loads(run('read'))
            if tv is None and receipt.get('paired') is False:
                return
            if tv and receipt.get('paired') is True and receipt.get('grantRef') == tv['grantRef']:
                return
        except (ValueError, AttributeError):
            pass
        time.sleep(.2)
    raise ValueError('pairing-not-confirmed')
