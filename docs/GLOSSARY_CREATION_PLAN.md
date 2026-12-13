# Implementation Plan: Seed Canonical GLOSSARY.md

Establish the single-context domain glossary (`GLOSSARY.md`) at the repository root per the `domain-modeling` skill specifications and `GLOSSARY-FORMAT.md`.

---

## 1. Scope

### What Changes
- Create `GLOSSARY.md` at the repository root (`e:/MediaServer/GLOSSARY.md`).
- Define canonical project vocabulary across four core clusters:
  1. **Catalog & Media**: `Title`, `Media File`, `Media Root`, `Archive`.
  2. **Streaming & Playback**: `Direct Play`, `Transcoded Play`, `Rendition`, `Transcode Chunk`, `Seek Preview`.
  3. **Identity, Access & Tracking**: `User`, `Guest`, `Device`, `Pairing Session`, `Playback Progress`.
  4. **Storage & Lifecycle**: `Runtime Drive`, `Storage Pool`, `Transcode Sweeper`.
- Adhere strictly to the `GLOSSARY-FORMAT.md` rules:
  - Tight, opinionated 1–2 sentence definitions describing what each concept *is*.
  - Explicit `_Avoid_` aliases for overloaded or ambiguous synonyms.
  - No implementation or framework details (clean domain language only).

### What Deliberately Does Not Change
- No changes to existing Rust, React, or Flutter application source code.
- No changes to existing database schema or Windows services.
- No speculative ADR creation (ADRs are created lazily when a hard-to-reverse, surprising decision with real trade-offs is explicitly resolved).

---

## 2. Exit Criteria

Completion is verified when:
1. `GLOSSARY.md` exists at `e:/MediaServer/GLOSSARY.md`.
2. All 17 canonical domain terms across the 4 clusters are formatted with bold terms, tight definitions, and `_Avoid_` lines.
3. The file satisfies the `domain-modeling` skill format and is readable by all engineering skills (`/grill-with-docs`, `/to-spec`, `/to-tickets`, `/code-review`).

---

## 3. Risks & Mitigations

| Risk | Impact | Mitigation |
| :--- | :--- | :--- |
| Overloaded terms cause confusion across agent skills | Low | Distinct definitions for `User` vs `Guest` vs `Device`, and `Title` vs `Media File`. |
| Implementation details leak into glossary | Low | Restrict definitions strictly to domain concepts; exclude technical framework details (Axum, SQLx, FFmpeg flags). |

---

## 4. Open Decisions

- **Layout Structure**: Single-context repository format (established during `/setup-matt-pocock-skills`).
- **Cluster Breakdown**: Flat, grouped list under 4 cohesive domain subheadings.
