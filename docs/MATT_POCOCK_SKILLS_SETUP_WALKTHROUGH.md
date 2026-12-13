# Walkthrough: Setup Matt Pocock Engineering Skills

Repository configuration for Matt Pocock's engineering skills suite has been established, verified, and linked.

---

## Deliverables & Changes

### 1. Agent Skills Configuration Directory (`docs/agents/`)
- [`docs/agents/issue-tracker.md`](file:///e:/MediaServer/docs/agents/issue-tracker.md): Configures GitHub Issues via `gh` CLI for `anis7t/anis-home-media-server`. Documents standard workflows for issue creation, reading, sub-issues, blocking dependencies, comments, and PR triage flag.
- [`docs/agents/triage-labels.md`](file:///e:/MediaServer/docs/agents/triage-labels.md): Maps the five canonical triage roles (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`) to repository labels.
- [`docs/agents/domain.md`](file:///e:/MediaServer/docs/agents/domain.md): Documents the single-context domain documentation layout (`GLOSSARY.md` + `docs/adr/` at the repository root) and consumption rules.

### 2. Repository Agent Instructions (`AGENTS.md`)
- Appended `## Agent skills` section to [`AGENTS.md`](file:///e:/MediaServer/AGENTS.md#L1206-L1220):
  ```markdown
  ## Agent skills

  ### Issue tracker

  Issues and specs live as GitHub issues (`anis7t/anis-home-media-server`) operated via the `gh` CLI. See `docs/agents/issue-tracker.md`.

  ### Triage labels

  Five canonical triage roles (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). See `docs/agents/triage-labels.md`.

  ### Domain docs

  Single-context layout (`GLOSSARY.md` + `docs/adr/` at the repo root). See `docs/agents/domain.md`.
  ```

### 3. GitHub Issue Tracker Labels Provisioned
The canonical triage labels are active on `anis7t/anis-home-media-server`:
- `needs-triage` (`#fbca04`): Maintainer needs to evaluate this issue
- `needs-info` (`#d4c5f9`): Waiting on reporter for more information
- `ready-for-agent` (`#0e8a16`): Fully specified, ready for an AFK agent
- `ready-for-human` (`#1d76db`): Requires human implementation
- `wontfix` (`#ffffff`): Will not be actioned (pre-existing)

---

## Verification Results

### GitHub CLI & Labels Verification
```bash
$ gh label list
needs-triage     Maintainer needs to evaluate this issue     #fbca04
needs-info       Waiting on reporter for more information    #d4c5f9
ready-for-agent  Fully specified, ready for an AFK agent     #0e8a16
ready-for-human  Requires human implementation               #1d76db
wontfix          This will not be worked on                  #ffffff
...
```

### Documentation Files Verification
- Verified `docs/agents/issue-tracker.md` exists and contains GitHub issue workflow conventions.
- Verified `docs/agents/triage-labels.md` maps canonical roles to labels.
- Verified `docs/agents/domain.md` describes single-context layout and lazy glossary/ADR creation rules.
- Verified `AGENTS.md` contains accurate links to all three files.

---

## Engineering Skills Ready for Use

The following engineering skills are now ready to operate against this repository configuration:
- `/to-tickets`: Converts specs into GitHub issues using `gh issue create`.
- `/triage`: Triages incoming GitHub issues and PRs using the 5 canonical labels.
- `/to-spec`: Drafts architectural and product specifications linked to tracked issues.
- `/wayfinder`: Drives incremental exploration maps using GitHub sub-issues and native dependencies.
- `/domain-modeling`: Lazily resolves and updates `GLOSSARY.md` and `docs/adr/`.
- `/implement-spec` / `/implement`: Reads tickets and specs from GitHub Issues.
