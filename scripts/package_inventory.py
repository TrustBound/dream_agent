"""Collect the release review inventory from this checkout's check results."""

from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import tomllib

ROOT = Path(__file__).resolve().parents[1]


def inventory(interface, project):
    modules = interface["modules"]
    external = defaultdict(set)
    exported = {}

    def visit(owner, value):
        if isinstance(value, list):
            for item in value:
                visit(owner, item)
        elif isinstance(value, dict):
            package = value.get("package")
            if value.get("kind") == "named" and package:
                if package == project["name"]:
                    name = value["name"]
                    target = modules.get(value["module"], {})
                    if name not in target.get("types", {}) and name not in target.get("type-aliases", {}):
                        raise ValueError(f"{owner} names an unavailable type {value['module']}.{name}")
                elif package not in project["dependencies"]:
                    raise ValueError(f"{owner} names a type from undeclared dependency {package}")
                else:
                    external[package].add(owner)
            for item in value.values():
                visit(owner, item)

    for key in ("name", "version"):
        if project[key] != interface[key]:
            raise ValueError(f"Interface {key} differs from gleam.toml")
    for owner, module in sorted(modules.items()):
        visit(owner, module)
        exported[owner] = {
            "types": {name: [c["name"] for c in definition["constructors"]]
                      for name, definition in module["types"].items()},
            "aliases": sorted(module["type-aliases"]),
            "functions": sorted(module["functions"]),
            "constants": sorted(module["constants"]),
        }
    return {
        "package": interface["name"],
        "version": interface["version"],
        "modules": exported,
        "signature_imports": {dep: sorted(external[dep]) for dep in project["dependencies"]},
    }


def main():
    build = ROOT / "build"
    raw = (build / "interface.json").read_bytes()
    project = tomllib.loads((ROOT / "gleam.toml").read_text())
    result = inventory(json.loads(raw), project)
    result["interface_sha256"] = sha256(raw).hexdigest()
    result["consumer_lock_sha256"] = sha256((ROOT / "scripts/consumer/manifest.toml").read_bytes()).hexdigest()
    result["package_lock_sha256"] = sha256((ROOT / "manifest.toml").read_bytes()).hexdigest()
    result["standards"] = []
    for run in json.loads((build / "standards.sarif").read_bytes())["runs"]:
        props = run["properties"]
        counts = {name: len(props[name]) for name in
                  ("exceptions", "oldProblems", "recorded", "offRules", "rulesNotRun")}
        result["standards"].append(dict(counts, findings=len(run["results"])))
    modules = result["modules"]
    functions = sum(len(m["functions"]) for m in modules.values())
    print(f"Public package inventory: {len(modules)} modules, {functions} functions")
    (build / "package-inventory.json").write_text(json.dumps(result, sort_keys=True, indent=2) + "\n")


if __name__ == "__main__":
    main()
