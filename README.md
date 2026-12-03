# cskit — CalendarSync Test Project CLI

`cskit` is a standalone, shareable CLI tool for PowerShell 7.2+ to seed, change, inspect, and clean Wrike ↔ Primavera P6 test projects for CalendarSync.

> **CRITICAL SECURITY NOTE:**  
> **NEVER paste `.env` files, credential files, API tokens, or session tokens into chat channels, issues, or tickets.**  
> `cskit` stores credentials securely in DPAPI on Windows and redacts all secrets at runtime.

---

## 1. Installation

### Quick Install

Open PowerShell 7 (`pwsh`) and run:

```powershell
./cskit/install.ps1
```

This copies the module to your personal PowerShell module repository (`$HOME\Documents\PowerShell\Modules\CsKit` or equivalent) and adds a `cskit` function to your user profile. No administrative privileges are required.

### Standalone / Portable Mode

You can also zip or move the `cskit/` folder anywhere and invoke the launcher directly:

```powershell
./cskit/cskit.ps1 <command> [options]
```

### Uninstallation

```powershell
./cskit/uninstall.ps1
```

---

## 2. Where Data Lives

By default, user data lives outside the tool directory:

- **Base directory:** `$env:CSKIT_HOME`, else `%APPDATA%\cskit` on Windows, else `~/.cskit`.
- **Profiles (`profiles/<name>.json`):** Non-secret configuration (API endpoints, database names, item type IDs, field IDs, status IDs, limits).
- **Secrets (`secrets/<name>.clixml`):** SecureString secrets protected via Windows DPAPI (accessible only to your Windows user). On non-Windows platforms, DPAPI storage is refused; use environment variables or `--credentials` instead.
- **Datasets & Scenarios (`datasets/`, `scenarios/`):** User-defined test datasets and scenario packs that override or extend shipped ones by ID.
- **Protected Rules (`protected.json`):** User-defined safety patterns to prevent accidental writes against production or staging environments.
- **Runs (`runs/<project>/<timestamp>/`):** Default working directory holding run manifests, change logs, evidence, `perf.log`, and `results.csv`. (Overridable via `--workdir`).

---

## 3. First Run: Init & Doctor

### Step 1: Initialize a Profile

```powershell
# Interactive setup:
./cskit.ps1 init --name dev

# Or import from an existing application .env (multi-section or flat):
./cskit.ps1 init --name dev --from-env path/to/.env --section "Dev"
# For flat .env files without section delimiters, --section is optional:
./cskit.ps1 init --name dev --from-env path/to/.env
```

### Step 2: Run Doctor Diagnostics

Verify that your PowerShell version, credentials, Wrike API connectivity, and Primavera P6 database connections are valid:

```powershell
./cskit.ps1 doctor --profile dev
```

---

## 4. Commands Reference

### Setup & Profiles

- **`init`**: Initialize or import a profile:
  ```powershell
  ./cskit.ps1 init --name test --from-env ./local.env --section "Test"
  ```
- **`profile list`**: List all saved profiles:
  ```powershell
  ./cskit.ps1 profile list
  ```
- **`profile show <name>`**: Show profile configuration (non-secret):
  ```powershell
  ./cskit.ps1 profile show test
  ```
- **`profile copy <source> <destination>`**: Duplicate a profile and its secrets:
  ```powershell
  ./cskit.ps1 profile copy dev test
  ```
- **`profile remove <name>`**: Delete profile and credentials:
  ```powershell
  ./cskit.ps1 profile remove dev
  ```
- **`profile export <name> --out <file>`**: Export non-secret JSON settings:
  ```powershell
  ./cskit.ps1 profile export test --out ./profile-export.json
  ```
- **`profile import <file>`**: Import profile from JSON file:
  ```powershell
  ./cskit.ps1 profile import ./profile-export.json
  ```

### Seeding & Scale Generation

- **`seed`**: Seed a project from a dataset:

  ```powershell
  # Seed Wrike side (Wrike -> P6 flow); requires --root-link <Wrike permalink> or --root-folder-id <Wrike folder ID>
  ./cskit.ps1 seed --project MY_TEST --direction wrike-to-p6 --root-link "<Wrike permalink>" --profile dev

  # Seed Primavera P6 side (P6 -> Wrike flow)
  ./cskit.ps1 seed --project MY_TEST --direction p6-to-wrike --profile dev

  # Dry-run preview
  ./cskit.ps1 seed --project MY_TEST --direction wrike-to-p6 --dry-run --profile dev
  ```

  Options: `--dataset <id>` (default `standard`) or `--dataset-file <file>` selects the dataset. `--allow-existing` permits seeding into a non-empty target.

- **`generate`**: Scale test generator (creates balanced tree and seeds directly):
  ```powershell
  ./cskit.ps1 generate --project SCALE_01 --direction wrike-to-p6 --root-link "<Wrike permalink>" --folders 10 --depth 3 --tasks 100 --deps 40 --seed 42 --profile dev
  ```
- **`dataset generate`**: Generate dataset file offline without API calls:
  ```powershell
  ./cskit.ps1 dataset generate --out ./custom-scale.json --folders 15 --depth 3 --tasks 200 --deps 80 --seed 123 --mix "milestones=5,inProgress=15,completed=10"
  ```

### Change Plans & Oracle Verification

- **`changes generate`**: Create a deterministic change plan targeting existing items from the latest manifest:
  ```powershell
  ./cskit.ps1 changes generate --project MY_TEST --count 10 --side both --mix "rename=40,dates=30,status=30" --seed 42 --out ./changes-plan.json
  ```
- **`changes apply`**: Apply the change plan (generates undoable change logs):
  ```powershell
  ./cskit.ps1 changes apply --project MY_TEST --plan ./changes-plan.json --profile dev
  ```
- **`changes verify`**: Oracle comparator comparing expected plan items against CalendarSync candidate updates:
  ```powershell
  ./cskit.ps1 changes verify --project MY_TEST --plan ./changes-plan.json --candidates ./candidates.json
  # Or fetch live from the app at the profile's `app.url` (defaults to `https://localhost:7015`):
  ./cskit.ps1 changes verify --project MY_TEST --plan ./changes-plan.json --fetch
  ```

### Scenarios & Undo

- **`scenario`**: Execute test scenarios from the catalog:

  ```powershell
  # List all available scenarios
  ./cskit.ps1 scenario --project MY_TEST --list

  # Execute specific scenario IDs
  ./cskit.ps1 scenario --project MY_TEST --id W01,W02 --profile dev

  # Execute an entire round/group
  ./cskit.ps1 scenario --project MY_TEST --round wrike --profile dev
  ```

- **`undo`**: Revert changes from a change log:
  ```powershell
  ./cskit.ps1 undo --project MY_TEST --change ./runs/MY_TEST/20261130-120000/changes/changes-20261130-120500.json --profile dev
  ```

### Inspection & Cleanup

- **`check`**: Verify key-by-key linkage between Wrike and P6:
  ```powershell
  ./cskit.ps1 check --project MY_TEST --profile dev
  ```
- **`inventory`**: Scan Wrike tasks for custom item types and link UDF fields (scope: `--project <name>`, `--space <id>`, or `--all-spaces`; `--out` defaults to `inventory.csv`):
  ```powershell
  ./cskit.ps1 inventory --project MY_TEST --profile dev --out ./inv.csv
  ```
- **`cleanup`**: Remove test items from Wrike or P6:
  ```powershell
  ./cskit.ps1 cleanup --project MY_TEST --side wrike --allow-deletes --profile dev
  ./cskit.ps1 cleanup --project MY_TEST --side p6 --all --allow-deletes --yes --profile dev
  ```
- **`report`**: Aggregate `results.csv` files from a project's runs into a Markdown report (`--out <file.md>` optional):
  ```powershell
  ./cskit.ps1 report --project MY_TEST
  ```

---

## 5. Global Options & Exit Codes

### Global Flags

| Flag                   | Description                                                |
| :--------------------- | :--------------------------------------------------------- |
| `--profile <name>`     | Profile name in `CSKIT_HOME/profiles/`                     |
| `--credentials <file>` | Path to `.env` or credential file                          |
| `--section <text>`     | Section name within credential file (optional if flat)     |
| `--workdir <dir>`      | Base output folder (defaults to `CSKIT_HOME/runs`)         |
| `--dry-run`            | Preview actions without executing write operations         |
| `--yes`                | Non-interactive confirmation for deletions and scale items |
| `--no-prompt`          | Non-interactive execution; aborts if confirmation needed   |
| `--json`               | Emits a single JSON payload on stdout                      |
| `--verbose`            | Diagnostic output                                          |
| `--log <file>`         | Writes log output to file                                  |

### Exit Codes

- **`0`**: Success (`OK`)
- **`1`**: General Error
- **`2`**: Refused by Safety Gate (Protected target without confirmation, missing `--allow-deletes`)
- **`3`**: Confirmation Required with `--no-prompt` (e.g. deletion without `--yes`)
- **`4`**: Incomplete Configuration or Invalid Profile

---

## 6. Safety Architecture

`cskit` enforces multiple strict safety layers:

1. **Protected Target Gating:**
   - Any target with `profile.protected = true`, matching a pattern in `protected.json`, or whose `p6.api` URL has no environment segment before `p6ws` (e.g., `https://host/tenant/p6ws/restapi` is protected; `https://host/tenant/test/p6ws/restapi` is not) is marked **PROTECTED**.
   - Any write against a protected target requires interactively re-typing the project name.
   - If `--no-prompt` is specified, writes to protected targets immediately exit with code `2`. `--yes` **NEVER** bypasses this gate.
2. **Deletions Gating:**
   - Deletions require the `--allow-deletes` switch.
   - Deletions require typing `DELETE` to confirm unless `--yes` is passed.
3. **Target Emptiness Gate:**
   - Seeding into a non-empty Wrike folder or non-empty P6 project is refused unless `--allow-existing` is supplied.

---

## 7. Agent Mode

For automated coding agents or CI pipelines:

1. **Human sets up once:**
   ```powershell
   cskit init --name test --from-env /secure/path/.env --section "CI"
   cskit doctor --profile test
   ```
2. **Agent runs autonomously:**
   ```powershell
   cskit <command> --profile test --no-prompt --json
   ```
   The agent never touches credential files directly, never reads or prints tokens, and receives structured JSON output.

---

## 8. Scale Testing & Performance Estimates

When testing large projects:

- **P6 EPPM REST:** Deletes are sent in chunks of 50, with single-item fallback when a chunk fails. 1,000 activities typically take ~15–25 seconds.
- **Wrike API v4:** Writes are paced at `limits.wrikeWritesPerSecond` (default 5 writes/second).
  - 100 tasks: ~20 seconds
  - 500 tasks: ~1.5–2 minutes
  - 1,000 tasks: ~3.5–4 minutes
- `generate` asks for confirmation when `--folders` + `--tasks` + `--deps` exceeds 1,000 (type `YES`, or pass `--yes`; with `--no-prompt` it exits with code `3`).
- Automatic exponential backoff and `Retry-After` handling ensure rate limits (HTTP 429) are gracefully respected.

---

## 9. Troubleshooting

- **HTTP 403 on Wrike Custom Fields:**  
  Verify the Wrike user associated with `WRIKE_TOKEN` has `Regular User` role (not Collaborator) and full write permissions on the root test folder.
- **Custom Item Type Not Found:**  
  Run `cskit doctor --profile <name>`. If your Wrike workspace converted or renamed the item type, specify the exact ID in `wrike.itemTypeIds`.
- **Primavera P6 Login Failure / Token Expiration:**  
  Ensure `p6.authMode` matches your instance (`authToken` or `basic`). Update your token in DPAPI via `cskit init --name <name>` or through environment variables.
