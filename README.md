# ai-skill-sync

[![tests](https://github.com/RizarMochamad/ai-skill-sync/actions/workflows/tests.yml/badge.svg)](https://github.com/RizarMochamad/ai-skill-sync/actions/workflows/tests.yml)

PowerShell 5.1 tooling to keep **one canonical skill library** shared by several AI coding agents
(Claude Code, Codex CLI, and anything else that reads `SKILL.md` folders) instead of maintaining a
separate, drifting copy per tool.

Skills are plain folders containing a `SKILL.md`. This toolkit inventories them, de-duplicates them into
one library, replaces per-agent copies with junctions to that library, and can roll everything back.

> Status: **brand new** (first public commit November 2026). No releases, stars or external users yet.
> It is extracted from tooling I use daily to manage a large skill library across my own agents, so it is
> proven on one workflow and not yet on anyone else's. Windows only (uses NTFS junctions).
> Issues and PRs welcome.

## What it does

| Script | Purpose |
| --- | --- |
| `bin/Get-SkillInventory.ps1` | Scan per-agent skill folders (`~/.claude/skills`, `~/.codex/skills`, `~/.agents/skills`) and write a JSON inventory with content hashes. |
| `bin/New-SkillLibrary.ps1` | Build a canonical library from the inventory; identical skills collapse into one, differing copies are kept as variants with provenance recorded. |
| `bin/Install-SkillTargets.ps1` | Replace each agent's skill folders with junctions to the canonical library. Backs up first, supports `-DryRun`, quarantines conflicts. |
| `bin/Restore-Skills.ps1` | Roll back from the backup archive. |
| `bin/Test-SkillCompatibility.ps1` | Static report of which skills mention agent-specific paths or tools (`~/.claude`, `Bash`, `Edit`, ...), so you know what is portable. |
| `bin/lib/Common.ps1` | Shared safety primitives: protected-folder deny-list, stable tree hashing, BOM-preserving text IO, safe junction removal. |

## Safety model

- Every file operation calls `Assert-AllowedPath` first. Folders whose name is exactly one of the names in
  `$DenySegments` (`bin/lib/Common.ps1`) are never read, written, hashed or removed. Edit that list for your own
  off-limits folders.
- Junctions are removed with `cmd /c rmdir`, never `Remove-Item -Recurse` (which would follow into the target).
- Scripts are idempotent and support `-DryRun` where relevant.
- No admin rights needed.

## Usage

```powershell
# 1. See what you have
.\bin\Get-SkillInventory.ps1 -OutputPath .\manifests\skills-inventory.json

# 2. Build the canonical library
.\bin\New-SkillLibrary.ps1

# 3. Dry run, then apply
.\bin\Install-SkillTargets.ps1 -DryRun
.\bin\Install-SkillTargets.ps1

# Roll back if needed
.\bin\Restore-Skills.ps1
```

Read each script's `param()` block first: default paths are relative to the repo root
(`skills/`, `backups/`, `_quarantine/`, `manifests/`).

## Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
```

The runner executes every `tests\Test-*.ps1` in a child process, prints one `PASS`/`FAIL` line per file and exits
non-zero on failure. Output on stderr also counts as a failure. No Pester required.

## Conventions

- PowerShell 5.1 only (no PS7 syntax).
- Each test file wraps its body in `try/catch`, prints `FAIL: <message>` and `exit 1`.

## Why this exists

Skills and rules get copied into each agent's folder (`~/.claude/skills`, `~/.codex/skills`, ...) and then drift:
the same skill exists in three versions, and nobody knows which is current. This toolkit makes one folder the
source of truth and the agent folders junctions to it, with a backup and a rollback path.

## Roadmap

Planned, not done yet:

1. Linux/macOS support (symlinks instead of NTFS junctions).
2. `-DryRun` for the remaining scripts that write files (`Get-SkillInventory.ps1`, `Test-SkillCompatibility.ps1`) and a written report for every script (today `Install-SkillTargets.ps1`, `New-SkillLibrary.ps1` and `Restore-Skills.ps1` have `-DryRun`).
3. More tests for edge cases: name collisions, partial failures, rollback after an interrupted install.
4. English documentation of the compatibility report and a matrix of which skills are portable across agents.
5. Issue and PR triage, and a security review step for third-party skills before they enter a library.

## About the maintainer

I am an information systems student in Indonesia who is going deep on AI and builds tools across many areas
(web apps, automation, data and finance tooling, content workflows). This project came out of a practical problem
in that work: running several AI coding agents against the same growing set of skills. It is a learning-driven,
solo project, so feedback and contributions are very welcome.

## License

MIT, see `LICENSE`.
