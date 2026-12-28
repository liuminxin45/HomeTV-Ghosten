"""PC-only provisioning. No DSM connection or changes to the Living Agent grant."""

import argparse
import csv
import datetime as dt
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import stat
import subprocess
import tempfile

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID, ExtendedKeyUsageOID

PEM = serialization.Encoding.PEM
MATERIAL = ("server.key", "server.crt", "token.txt")
DEFAULT_AGENT = Path(os.environ.get("LOCALAPPDATA", Path.home() / ".local" / "share")) / "GhostenTV" / "living-agent-v1"


class Refused(Exception):
    pass


def require(ok, reason):
    if not ok:
        raise Refused(reason)


def checked(path, directory=False):
    try:
        info = path.lstat()
    except FileNotFoundError:
        return False
    require(not getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT, "unsafe-path")
    if directory:
        require(stat.S_ISDIR(info.st_mode), "unsafe-directory")
    else:
        require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and info.st_size <= 65536, "unsafe-file")
    return True


def read_json(path):
    def unique(pairs):
        value = dict(pairs)
        require(len(value) == len(pairs), "duplicate-key")
        return value

    require(checked(path), "missing-config")
    result = json.loads(path.read_bytes(), object_pairs_hook=unique)
    require(type(result) is dict, "invalid-config")
    return result


def active_grant(agent):
    cfg = read_json(agent / "config.json")
    grant = cfg.get("grantRef")
    require(
        not cfg.get("revoked") and isinstance(grant, str) and re.fullmatch("g_[a-f0-9]{32}", grant), "grant-inactive"
    )
    return grant


def credentials(host):
    now = dt.datetime.now(dt.timezone.utc)
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Living Cache")])
    cert = (
        x509.CertificateBuilder()
        .subject_name(name)
        .issuer_name(name)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - dt.timedelta(days=1))
        .not_valid_after(now + dt.timedelta(days=1095))
        .add_extension(x509.SubjectAlternativeName([x509.IPAddress(host)]), critical=False)
        .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
        .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
        .sign(key, hashes.SHA256())
    )
    return (
        key.private_bytes(PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()),
        cert.public_bytes(PEM),
        secrets.token_hex(32).encode("ascii"),
    )


def verify(material, host):
    key_data, pem, token = material
    require(re.fullmatch(b"[0-9a-f]{64}", token.strip()), "invalid-token")
    key = serialization.load_pem_private_key(key_data, None)
    cert = x509.load_pem_x509_certificate(pem)
    require(pem.replace(b"\r\n", b"\n").strip() == cert.public_bytes(PEM).strip(), "invalid-cert")
    require(
        isinstance(key, ec.EllipticCurvePrivateKey)
        and isinstance(cert.public_key(), ec.EllipticCurvePublicKey)
        and cert.public_key().public_numbers() == key.public_key().public_numbers()
        and cert.subject == cert.issuer,
        "key-mismatch",
    )
    cert.verify_directly_issued_by(cert)
    ips = cert.extensions.get_extension_for_class(x509.SubjectAlternativeName).value.get_values_for_type(x509.IPAddress)
    require(ips == [host], "host-mismatch")
    require(cert.not_valid_before_utc <= dt.datetime.now(dt.timezone.utc) < cert.not_valid_after_utc, "cert-expired")


def restrict_temp(folder):
    if os.name != "nt":
        return
    opts = dict(stderr=subprocess.DEVNULL, creationflags=subprocess.CREATE_NO_WINDOW)
    raw = subprocess.check_output(["whoami.exe", "/user", "/fo", "csv", "/nh"], **opts)
    sid = next(csv.reader([raw.decode("utf8", errors="replace")]))[-1]
    require(re.fullmatch("S-1-[0-9-]+", sid), "invalid-account")
    subprocess.run(
        ["icacls.exe", str(folder), "/inheritance:r", "/grant:r", f"*{sid}:(OI)(CI)F"],
        stdout=subprocess.DEVNULL,
        check=True,
        **opts,
    )


def install(folder, items, replace=False):
    # Stage privately on the same volume. Hard links provide atomic, exclusive
    # creation even when concurrent invocations race to bootstrap the same root.
    with tempfile.TemporaryDirectory(dir=folder) as stage:
        restrict_temp(stage)
        for name, data in items:
            tmp, dest = Path(stage) / name, folder / name
            with os.fdopen(
                os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0), 0o600), "wb"
            ) as f:
                f.write(data)
                f.flush()
                os.fsync(f.fileno())
            if replace:
                tmp.replace(dest)
            else:
                os.link(tmp, dest)
                tmp.unlink()


def provision(root, agent, host="192.168.0.250", port=18766, rebind=False):
    address = ipaddress.IPv4Address(host)
    net = ipaddress.IPv4Network("192.168.0.0/24")
    require(str(address) == host and net.network_address < address < net.broadcast_address, "invalid-host")
    require(1024 <= port <= 65535, "invalid-port")
    require(checked(agent, True) and root.resolve() != agent.resolve(), "invalid-root")
    grant = active_grant(agent)
    profile = agent / "cache-profile.json"
    existing = read_json(profile) if checked(profile) else None
    if not checked(root, True):
        root.mkdir(mode=0o700, parents=True)
    paths = [root / name for name in MATERIAL]
    count = sum(checked(path) for path in paths)
    require(count in (0, 3), "incomplete-credentials")
    require(count or existing is None, "existing-profile-without-credentials")
    material = tuple(path.read_bytes() for path in paths) if count else credentials(address)
    verify(material, address)
    _, pem, token = material
    wanted = dict(grantRef=grant, host=host, port=port, pem=pem.decode("ascii"), token=token.decode("ascii").strip())
    if existing is not None and existing != wanted:
        require(rebind and dict(existing, grantRef=grant, port=port) == wanted, "profile-conflict")
    if not count:
        install(root, zip(MATERIAL, material))
    require(active_grant(agent) == grant, "grant-changed")
    if existing != wanted:
        data = json.dumps(wanted, separators=(",", ":")).encode("ascii")
        require(existing is None or read_json(profile) == existing, "profile-changed")
        install(agent, [("cache-profile.json", data)], replace=existing is not None)
    require(read_json(profile) == wanted and tuple(path.read_bytes() for path in paths) == material, "verify-failed")
    return (
        ("created" if not count else "unchanged" if existing == wanted else "paired")
        + " certificate-sha256="
        + hashlib.sha256(pem).hexdigest()
    )


def main(argv=None):
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True, help="Private local staging folder for NAS credentials")
    parser.add_argument("--agent-root", type=Path, default=DEFAULT_AGENT)
    parser.add_argument("--host", default="192.168.0.250")
    parser.add_argument("--port", type=int, default=18766)
    parser.add_argument(
        "--rebind", action="store_true", help="Permit only grant or port changes with identical credentials"
    )
    args = parser.parse_args(argv)
    try:
        print(provision(args.root, args.agent_root, args.host, args.port, args.rebind))
    except Refused as exc:
        raise SystemExit("refused: " + str(exc)) from None
    except Exception:
        raise SystemExit("refused: invalid-credentials-or-local-storage") from None


if __name__ == "__main__":
    main()
