# Dream Agent 1.0.0 Release Notes

**Release Date:** Unreleased

Draft. The package has not been published.

## Key Highlights

Dream Agent provides building blocks for a harness you control. This first slice handles costs without starting a model, a database or a server.

## What's New

- Round-trip typed message parts, provider data and tool outcomes through private journal JSON.
- Decode JSON against the same closed schema and locate failures by field and array index.
- Generate JSON Schema for typed records, optional fields, lists and string enums.
- Price usage by provider, model and price version, with separate cache rates.
- Store and add signed integer microdollars.
- Display exact charges including fractions of a cent.
- Keep a caller-defined unit and conversion version with the result.

## Testing

Run `make check` on the candidate. Record measured results and the test machine here before tagging.

## Upgrading

### Migration Guide

This will be the first release.

## Documentation

Read the [getting started guide](../docs/guides/getting-started.md).

## Community

[Report an issue](https://github.com/TrustBound/dream_agent/issues) or see the [security policy](../SECURITY.md) for a confidential report.
