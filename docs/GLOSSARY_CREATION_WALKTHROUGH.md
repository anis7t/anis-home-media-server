# Walkthrough: Seed Canonical GLOSSARY.md

The single-context domain glossary has been established at the repository root ([`GLOSSARY.md`](file:///e:/MediaServer/GLOSSARY.md)) following the `domain-modeling` skill and `GLOSSARY-FORMAT.md` specifications.

---

## Deliverables & Changes

### 1. Root Domain Glossary ([`GLOSSARY.md`](file:///e:/MediaServer/GLOSSARY.md))
Seeded 17 canonical domain terms across 4 primary project clusters:

1. **Catalog & Media**:
   - `Title`: Canonical movie entry enriched with TMDb metadata, artwork, and playback routes (_Avoid: Video, film, item, record_).
   - `Media File`: Raw video container file on disk stored within a media root (_Avoid: Movie file, asset, source_).
   - `Media Root`: Configured filesystem directory actively monitored and scanned for media files (_Avoid: Library folder, video directory, storage mount_).
   - `Archive`: Cold-storage directory holding original raw media files after conversion or manual retirement (_Avoid: Backup folder, frozen storage_).

2. **Streaming & Playback**:
   - `Direct Play`: Zero-copy native byte-range streaming without server-side transcoding (_Avoid: Raw streaming, direct stream, passthrough_).
   - `Transcoded Play`: Adaptive HLS streaming generated on-demand by segmenting into fragmented MP4 chunks (_Avoid: Live stream, dynamic stream, re-encode_).
   - `Rendition`: Specific resolution, codec, and bitrate tier of a transcoded media stream (_Avoid: Quality preset, variant, profile_).
   - `Transcode Chunk`: Discrete temporal segment of media encoded independently into fragmented MP4 units (_Avoid: Segment, part, block, slice_).
   - `Seek Preview`: Cached frame thumbnail displayed at cursor or scrubber coordinates (_Avoid: Thumbnail, scrubber image, seek frame, sprite_).

3. **Identity, Access & Tracking**:
   - `User`: Registered, authenticated household member identified by a Google account with an assigned role (_Avoid: Account, subscriber, login_).
   - `Guest`: Unauthenticated local network caller granted baseline read-only streaming access (_Avoid: Anonymous user, visitor, public client_).
   - `Device`: Physical client hardware endpoint tracked by a persistent identifier (`ms_device_id`) (_Avoid: Client, machine, host_).
   - `Pairing Session`: Ephemeral QR-code or PIN-mediated handshake binding a living-room device to a user account (_Avoid: Login session, pairing token, device link_).
   - `Playback Progress`: Per-user persisted playback timestamp and completion ratio for a specific title (_Avoid: Resume point, watch status, timestamp_).

4. **Storage & Lifecycle**:
   - `Runtime Drive`: High-speed primary drive (`E:`) dedicated to the binary, database, transcode caches, and seek previews (_Avoid: App drive, system disk, local disk_).
   - `Storage Pool`: Aggregated capacity and health telemetry of primary runtime storage and secondary media storage (_Avoid: Disk pool, total storage, volume set_).
   - `Transcode Sweeper`: Background maintenance process that reconciles job history, evicts expired renditions, and enforces disk safety thresholds (_Avoid: Cleanup worker, garbage collector, cache pruner_).

---

## Verification & Skill Integration

- **Format Compliance**: Verified compliance with `GLOSSARY-FORMAT.md` — tight 1–2 sentence definitions describing what each concept *is*, explicit `_Avoid_` directives, clean grouping, and zero framework/implementation leakage.
- **Skill Discoverability**: Verified that `docs/agents/domain.md` references `GLOSSARY.md` at the root as the canonical vocabulary source for all downstream engineering skills (`/grill-with-docs`, `/to-spec`, `/to-tickets`, `/code-review`, `/wayfinder`).

Plan and walkthrough records are persisted at:
- [**`docs/GLOSSARY_CREATION_PLAN.md`**](file:///e:/MediaServer/docs/GLOSSARY_CREATION_PLAN.md)
- [**`docs/GLOSSARY_CREATION_WALKTHROUGH.md`**](file:///e:/MediaServer/docs/GLOSSARY_CREATION_WALKTHROUGH.md)
