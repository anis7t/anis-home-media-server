# Media Server

Anis' Home Media Server: a self-hosted personal streaming platform delivering a private movie library over local network and secure remote access.

## Language

### Catalog & Media

**Title**:
A canonical movie entry in the server's catalog enriched with TMDb metadata, artwork, and playback routes.
_Avoid_: Video, film, item, record

**Media File**:
The raw video container file on disk (such as `.mp4` or `.mkv`) stored within a media root.
_Avoid_: Movie file, asset, source

**Media Root**:
A configured filesystem directory actively monitored and scanned for media files.
_Avoid_: Library folder, video directory, storage mount

**Archive**:
The cold-storage directory holding original raw media files after conversion or manual retirement.
_Avoid_: Backup folder, frozen storage

### Streaming & Playback

**Direct Play**:
Zero-copy, native byte-range playback of browser-compatible video and audio streams without server-side transcoding.
_Avoid_: Raw streaming, direct stream, passthrough

**Transcoded Play**:
Adaptive HLS streaming generated on-demand by segmenting and re-encoding incompatible video into fragmented MP4 chunks.
_Avoid_: Live stream, dynamic stream, re-encode

**Rendition**:
A specific resolution, codec, and bitrate tier (such as 1080p H.264 or 2160p HEVC) of a transcoded media stream.
_Avoid_: Quality preset, variant, profile

**Transcode Chunk**:
A discrete temporal segment of media encoded independently into fragmented MP4 units.
_Avoid_: Segment, part, block, slice

**Seek Preview**:
A cached frame thumbnail displayed at cursor or scrubber coordinates to assist timeline navigation.
_Avoid_: Thumbnail, scrubber image, seek frame, sprite

### Identity, Access & Tracking

**User**:
A registered, authenticated household member identified by a Google account with an assigned role (`admin` or `viewer`).
_Avoid_: Account, subscriber, login

**Guest**:
An unauthenticated local network caller granted baseline read-only streaming access without login credentials.
_Avoid_: Anonymous user, visitor, public client

**Device**:
A physical client hardware endpoint tracked by a persistent identifier (`ms_device_id`).
_Avoid_: Client, machine, host

**Pairing Session**:
An ephemeral QR-code or PIN-mediated handshake binding a living-room device to a user account.
_Avoid_: Login session, pairing token, device link

**Playback Progress**:
A per-user persisted playback timestamp and completion ratio for a specific title.
_Avoid_: Resume point, watch status, timestamp

### Storage & Lifecycle

**Runtime Drive**:
The high-speed primary drive (`E:`) dedicated to the application binary, database, transcode caches, and seek previews.
_Avoid_: App drive, system disk, local disk

**Storage Pool**:
The aggregated capacity and health telemetry of primary runtime storage and secondary media storage.
_Avoid_: Disk pool, total storage, volume set

**Transcode Sweeper**:
The background maintenance process that reconciles job history, evicts expired renditions, and enforces disk safety thresholds.
_Avoid_: Cleanup worker, garbage collector, cache pruner
