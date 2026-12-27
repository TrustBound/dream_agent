.PHONY: check-examples check-registration check test check-snippets docs standards

check:
	sh scripts/check.sh

test:
	cd integrations/lua && python3 verify_source.py && rebar3 eunit
	ERL_LIBS="$(CURDIR)/integrations/lua/_build/test/lib$${ERL_LIBS:+:$$ERL_LIBS}" gleam test

check-examples:
	python3 scripts/check-examples.py

check-snippets:
	gleam run -m dream_snippets

docs:
	gleam docs build

standards:
	sh scripts/standards.sh

# Run on the publication candidate after the upstream rules are installed.
check-registration:
	gleam run -m verify_registration
