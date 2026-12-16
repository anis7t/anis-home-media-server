use hex;
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use std::path::{Path, PathBuf};

pub struct HlsService;

impl HlsService {
    /// Strip Windows verbatim path prefix (\\?\) for hash determinism matching Python
    pub fn strip_verbatim(path_str: &str) -> &str {
        if let Some(stripped) = path_str.strip_prefix(r"\\?\") {
            stripped
        } else {
            path_str
        }
    }

    /// Return valid candidate HLS cache directory names matching Python's get_hls_candidates
    pub fn get_hls_candidates(path: &Path, roots: &[PathBuf]) -> HashSet<String> {
        let mut candidates = HashSet::new();
        let path_lossy = path.to_string_lossy();
        let path_str = Self::strip_verbatim(&path_lossy);

        let (size, mtime_ns) = match std::fs::metadata(path) {
            Ok(m) => {
                let size = m.len();
                let mtime_ns = m
                    .modified()
                    .ok()
                    .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                    .map(|d| d.as_nanos())
                    .unwrap_or(0);
                (Some(size), Some(mtime_ns))
            }
            Err(_) => (None, None),
        };

        if let (Some(s), Some(mt)) = (size, mtime_ns) {
            let primary_key = format!("hls:{}:{}:{}", path_str, s, mt);
            let mut hasher = Sha256::new();
            hasher.update(primary_key.as_bytes());
            candidates.insert(hex::encode(hasher.finalize()));
        }

        // Relative path across roots
        let mut rel: Option<PathBuf> = None;
        let mut sorted_roots = roots.to_vec();
        sorted_roots.sort_by_key(|r| std::cmp::Reverse(r.to_string_lossy().len()));

        for r in &sorted_roots {
            if let Ok(stripped) = path.strip_prefix(r) {
                rel = Some(stripped.to_path_buf());
                break;
            }
        }

        let rel_clean = rel.as_ref().and_then(|r| {
            let clean_parts: Vec<_> = r
                .components()
                .filter(|c| c.as_os_str() != ".archive")
                .collect();
            if clean_parts.is_empty() {
                None
            } else {
                let mut p = PathBuf::new();
                for c in clean_parts {
                    p.push(c);
                }
                Some(p)
            }
        });

        let file_name = path
            .file_name()
            .map(|f| f.to_string_lossy().to_string())
            .unwrap_or_default();

        if let (Some(s), Some(mt)) = (size, mtime_ns) {
            Self::insert_s3_candidates(&mut candidates, &file_name, s, mt);

            if let Some(ref r) = rel {
                Self::insert_s3_candidates(&mut candidates, &r.to_string_lossy(), s, mt);
            }

            if let Some(ref rc) = rel_clean {
                let rc_str = rc.to_string_lossy();
                Self::insert_s3_candidates(&mut candidates, &rc_str, s, mt);
                Self::insert_s3_candidates(&mut candidates, &format!(".archive/{}", rc_str), s, mt);
            }

            for root in roots {
                let root_file = root.join(&file_name);
                let k1 = format!(
                    "hls:{}:{}:{}",
                    Self::strip_verbatim(&root_file.to_string_lossy()),
                    s,
                    mt
                );
                let mut h1 = Sha256::new();
                h1.update(k1.as_bytes());
                candidates.insert(hex::encode(h1.finalize()));

                if let Some(ref r) = rel {
                    let root_rel = root.join(r);
                    let k2 = format!(
                        "hls:{}:{}:{}",
                        Self::strip_verbatim(&root_rel.to_string_lossy()),
                        s,
                        mt
                    );
                    let mut h2 = Sha256::new();
                    h2.update(k2.as_bytes());
                    candidates.insert(hex::encode(h2.finalize()));
                }

                if let Some(ref rc) = rel_clean {
                    let root_rc = root.join(rc);
                    let k3 = format!(
                        "hls:{}:{}:{}",
                        Self::strip_verbatim(&root_rc.to_string_lossy()),
                        s,
                        mt
                    );
                    let mut h3 = Sha256::new();
                    h3.update(k3.as_bytes());
                    candidates.insert(hex::encode(h3.finalize()));

                    let root_arch = root.join(".archive").join(rc);
                    let k4 = format!(
                        "hls:{}:{}:{}",
                        Self::strip_verbatim(&root_arch.to_string_lossy()),
                        s,
                        mt
                    );
                    let mut h4 = Sha256::new();
                    h4.update(k4.as_bytes());
                    candidates.insert(hex::encode(h4.finalize()));
                }
            }
        }

        let fallback_size = size.unwrap_or(0);
        let fb_key = format!("hls:{}:{}", file_name, fallback_size);
        let mut fb_hasher = Sha256::new();
        fb_hasher.update(fb_key.as_bytes());
        candidates.insert(hex::encode(fb_hasher.finalize()));

        candidates
    }

    /// Resolve the authoritative HLS cache directory for a given video path
    pub fn find_hls_dir(path: &Path, roots: &[PathBuf], cache_dir: &Path) -> PathBuf {
        let cache_base = cache_dir.join("hls");
        let (size, mtime_ns) = match std::fs::metadata(path) {
            Ok(m) => {
                let size = m.len();
                let mtime_ns = m
                    .modified()
                    .ok()
                    .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                    .map(|d| d.as_nanos())
                    .unwrap_or(0);
                (Some(size), Some(mtime_ns))
            }
            Err(_) => (None, None),
        };

        let primary_key = if let (Some(s), Some(mt)) = (size, mtime_ns) {
            let k = format!(
                "hls:{}:{}:{}",
                Self::strip_verbatim(&path.to_string_lossy()),
                s,
                mt
            );
            let mut hasher = Sha256::new();
            hasher.update(k.as_bytes());
            hex::encode(hasher.finalize())
        } else {
            let fn_str = path
                .file_name()
                .map(|f| f.to_string_lossy().to_string())
                .unwrap_or_default();
            let k = format!("hls:{}:0", fn_str);
            let mut hasher = Sha256::new();
            hasher.update(k.as_bytes());
            hex::encode(hasher.finalize())
        };

        let primary_dir = cache_base.join(&primary_key);
        let candidates = Self::get_hls_candidates(path, roots);

        let mut existing_dirs: Vec<PathBuf> = candidates
            .into_iter()
            .map(|cand| cache_base.join(cand))
            .filter(|d| d.is_dir())
            .collect();

        if existing_dirs.is_empty() {
            return primary_dir;
        }

        // 1. Prefer fully completed playlist with #EXT-X-ENDLIST (checking root and quality tiers)
        for d in &existing_dirs {
            if Self::is_hls_complete(d) {
                return d.clone();
            }
        }

        // 2. Prefer directory with most progress (segments / chunks across root and tiers)
        let mut best_dir = None;
        let mut max_progress = -1i64;

        for d in &existing_dirs {
            let prog = Self::calculate_dir_progress(d);
            if prog > max_progress {
                max_progress = prog;
                best_dir = Some(d.clone());
            }
        }

        if let Some(bd) = best_dir {
            if max_progress > 0 {
                return bd;
            }
        }

        if existing_dirs.contains(&primary_dir) {
            return primary_dir;
        }

        existing_dirs.remove(0)
    }

    /// Check if an HLS directory has reached 100% transcode completion (#EXT-X-ENDLIST).
    /// Inspects root playlist.m3u8, master.m3u8, and all known quality subdirectories.
    pub fn is_hls_complete(dir: &Path) -> bool {
        // 1. Root playlist or master
        for name in &["playlist.m3u8", "master.m3u8"] {
            let p = dir.join(name);
            if p.is_file() {
                if let Ok(content) = std::fs::read_to_string(&p) {
                    if content.contains("#EXT-X-ENDLIST") {
                        return true;
                    }
                }
            }
        }

        // 2. Tiered quality subdirectories
        for (label, _, _, _, _) in Self::STANDARD_QUALITIES {
            let p = dir.join(label).join("playlist.m3u8");
            if p.is_file() {
                if let Ok(content) = std::fs::read_to_string(&p) {
                    if content.contains("#EXT-X-ENDLIST") {
                        return true;
                    }
                }
            }
        }

        false
    }

    /// Calculate aggregate progress score (segments + chunks * 15) across root and quality subdirectories.
    pub fn calculate_dir_progress(dir: &Path) -> i64 {
        let mut score = Self::count_progress_in_single_dir(dir);

        // Also aggregate progress from tiered subdirectories
        for (label, _, _, _, _) in Self::STANDARD_QUALITIES {
            let q_dir = dir.join(label);
            if q_dir.is_dir() {
                score += Self::count_progress_in_single_dir(&q_dir);
            }
        }

        score
    }

    fn count_progress_in_single_dir(dir: &Path) -> i64 {
        let mut seg_count = 0i64;
        let mut chunk_count = 0i64;
        if let Ok(entries) = std::fs::read_dir(dir) {
            for entry in entries.flatten() {
                let name = entry.file_name().to_string_lossy().to_string();
                if name.ends_with(".ts") || name.ends_with(".m4s") {
                    seg_count += 1;
                } else if name.starts_with("chunk_") && name.ends_with(".m3u8") {
                    chunk_count += 1;
                }
            }
        }
        seg_count + (chunk_count * 15)
    }

    /// Standard quality tiers with resolution, bitrate, and codecs matching Apple HLS authoring specs.
    pub const STANDARD_QUALITIES: &'static [(&'static str, u32, u32, u64, &'static str)] = &[
        ("2160p", 3840, 2160, 14000000, "hvc1.1.6.L153.B0,mp4a.40.2"),
        ("1440p", 2560, 1440, 8000000, "avc1.640032,mp4a.40.2"),
        ("1080p", 1920, 1080, 4500000, "avc1.640028,mp4a.40.2"),
        ("720p", 1280, 720, 2200000, "avc1.64001f,mp4a.40.2"),
    ];

    /// Dynamically assemble an RFC 8216 multi-variant master playlist advertising all active quality tiers.
    pub fn build_master_playlist(base_hls_dir: &Path) -> Option<String> {
        let mut streams = Vec::new();

        // 1. Collect published tiered streams
        let hevc_10bit = crate::config::cpu_hevc_10bit_enabled();
        for (label, w, h, bandwidth, codecs) in Self::STANDARD_QUALITIES {
            let q_pl = base_hls_dir.join(label).join("playlist.m3u8");
            if q_pl.is_file() {
                if let Ok(content) = std::fs::read_to_string(&q_pl) {
                    if content.contains("segment_") {
                        let effective_codecs = if hevc_10bit {
                            if *h >= 2160 {
                                "hvc1.2.4.L153.B0,mp4a.40.2"
                            } else {
                                "hvc1.2.4.L123.B0,mp4a.40.2"
                            }
                        } else {
                            *codecs
                        };
                        streams.push(format!(
                            "#EXT-X-STREAM-INF:BANDWIDTH={},RESOLUTION={}x{},CODECS=\"{}\"\n{}/playlist.m3u8",
                            bandwidth, w, h, effective_codecs, label
                        ));
                    }
                }
            }
        }

        // 2. If no quality subdirectories exist, check for legacy root playlist
        if streams.is_empty() {
            let root_pl = base_hls_dir.join("playlist.m3u8");
            if root_pl.is_file() {
                if let Ok(content) = std::fs::read_to_string(&root_pl) {
                    if content.contains("segment_") {
                        if content.contains("#EXT-X-STREAM-INF") {
                            return Some(content);
                        }
                        streams.push(
                            "#EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1920x1080,CODECS=\"avc1.640028,mp4a.40.2\"\nplaylist.m3u8".to_string()
                        );
                    }
                }
            }
        }

        if streams.is_empty() {
            return None;
        }

        let mut out = String::from("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n\n");
        out.push_str(&streams.join("\n\n"));
        out.push('\n');
        Some(out)
    }

    /// Write or synchronize `master.m3u8` to disk inside `base_hls_dir`.
    pub fn update_master_playlist_file(base_hls_dir: &Path) -> Option<PathBuf> {
        if let Some(master_content) = Self::build_master_playlist(base_hls_dir) {
            let master_path = base_hls_dir.join("master.m3u8");
            if let Ok(()) = std::fs::write(&master_path, master_content) {
                return Some(master_path);
            }
        }
        None
    }

    fn insert_s3_candidates(
        candidates: &mut HashSet<String>,
        rel_str: &str,
        size: u64,
        mtime_ns: u128,
    ) {
        let normalized = rel_str.replace('\\', "/");
        let trimmed = normalized.trim_start_matches('/');
        if trimmed.is_empty() {
            return;
        }
        for mt in [mtime_ns, (mtime_ns / 1_000_000_000) * 1_000_000_000] {
            let k = format!("hls:s3:{}:{}:{}", trimmed, size, mt);
            let mut h = Sha256::new();
            h.update(k.as_bytes());
            candidates.insert(hex::encode(h.finalize()));
        }
    }

    /// Check if base HLS directory contains multiple active quality tiers.
    pub fn has_multiple_qualities(base_hls_dir: &Path) -> bool {
        let mut count = 0;
        for (label, _, _, _, _) in Self::STANDARD_QUALITIES {
            let q_pl = base_hls_dir.join(label).join("playlist.m3u8");
            if q_pl.is_file() {
                count += 1;
                if count >= 2 {
                    return true;
                }
            }
        }
        false
    }

    /// Resolve the authoritative HLS cache directory for a given video path and optional quality tier.
    pub fn find_hls_quality_dir(
        path: &Path,
        roots: &[PathBuf],
        cache_dir: &Path,
        quality: Option<&str>,
    ) -> PathBuf {
        let base_dir = Self::find_hls_dir(path, roots, cache_dir);
        Self::resolve_quality_dir(&base_dir, quality)
    }

    /// Deterministic HLS cache directory for an S3-hosted media object.
    pub fn find_hls_dir_for_s3(
        rel_path: &str,
        size: u64,
        mtime_ns: u128,
        cache_dir: &Path,
    ) -> PathBuf {
        let k = format!(
            "hls:s3:{}:{}:{}",
            rel_path.trim_start_matches('/'),
            size,
            mtime_ns
        );
        let mut hasher = Sha256::new();
        hasher.update(k.as_bytes());
        cache_dir.join("hls").join(hex::encode(hasher.finalize()))
    }

    pub fn find_hls_quality_dir_for_s3(
        rel_path: &str,
        size: u64,
        mtime_ns: u128,
        cache_dir: &Path,
        quality: Option<&str>,
    ) -> PathBuf {
        let base_dir = Self::find_hls_dir_for_s3(rel_path, size, mtime_ns, cache_dir);
        Self::resolve_quality_dir(&base_dir, quality)
    }

    fn resolve_quality_dir(base_dir: &Path, quality: Option<&str>) -> PathBuf {
        match quality {
            Some(q) if !q.is_empty() && q != "default" => {
                let q_lower = q.to_ascii_lowercase();
                let norm = match q_lower.as_str() {
                    "4k" | "2160p" | "2160" => "2160p",
                    "2k" | "1440p" | "1440" => "1440p",
                    "1080p" | "1080" | "fhd" => "1080p",
                    "720p" | "720" | "hd" => "720p",
                    _ => q_lower.as_str(),
                };
                let q_dir = base_dir.join(norm);
                if norm == "1080p"
                    && !q_dir.join("playlist.m3u8").is_file()
                    && base_dir.join("playlist.m3u8").is_file()
                {
                    base_dir.to_path_buf()
                } else {
                    q_dir
                }
            }
            _ => {
                if !base_dir.join("playlist.m3u8").is_file()
                    && base_dir.join("1080p").join("playlist.m3u8").is_file()
                {
                    base_dir.join("1080p")
                } else {
                    base_dir.to_path_buf()
                }
            }
        }
    }

    /// Check if segment filename matches allowed HLS pattern: init.mp4, init_chunk_\d+.mp4 or segment_\d{6}\.(ts|m4s)
    pub fn is_valid_segment_name(segment: &str) -> bool {
        if segment == "init.mp4" {
            return true;
        }
        if let Some(rest) = segment.strip_prefix("init_chunk_") {
            if let Some(num) = rest.strip_suffix(".mp4") {
                if !num.is_empty() && num.chars().all(|c| c.is_ascii_digit()) {
                    return true;
                }
            }
        }
        if let Some(rest) = segment.strip_prefix("segment_") {
            if let Some((num, ext)) = rest.split_once('.') {
                if (ext == "ts" || ext == "m4s")
                    && num.len() == 6
                    && num.chars().all(|c| c.is_ascii_digit())
                {
                    return true;
                }
            }
        }
        false
    }

    /// Adjust `#EXT-X-TARGETDURATION` declaration to ceiling of longest #EXTINF label
    pub fn honest_target_duration(text: &str) -> String {
        let mut longest = 0.0f64;
        for line in text.lines() {
            if let Some(rest) = line.strip_prefix("#EXTINF:") {
                let num_str = rest.trim_end_matches(',').split(',').next().unwrap_or("0");
                if let Ok(dur) = num_str.trim().parse::<f64>() {
                    if dur > longest {
                        longest = dur;
                    }
                }
            }
        }

        if longest <= 0.0 {
            return text.to_string();
        }

        let target = longest.ceil() as u64;
        let mut replaced = false;
        let mut output = Vec::new();

        for line in text.lines() {
            if let Some(rest) = line.strip_prefix("#EXT-X-TARGETDURATION:") {
                if let Ok(declared) = rest.trim().parse::<u64>() {
                    if declared < target {
                        output.push(format!("#EXT-X-TARGETDURATION:{}", target));
                        replaced = true;
                        continue;
                    }
                }
                output.push(line.to_string());
                replaced = true;
            } else {
                output.push(line.to_string());
            }
        }

        if !replaced {
            let mut new_output = Vec::new();
            for line in output {
                new_output.push(line.clone());
                if line.starts_with("#EXTM3U") {
                    new_output.push(format!("#EXT-X-TARGETDURATION:{}", target));
                }
            }
            output = new_output;
        }

        // Ensure #EXT-X-PLAYLIST-TYPE is declared per RFC 8216 and GEMINI.md Rule 3
        if !output.iter().any(|l| l.starts_with("#EXT-X-PLAYLIST-TYPE")) {
            let has_endlist = output.iter().any(|l| l.trim() == "#EXT-X-ENDLIST");
            let ptype = if has_endlist {
                "#EXT-X-PLAYLIST-TYPE:VOD"
            } else {
                "#EXT-X-PLAYLIST-TYPE:EVENT"
            };
            let mut with_ptype = Vec::new();
            let mut inserted = false;
            for line in output {
                with_ptype.push(line.clone());
                if !inserted
                    && (line.starts_with("#EXT-X-START:")
                        || line.starts_with("#EXT-X-TARGETDURATION:"))
                {
                    with_ptype.push(ptype.to_string());
                    inserted = true;
                }
            }
            if !inserted {
                with_ptype.push(ptype.to_string());
            }
            return with_ptype.join("\n") + "\n";
        }

        output.join("\n") + "\n"
    }

    /// Slices an HLS media playlist so it starts directly at the segment spanning `start_sec`.
    /// This bypasses libavformat/mov.c's broken in-stream seek logic for fragmented MP4 HLS
    /// by ensuring the demuxer's initial probe initializes sample tables directly at the seek target.
    pub fn slice_playlist_at_offset(text: &str, start_sec: f64) -> String {
        if start_sec <= 0.0 {
            return text.to_string();
        }

        let lines: Vec<&str> = text.lines().collect();
        let has_endlist = lines.iter().any(|l| l.trim() == "#EXT-X-ENDLIST");
        let mut target_duration = 5u64;

        for &line in &lines {
            let trimmed = line.trim();
            if let Some(rest) = trimmed.strip_prefix("#EXT-X-TARGETDURATION:") {
                if let Ok(td) = rest.trim().parse::<u64>() {
                    target_duration = td;
                }
            }
        }

        struct SegEntry<'a> {
            extinf_line: &'a str,
            filename_line: &'a str,
            duration: f64,
            init_map: Option<&'a str>,
            discontinuity: bool,
        }

        let mut segments: Vec<SegEntry> = Vec::new();
        let mut current_map: Option<&str> = None;
        let mut next_is_discont = false;
        let mut i = 0;

        while i < lines.len() {
            let trimmed = lines[i].trim();
            if trimmed.starts_with("#EXT-X-MAP:") {
                current_map = Some(trimmed);
            } else if trimmed == "#EXT-X-DISCONTINUITY" {
                next_is_discont = true;
            } else if trimmed.starts_with("#EXTINF:") {
                let extinf = trimmed;
                let dur = extinf
                    .strip_prefix("#EXTINF:")
                    .and_then(|s| s.split(',').next())
                    .and_then(|s| s.trim().parse::<f64>().ok())
                    .unwrap_or(0.0);

                if i + 1 < lines.len() {
                    let next_line = lines[i + 1].trim();
                    if !next_line.starts_with('#') && !next_line.is_empty() {
                        segments.push(SegEntry {
                            extinf_line: extinf,
                            filename_line: next_line,
                            duration: dur,
                            init_map: current_map,
                            discontinuity: next_is_discont,
                        });
                        next_is_discont = false;
                        i += 1;
                    }
                }
            }
            i += 1;
        }

        if segments.is_empty() {
            return text.to_string();
        }

        let mut cum_dur = 0.0;
        let mut slice_idx = 0;
        for (idx, seg) in segments.iter().enumerate() {
            if cum_dur + seg.duration > start_sec {
                slice_idx = idx;
                break;
            }
            cum_dur += seg.duration;
            slice_idx = idx;
        }

        let mut out = Vec::new();
        out.push("#EXTM3U".to_string());
        out.push("#EXT-X-VERSION:7".to_string());
        out.push(format!("#EXT-X-TARGETDURATION:{}", target_duration));
        out.push(format!("#EXT-X-MEDIA-SEQUENCE:{}", slice_idx));
        out.push("#EXT-X-INDEPENDENT-SEGMENTS".to_string());
        out.push("#EXT-X-START:TIME-OFFSET=0".to_string());
        if has_endlist {
            out.push("#EXT-X-PLAYLIST-TYPE:VOD".to_string());
        } else {
            out.push("#EXT-X-PLAYLIST-TYPE:EVENT".to_string());
        }

        let initial_map = segments[slice_idx]
            .init_map
            .unwrap_or("#EXT-X-MAP:URI=\"init_chunk_0.mp4\"");
        out.push(initial_map.to_string());

        let mut last_map = Some(initial_map);
        for (idx, seg) in segments[slice_idx..].iter().enumerate() {
            if idx > 0 && seg.discontinuity {
                out.push("#EXT-X-DISCONTINUITY".to_string());
            }
            if idx > 0 && seg.init_map != last_map {
                if let Some(m) = seg.init_map {
                    out.push(m.to_string());
                    last_map = Some(m);
                }
            }
            out.push(seg.extinf_line.to_string());
            out.push(seg.filename_line.to_string());
        }

        if has_endlist {
            out.push("#EXT-X-ENDLIST".to_string());
        }

        out.join("\n") + "\n"
    }

    /// Deterministic cache file path for transcoded MP4 matching Python transcode_cache_path
    pub fn get_transcode_cache_path(path: &Path, mode: &str, cache_dir: &Path) -> PathBuf {
        let canonical = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        let path_lossy = canonical.to_string_lossy();
        let path_str = Self::strip_verbatim(&path_lossy);
        let (size, mtime_ns) = match std::fs::metadata(&canonical) {
            Ok(m) => {
                let size = m.len();
                let mtime_ns = m
                    .modified()
                    .ok()
                    .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                    .map(|d| d.as_nanos())
                    .unwrap_or(0);
                (size, mtime_ns)
            }
            Err(_) => (0, 0),
        };

        let stamp = format!("{}:{}:{}", path_str, size, mtime_ns);
        Self::transcode_cache_path_from_stamp(&stamp, mode, cache_dir)
    }

    pub fn get_transcode_cache_path_for_s3(
        rel_path: &str,
        size: u64,
        mtime_ns: u128,
        mode: &str,
        cache_dir: &Path,
    ) -> PathBuf {
        let stamp = format!(
            "s3:{}:{}:{}",
            rel_path.trim_start_matches('/'),
            size,
            mtime_ns
        );
        Self::transcode_cache_path_from_stamp(&stamp, mode, cache_dir)
    }

    fn transcode_cache_path_from_stamp(stamp: &str, mode: &str, cache_dir: &Path) -> PathBuf {
        let key_str = if mode == "direct" {
            stamp.to_string()
        } else {
            format!("{}:{}", mode, stamp)
        };

        let mut hasher = Sha256::new();
        hasher.update(key_str.as_bytes());
        let hash = hex::encode(hasher.finalize());

        cache_dir.join("transcodes").join(format!("{}.mp4", hash))
    }

    /// Return the hex hash directory name of a base HLS directory.
    pub fn hls_hash(base_dir: &Path) -> Option<String> {
        base_dir
            .file_name()
            .and_then(|n| n.to_str())
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string())
    }

    pub fn normalize_quality_label(quality: Option<&str>) -> Option<String> {
        let q = quality?.trim();
        if q.is_empty() || q == "default" {
            return None;
        }
        let q_lower = q.to_ascii_lowercase();
        let norm = match q_lower.as_str() {
            "4k" | "2160p" | "2160" => "2160p",
            "2k" | "1440p" | "1440" => "1440p",
            "1080p" | "1080" | "fhd" => "1080p",
            "720p" | "720" | "hd" => "720p",
            _ => q_lower.as_str(),
        };
        Some(norm.to_string())
    }

    /// Check whether an HLS directory is complete locally or in S3 (`.hls/<hash>/...`).
    pub async fn is_hls_complete_with_s3(base_dir: &Path) -> bool {
        if Self::is_hls_complete(base_dir) {
            return true;
        }
        let Some(s3) = crate::services::s3_media::S3MediaService::global().await else {
            return false;
        };
        let Some(hash) = Self::hls_hash(base_dir) else {
            return false;
        };
        for &(label, _, _, _, _) in Self::STANDARD_QUALITIES {
            let key = s3.hls_object_key(&hash, &format!("{}/playlist.m3u8", label));
            if let Some(text) = s3.get_object_string_opt(&key).await {
                if text.contains("#EXT-X-ENDLIST") {
                    return true;
                }
            }
        }
        let root_key = s3.hls_object_key(&hash, "playlist.m3u8");
        if let Some(text) = s3.get_object_string_opt(&root_key).await {
            return text.contains("#EXT-X-ENDLIST");
        }
        false
    }

    /// Check whether a specific quality playlist is complete locally or in S3.
    pub async fn is_quality_complete_with_s3(base_dir: &Path, label: &str) -> bool {
        let local_pl = Self::resolve_quality_dir(base_dir, Some(label)).join("playlist.m3u8");
        if local_pl.is_file() {
            if let Ok(content) = std::fs::read_to_string(&local_pl) {
                if content.contains("#EXT-X-ENDLIST") {
                    return true;
                }
            }
        }
        let Some(s3) = crate::services::s3_media::S3MediaService::global().await else {
            return false;
        };
        let Some(hash) = Self::hls_hash(base_dir) else {
            return false;
        };
        let norm = Self::normalize_quality_label(Some(label)).unwrap_or_else(|| label.to_string());
        let key = s3.hls_object_key(&hash, &format!("{}/playlist.m3u8", norm));
        s3.get_object_string_opt(&key)
            .await
            .map(|text| text.contains("#EXT-X-ENDLIST"))
            .unwrap_or(false)
    }

    /// Fetch `master.m3u8` from S3 when not present locally.
    pub async fn get_master_playlist_from_s3(base_dir: &Path) -> Option<String> {
        let s3 = crate::services::s3_media::S3MediaService::global().await?;
        let hash = Self::hls_hash(base_dir)?;
        let key = s3.hls_object_key(&hash, "master.m3u8");
        s3.get_object_string_opt(&key)
            .await
            .filter(|s| s.contains("#EXT-X-STREAM-INF"))
    }

    /// Fetch `<quality>/playlist.m3u8` (or `1080p`/root fallback) from S3.
    pub async fn get_quality_playlist_from_s3(
        base_dir: &Path,
        quality: Option<&str>,
    ) -> Option<String> {
        let s3 = crate::services::s3_media::S3MediaService::global().await?;
        let hash = Self::hls_hash(base_dir)?;
        let candidates: Vec<String> = match Self::normalize_quality_label(quality) {
            Some(q) => vec![format!("{}/playlist.m3u8", q)],
            None => vec![
                "playlist.m3u8".to_string(),
                "1080p/playlist.m3u8".to_string(),
            ],
        };
        for sub in candidates {
            let key = s3.hls_object_key(&hash, &sub);
            if let Some(text) = s3.get_object_string_opt(&key).await {
                if text.contains("segment_") {
                    return Some(text);
                }
            }
        }
        None
    }

    /// Resolve a playable segment URL from S3 when the segment is not cached locally.
    pub async fn resolve_s3_segment_url(
        base_dir: &Path,
        quality: Option<&str>,
        target: &str,
    ) -> Option<String> {
        let s3 = crate::services::s3_media::S3MediaService::global().await?;
        let hash = Self::hls_hash(base_dir)?;
        let candidates: Vec<String> = match Self::normalize_quality_label(quality) {
            Some(q) => vec![format!("{}/{}", q, target)],
            None => vec![target.to_string(), format!("1080p/{}", target)],
        };
        for sub in candidates {
            let key = s3.hls_object_key(&hash, &sub);
            if s3.head_object_exists(&key).await {
                if let Ok(url) = s3.delivery_url(&key, 21_600).await {
                    return Some(url);
                }
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::HlsService;
    use std::fs;
    use std::time::UNIX_EPOCH;

    #[test]
    fn get_hls_candidates_includes_s3_keys_and_find_hls_dir_resolves_them() {
        let tmp = std::env::temp_dir().join(format!("hls_s3_cand_test_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        let root = tmp.join("Flicks");
        let nested_dir = root.join("Action");
        let cache_dir = tmp.join("cache");
        fs::create_dir_all(&nested_dir).unwrap();
        fs::create_dir_all(&cache_dir).unwrap();

        let movie_path = nested_dir.join("Test.Movie.2026.mkv");
        fs::write(&movie_path, b"dummy-mkv-bytes").unwrap();

        let meta = fs::metadata(&movie_path).unwrap();
        let size = meta.len();
        let mtime_ns = meta
            .modified()
            .unwrap()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();

        let roots = vec![root.clone()];
        let candidates = HlsService::get_hls_candidates(&movie_path, &roots);

        let s3_nested_dir = HlsService::find_hls_dir_for_s3(
            "Action/Test.Movie.2026.mkv",
            size,
            mtime_ns,
            &cache_dir,
        );
        let s3_nested_hash = s3_nested_dir
            .file_name()
            .unwrap()
            .to_string_lossy()
            .to_string();
        assert!(
            candidates.contains(&s3_nested_hash),
            "candidates should include S3 nested rel_path hash"
        );

        let s3_root_dir =
            HlsService::find_hls_dir_for_s3("Test.Movie.2026.mkv", size, mtime_ns, &cache_dir);
        let s3_root_hash = s3_root_dir
            .file_name()
            .unwrap()
            .to_string_lossy()
            .to_string();
        assert!(
            candidates.contains(&s3_root_hash),
            "candidates should include S3 basename hash"
        );

        // Simulate a synced S3 HLS cache directory with a completed playlist
        let tier_dir = s3_nested_dir.join("1080p");
        fs::create_dir_all(&tier_dir).unwrap();
        fs::write(tier_dir.join("playlist.m3u8"), "#EXTM3U\n#EXT-X-ENDLIST\n").unwrap();

        let resolved = HlsService::find_hls_dir(&movie_path, &roots, &cache_dir);
        assert_eq!(resolved, s3_nested_dir);

        let _ = fs::remove_dir_all(&tmp);
    }
}
