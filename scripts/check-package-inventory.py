"""Exercise public ownership and imports independently of current API size."""

from copy import deepcopy
from package_inventory import inventory, main


def check():
    project = {"name": "example", "version": "1.0.0", "dependencies": {"external": {}}}
    owned = {"kind": "named", "module": "model", "package": "example", "name": "Record"}
    public = {"types": {"Record": {"constructors": [{"name": "Entry"}]},
                        "Opaque": {"constructors": []}},
              "type-aliases": {"Alias": owned}, "constants": {},
              "functions": {"read": {"parameters": [dict(owned, name="Alias")],
                                     "return": dict(owned, package="external")}}}
    source = {"name": "example", "version": "1.0.0", "modules": {"model": public}}
    result = inventory(source, project)
    if result["signature_imports"] != {"external": ["model"]}:
        raise SystemExit("Missing imported public type")
    if result["modules"]["model"]["types"] != {"Record": ["Entry"], "Opaque": []}:
        raise SystemExit("Incorrect public constructor ownership")
    for field, change, expected in [
        ("parameters", [dict(owned, module="hidden")], "unavailable type hidden.Record"),
        ("return", dict(owned, package="dev_only"), "undeclared dependency dev_only"),
    ]:
        invalid = deepcopy(source)
        invalid["modules"]["model"]["functions"]["read"][field] = change
        try:
            inventory(invalid, project)
        except ValueError as exc:
            if expected not in str(exc):
                raise
        else:
            raise SystemExit(f"Accepted {expected}")


if __name__ == "__main__":
    check()
    main()
