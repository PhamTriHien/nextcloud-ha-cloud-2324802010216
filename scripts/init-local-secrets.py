import base64
import hashlib
import os
import secrets
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ENV_PATH = ROOT / ".env"
SECRETS_YML = ROOT / "ansible" / "group_vars" / "secrets.yml"

B64_ITOA64 = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"


def sha512_crypt(password: str, salt: str | None = None, rounds: int = 5000) -> str:
    """Pure-Python glibc SHA-512 crypt ($6$) generator for Ubuntu cloud-init/Linux."""
    if salt is None:
        salt = "".join(secrets.choice(B64_ITOA64) for _ in range(16))
    salt = salt[:16]
    pw_b = password.encode("utf-8")
    salt_b = salt.encode("utf-8")

    b_ctx = hashlib.sha512(pw_b + salt_b + pw_b).digest()
    a_ctx = hashlib.sha512(pw_b + salt_b)

    plen = len(pw_b)
    while plen > 64:
        a_ctx.update(b_ctx)
        plen -= 64
    a_ctx.update(b_ctx[:plen])

    cnt = len(pw_b)
    while cnt > 0:
        a_ctx.update(b_ctx if (cnt & 1) else pw_b)
        cnt >>= 1
    a_digest = a_ctx.digest()

    dp_ctx = hashlib.sha512()
    for _ in range(len(pw_b)):
        dp_ctx.update(pw_b)
    p_seq = (dp_ctx.digest() * ((len(pw_b) + 63) // 64))[: len(pw_b)]

    ds_ctx = hashlib.sha512()
    for _ in range(16 + a_digest[0]):
        ds_ctx.update(salt_b)
    s_seq = (ds_ctx.digest() * ((len(salt_b) + 63) // 64))[: len(salt_b)]

    c_digest = a_digest
    for r in range(rounds):
        c_ctx = hashlib.sha512()
        c_ctx.update(p_seq if (r & 1) else c_digest)
        if r % 3:
            c_ctx.update(s_seq)
        if r % 7:
            c_ctx.update(p_seq)
        c_ctx.update(c_digest if (r & 1) else p_seq)
        c_digest = c_ctx.digest()

    order = [
        (0, 21, 42), (22, 43, 1), (44, 2, 23), (3, 24, 45), (25, 46, 4),
        (47, 5, 26), (6, 27, 48), (28, 49, 7), (50, 8, 29), (9, 30, 51),
        (31, 52, 10), (53, 11, 32), (12, 33, 54), (34, 55, 13), (56, 14, 35),
        (15, 36, 57), (37, 58, 16), (59, 17, 38), (18, 39, 60), (40, 61, 19),
        (62, 20, 41),
    ]

    def b64_from_24bit(b2: int, b1: int, b0: int, n: int) -> str:
        w = (b2 << 16) | (b1 << 8) | b0
        out = []
        for _ in range(n):
            out.append(B64_ITOA64[w & 0x3F])
            w >>= 6
        return "".join(out)

    encoded = [b64_from_24bit(c_digest[i0], c_digest[i1], c_digest[i2], 4) for i0, i1, i2 in order]
    encoded.append(b64_from_24bit(0, 0, c_digest[63], 2))
    return f"$6${salt}$" + "".join(encoded)


def gen_alnum(length: int = 24) -> str:
    alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
    return "".join(secrets.choice(alphabet) for _ in range(length))


def load_env(path: Path) -> dict[str, str]:
    data: dict[str, str] = {}
    if not path.exists():
        return data
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        data[k.strip()] = v.strip().strip('"').strip("'")
    return data


def main():
    vals = load_env(ENV_PATH)

    if not vals.get("VM_SUDO_PW") or "CHANGE_ME" in vals.get("VM_SUDO_PW", ""):
        vals["VM_SUDO_PW"] = gen_alnum(20)
    if not vals.get("VM_SUDO_PW_HASH") or not vals["VM_SUDO_PW_HASH"].startswith("$6$"):
        vals["VM_SUDO_PW_HASH"] = sha512_crypt(vals["VM_SUDO_PW"])

    defaults = {
        "NC_DB_NAME": "nextcloud_db",
        "NC_DB_USER": "nc_app",
        "NC_DB_PASSWORD": gen_alnum(28),
        "NC_REDIS_PASSWORD": gen_alnum(28),
        "NC_DOMAIN": "drive.phamtrihien.cloud",
        "STATUS_DOMAIN": "status.phamtrihien.cloud",
        "NC_ADMIN_USER": "ncadmin",
        "NC_ADMIN_PASSWORD": gen_alnum(22),
        "NC_ADMIN_TOTP_SECRET": base64.b32encode(os.urandom(20)).decode("ascii").rstrip("="),
        "NC_DEMO_USER_PASSWORD": gen_alnum(18),
        "BACKUP_REMOTE_HOST": "10.10.20.22",
        "BACKUP_REMOTE_USER": "ncbackup",
        "BACKUP_DIR": "/var/backups/nextcloud-offsite",
        "OS_ADMIN_PASSWORD": gen_alnum(20),
        "OS_DB_PASSWORD": gen_alnum(20),
        "OS_RABBIT_PASSWORD": gen_alnum(20),
        "OS_SERVICE_PASSWORD": gen_alnum(20),
    }
    for k, v in defaults.items():
        if not vals.get(k) or "CHANGE_ME" in vals.get(k, ""):
            vals[k] = v

    env_lines = [f"{k}={v}" for k, v in vals.items()]
    ENV_PATH.write_text("\n".join(env_lines) + "\n", encoding="utf-8")

    SECRETS_YML.parent.mkdir(parents=True, exist_ok=True)
    yml_lines = [
        "---",
        f"nc_db_password: \"{vals['NC_DB_PASSWORD']}\"",
        f"nc_redis_password: \"{vals['NC_REDIS_PASSWORD']}\"",
        f"nc_admin_password: \"{vals['NC_ADMIN_PASSWORD']}\"",
        f"nc_admin_totp_secret: \"{vals['NC_ADMIN_TOTP_SECRET']}\"",
        f"nc_demo_user_password: \"{vals['NC_DEMO_USER_PASSWORD']}\"",
    ]
    for env_k, yml_k in [
        ("TAILSCALE_AUTHKEY", "tailscale_authkey"),
        ("CLOUDFLARE_TUNNEL_TOKEN", "cloudflare_tunnel_token"),
        ("TELEGRAM_BOT_TOKEN", "telegram_bot_token"),
        ("TELEGRAM_CHAT_ID", "telegram_chat_id"),
    ]:
        if vals.get(env_k) and "CHANGE_ME" not in vals.get(env_k, ""):
            yml_lines.append(f"{yml_k}: \"{vals[env_k]}\"")
    SECRETS_YML.write_text("\n".join(yml_lines) + "\n", encoding="utf-8")
    print(f"LOCAL_SECRETS_READY env={ENV_PATH.exists()} yml={SECRETS_YML.exists()}")


if __name__ == "__main__":
    main()
