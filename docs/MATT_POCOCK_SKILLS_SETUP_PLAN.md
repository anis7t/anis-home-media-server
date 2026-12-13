# Implementation Plan: Setup Matt Pocock Engineering Skills

Configure repository foundation for Matt Pocock's engineering skills suite (`to-tickets`, `triage`, `to-spec`, `domain-modeling`, `wayfinder`, etc.) per the `setup-matt-pocock-skills` workflow.

---

## 1. Scope

### What Changes
1. **Domain & Skills Configuration Files (`docs/agents/`)**:
   - `docs/agents/issue-tracker.md`: Documents GitHub Issues via `gh` CLI as the canonical issue and spec tracking system for `anis7t/anis-home-media-server`. Includes conventions for issue creation, reading, sub-issues, dependencies/blocking, comments, and PR triage flag (defaulted to `no`).
   - `docs/agents/triage-labels.md`: Maps the five canonical triage roles (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`) to repository labels.
   - `docs/agents/domain.md`: Documents the single-context domain documentation layout (`GLOSSARY.md` + `docs/adr/` at repo root) and consumption rules.
2. **Repository Agent Instructions (`AGENTS.md`)**:
   - Append an `## Agent skills` section referencing `docs/agents/issue-tracker.md`, `docs/agents/triage-labels.md`, and `docs/agents/domain.md`.
3. **GitHub Label Provisioning**:
   - Ensure the canonical triage labels exist on `anis7t/anis-home-media-server` via `gh label create` for any missing labels (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`; `wontfix` already exists).

### What Deliberately Does Not Change
- No changes to existing code (`rust/`, `web/`, `flutter_client/`).
- No changes to existing database schema or running Windows services (`MediaServerRust`, `MediaServerCaddy`, `MediaServerPG`).
- No speculative creation of `GLOSSARY.md` or `docs/adr/` upfront (per domain doc rules, these are created lazily by `/domain-modeling` when domain terms or ADRs are defined).

---

## 2. Exit Criteria

Completion is verified when:
1. `docs/agents/issue-tracker.md`, `docs/agents/triage-labels.md`, and `docs/agents/domain.md` exist and contain verified configurations matching user selections.
2. `AGENTS.md` contains the canonical `## Agent skills` section with accurate links to the `docs/agents/` documentation.
3. `gh label list` on `anis7t/anis-home-media-server` verifies that all five canonical triage labels (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`) are present and active.

---

## 3. Risks & Mitigations

| Risk | Impact | Mitigation |
| :--- | :--- | :--- |
| `AGENTS.md` formatting corruption or loss of existing sections | High | Carefully append `## Agent skills` to the bottom of `AGENTS.md` without modifying any existing sections or rules. |
| Duplicate GitHub label creation failure | Low | Inspect existing labels first (`wontfix` already detected); only run `gh label create` for missing labels with explicit error handling. |
| Broken relative paths in documentation | Low | Use standard repository-relative links tested against standard markdown renderers. |

---

## 4. Open Decisions

All core decisions were gathered during the initial prompt-driven exploration:
- **Issue Tracker**: GitHub Issues (`anis7t/anis-home-media-server`) via `gh` CLI.
- **Triage Labels**: Standard 5 canonical labels (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`).
- **Domain Docs Layout**: Single-context repository (`GLOSSARY.md` + `docs/adr/` at root).
- **Instruction File**: Edit existing `AGENTS.md`.
