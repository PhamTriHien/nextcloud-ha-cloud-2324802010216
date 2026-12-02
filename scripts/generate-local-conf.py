from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ENV_PATH = ROOT / ".env"
EXAMPLE_PATH = ROOT / "openstack" / "local.conf.example"
OUT_PATH = ROOT / "openstack" / "local.conf"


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
    vals = load_env(ENV_PATH)
    tpl = EXAMPLE_PATH.read_text(encoding="utf-8")
    replacements = {
        "CHANGE_ME_OS_ADMIN_PASSWORD": vals["OS_ADMIN_PASSWORD"],
        "CHANGE_ME_OS_DB_PASSWORD": vals["OS_DB_PASSWORD"],
        "CHANGE_ME_OS_RABBIT_PASSWORD": vals["OS_RABBIT_PASSWORD"],
        "CHANGE_ME_OS_SERVICE_PASSWORD": vals["OS_SERVICE_PASSWORD"],
    }
    for old, new in replacements.items():
        if not new or "CHANGE_ME" in new:
            raise ValueError(f"Missing real secret for {old} in {ENV_PATH}")
        tpl = tpl.replace(old, new)
    OUT_PATH.write_bytes(tpl.replace("\r\n", "\n").encode("utf-8"))
    print(f"GENERATED_LOCAL_CONF={OUT_PATH}")


if __name__ == "__main__":
    main()
