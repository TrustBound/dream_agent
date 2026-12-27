#!/bin/sh
# Both local builds and hosted CI use this entry point.
set -eu
python3 .github/scripts/check-git-lock.py
python3 -B integrations/lua/test_refresh.py
gleam format --check src dev test
gleam build --warnings-as-errors
gleam export package-interface --out build/interface.json
sh .github/scripts/check-hidden-types.sh build/interface.json
python3 scripts/check-workflow-types.py
make test
make check-examples
python3 -B scripts/check-storage.py
gleam run -m dream_snippets
gleam docs build
python3 scripts/check-guide-links.py
sh scripts/standards.sh
python3 -B scripts/check-package-inventory.py
