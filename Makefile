.PHONY: check test check-snippets docs standards

check:
	sh scripts/check.sh

test:
	gleam test

check-snippets:
	gleam run -m dream_snippets

docs:
	gleam docs build

standards:
	sh scripts/standards.sh
