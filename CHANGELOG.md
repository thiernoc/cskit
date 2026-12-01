# Changelog

All notable changes to `cskit` will be documented in this file.

## [0.1.0] - 2026-11-30

### Initial Release

- **Core Architecture:**
  - Standalone PowerShell 7.2 module and launcher (`cskit.ps1`).
  - Strict secret isolation with Windows DPAPI (`Export-Clixml`) and runtime redaction (`Protect-Secret`).
  - Four-tier credential resolution order (`--profile` -> `--credentials` -> environment variables -> interactive prompt).
  - Multi-section `.env` / INI support with `--section` gating, as well as flat single-section `.env` files without `[...]` delimiters.
- **Safety Engine:**
  - Protected environment detection (protected profile flag, environment segment heuristic, custom regex rules).
  - Explicit confirmation requirements for protected targets (never bypassed by `--yes`).
  - Mandatory `--allow-deletes` gate for destructive operations.
  - Non-empty target gating for seeds unless `--allow-existing`.
- **Workflows & Commands:**
  - `init`: Interactive profile initialization and ID discovery.
  - `profile`: Full profile lifecycle management (`list`, `show`, `copy`, `remove`, `export`, `import`).
  - `doctor`: Comprehensive environment and connectivity diagnostics.
  - `check`: Key-by-key link verification between Wrike and Primavera P6.
  - `seed`: Project seeding in both directions (`wrike-to-p6` and `p6-to-wrike`).
  - `generate`: Direct scale generation and seeding with balanced tree structures.
  - `dataset generate`: File-based scale dataset generation without network calls.
  - `changes generate/apply/verify`: Automated change plan generation, execution, and oracle verification against candidate APIs.
  - `scenario`: Catalog execution and scenario regression testing.
  - `undo`: Reversible change log undo engine.
  - `inventory`: Wrike custom item type and link status scanner.
  - `cleanup`: Automated Wrike and P6 teardown.
  - `report`: Aggregated Markdown and CSV test run reporting.
- **Data & Scenarios:**
  - Standard dataset merged from Wrike and P6 seeds.
  - 55 standardized sync test scenarios (W01–W22, P01–P18, B01–B15).
  - Extensible schemas for datasets and scenario packs with user override support.
- **Testing:**
  - Comprehensive Pester test suite with 100% mocked offline execution.
