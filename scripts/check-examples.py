"""Check the workshop against this checkout, including the commands in the guides."""
from pathlib import Path
import subprocess
import tomllib

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "examples/agent_workshop"


def pins(folder):
    packages = tomllib.loads((folder / "manifest.toml").read_text())["packages"]
    return {p["name"]: (p["repo"], p["commit"]) for p in packages if p["source"] == "git"}


def check_command(module, args, expected):
    command = ["gleam", "run", "-m", module, "--", *args]
    result = subprocess.run(command, cwd=APP, check=True, text=True, stdout=subprocess.PIPE)
    if result.stdout.strip() != expected:
        raise SystemExit(f"{module} returned {result.stdout!r}, expected {expected!r}")


def main():
    manifest = tomllib.loads((APP / "gleam.toml").read_text())
    package = tomllib.loads((ROOT / "gleam.toml").read_text())
    dependencies = manifest["dependencies"]
    if dependencies["dream_agent"] != {"path": "../.."}:
        raise SystemExit("The workshop must use the local Dream Agent checkout")
    if dependencies["dream_access"] != package["dependencies"]["dream_access"]:
        raise SystemExit("Keep the workshop and package on the same Dream Access")
    if not pins(APP).items() <= pins(ROOT).items():
        raise SystemExit("Unexpected Git dependency in workshop lock")
    for args in [["format", "--check", "src", "test"], ["build", "--warnings-as-errors"], ["test"]]:
        subprocess.run(["gleam", *args], cwd=APP, check=True)
    check_command("inbox", ["Where is my parcel?"], "delivery — Which order should I track?")
    check_command("trip", ["Lisbon", "rain"], "Reminder — Pack a raincoat for Lisbon.")
    check_command("order_desk", ["B7"], "In transit.")
    check_command("handbook", ["team", "leave"], "Leave (§4) — Send the dates to your manager.")
    check_command("refund", ["failed-email"], "Partially achieved — refund confirmed, email failed.")


if __name__ == "__main__":
    main()
