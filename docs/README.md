# Rivulet documentation

Rivulet is a self-hosted feed reader with SQLite storage, a CLI and three client APIs.
Start with the [project README](../README.md) or the [user guide](../Sources/RivuletCore/RivuletCore.docc/).

## Running Rivulet

- [Look up CLI commands and environment variables](cli.md).
- [Install on Linux](install.md) and [connect a reader](clients.md).
- [Deploy and operate the server](deploy.md) or [back up and restore SQLite](backup-restore.md).
- Review [security controls](security.md) and [performance measurements](performance.md).

## Developing Rivulet

| Guide | Use it to |
| --- | --- |
| [Working agreement](../AGENTS.md) | Check the review rules, testing requirements and definition of done |
| [Architecture](architecture.md) | Trace dependencies, storage, [feed parsing](architecture.md#feed-parsing), the CLI and [supported REST endpoints](architecture.md#rest-v1-endpoints) |
| [Testing](testing.md) | Run the suites, diagnose failures and locate recovery tests |
| [Reference notes](reference-notes.md) | Look up verified behavior of Miniflux v2.3.3 |
| [Parity notes](parity.md) | Understand intentional differences and platform constraints |
| [Fixture sources](../Tests/RivuletCoreTests/Fixtures/README.md) | Reproduce the parser and sanitizer comparisons |

Build the DocC archive with `Scripts/build-docs.sh`. The site is published separately.
`DocumentationConsistencyTests` checks commands, flags, configuration and public documentation.

## Work and release tracking

Use [open issues](https://github.com/makoni/rivulet/issues) for pending work. Consult
[merged pull requests](https://github.com/makoni/rivulet/pulls?q=is%3Apr+is%3Amerged) and
[git history](https://github.com/makoni/rivulet/commits/main/) for completed changes.
For 0.1.0, finish the [technical audit](https://github.com/makoni/rivulet/issues/180) and
[manual checks](https://github.com/makoni/rivulet/issues/130) before
[tagging and publishing](https://github.com/makoni/rivulet/issues/112).
