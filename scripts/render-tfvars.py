import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ENV_PATH = ROOT / ".env"
OUT_PATH = ROOT / "terraform" / "terraform.tfvars"


def load_env(path: Path) -> dict[str, str]:
    vals: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        vals[k.strip()] = v.strip().strip('"').strip("'")
    return vals


def main():
    if len(sys.argv) < 2 or not sys.argv[1].strip():
        raise SystemExit("Usage: render-tfvars.py <controller_ssh_pubkey>")
    ctrl_key = sys.argv[1].strip()
    host_key_path = Path.home() / ".ssh" / "id_ed25519.pub"
    host_key = host_key_path.read_text(encoding="utf-8").strip()
    vals = load_env(ENV_PATH)
    os_pw = vals["OS_ADMIN_PASSWORD"]
    if not os_pw or "CHANGE_ME" in os_pw:
        raise ValueError("Missing OS_ADMIN_PASSWORD in .env")

    content = "\n".join(
        [
            'os_auth_url               = "http://192.168.40.50/identity/v3"',
            'os_project_name           = "admin"',
            'os_username               = "admin"',
            f'os_password               = "{os_pw}"',
            'os_region_name            = "RegionOne"',
            f'ssh_public_key            = "{host_key}"',
            f'controller_ssh_public_key = "{ctrl_key}"',
            "enable_bootstrap_access   = true",
            "",
        ]
    )
    OUT_PATH.write_bytes(content.encode("utf-8"))
    print(f"RENDERED_TFVARS={OUT_PATH}")


if __name__ == "__main__":
    main()
