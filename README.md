# Kern core

The algorithm and protocol packages behind Kern, the offline strap companion app. Pure Swift, no
UI: every package builds and tests with the Swift package manager, with no app, no phone and no
strap involved.

## Packages

| Package | What it does |
|---|---|
| `WhoopProtocol` | The Bluetooth protocol of 4.0, 5.0 and MG straps: frames, CRC, commands, events and packets, plus a command-line decoder |
| `OuraProtocol` | Ring BLE protocol: framing, auth, decoders (pure value types) |
| `PolarProtocol` | Polar sensor facts: model identification, PMD stream capability catalog |
| `WhoopStore` | GRDB/SQLite persistence: migrations, streams, caches |
| `StrandAnalytics` | HRV / recovery / strain / sleep / correlation math. Database-free |
| `StrandCore` | Recipe and rebuild orchestration, daily analysis |
| `StrandTraining` | Offline exercise catalogue and strength-session math |
| `StrandImport` | Strap CSV and Apple Health importers |
| `MuscleMap` | Muscle grouping data for strength training |
| `SemanticMemory` | On-device semantic memory store (GRDB) |
| `NoopLocalAccess` | Read-only local database access tool |

## Build and test

```sh
cd Packages/StrandCore && swift build && swift test
```

Each package stands alone; inter-package references are relative (`../WhoopProtocol` and
friends), so the tree builds as checked out. On macOS everything works out of the box. On Linux
the pure packages (`WhoopProtocol`, `OuraProtocol`, `PolarProtocol`, `StrandAnalytics`,
`StrandTraining`, `MuscleMap`) build with a bare toolchain; the GRDB-linked ones
(`WhoopStore`, `StrandCore`, `StrandImport`, `SemanticMemory`, `NoopLocalAccess`) need a
snapshot-enabled SQLite build, see the platform notes in each `Package.swift`.

## Naming

The module names (`Strand*`, `Whoop*`, `Noop*`) come from the NOOP project this code is built on. They
are kept so its updates still apply, and they never appear in the app.

## License

PolyForm Noncommercial 1.0.0. See [LICENSE](LICENSE), [NOTICE](NOTICE) and
[ATTRIBUTION.md](ATTRIBUTION.md).