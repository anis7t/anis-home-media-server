use crate::error::AppError;
use crate::models::subtitle::{EmbeddedSubtitleStream, SubtitleTrack};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::{BufReader, Read, Seek, SeekFrom};
use std::path::{Component, Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;
use tokio::sync::{watch, Semaphore};
use tracing::{debug, info, warn};

const SUPPORTED_EMBEDDED_CODECS: [&str; 6] = ["subrip", "webvtt", "mov_text", "ass", "ssa", "text"];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EmbeddedExtractMode {
    Auto,
    ForceMkvExtract,
    ForceFfmpeg,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum EmbeddedExtractStatus {
    Ready(PathBuf),
    InProgress,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum BatchExtractState {
    Running,
    Done,
    Failed(String),
}

#[derive(Clone, Debug)]
struct MkvToolBinaries {
    mkvmerge: PathBuf,
    mkvextract: PathBuf,
}

#[derive(Clone, Debug)]
struct FfprobeSubtitleMapping {
    stream: EmbeddedSubtitleStream,
    subtitle_ordinal: usize,
}

static EMBEDDED_BATCH_JOBS: OnceLock<Mutex<HashMap<String, watch::Sender<BatchExtractState>>>> =
    OnceLock::new();
static MKV_TOOL_BINS: OnceLock<Option<MkvToolBinaries>> = OnceLock::new();
static WARMUP_SEMAPHORE: OnceLock<Semaphore> = OnceLock::new();

pub struct SubtitleService;

impl SubtitleService {
    /// Clean a WebVTT payload by normalizing line endings, removing any UTF-8 BOM,
    /// and collapsing duplicate leading `WEBVTT` headers (e.g. `WEBVTT\n\nWEBVTT\n`).
    pub fn clean_vtt_header(text: &str) -> String {
        let stripped_bom = text.trim_start_matches('\u{feff}');
        let normalized = stripped_bom.replace("\r\n", "\n").replace('\r', "\n");
        let mut lines = normalized.lines().peekable();
        let mut saw_header = false;

        while let Some(line) = lines.peek() {
            let t = line.trim();
            if t == "WEBVTT" || t.starts_with("WEBVTT ") || t.starts_with("WEBVTT\t") {
                saw_header = true;
                lines.next();
                while let Some(next_line) = lines.peek() {
                    if next_line.trim().is_empty() {
                        lines.next();
                    } else {
                        break;
                    }
                }
            } else if saw_header && t.is_empty() {
                lines.next();
            } else {
                break;
            }
        }

        let body: Vec<&str> = lines.collect();
        if body.is_empty() {
            "WEBVTT\n".to_string()
        } else {
            format!("WEBVTT\n\n{}", body.join("\n"))
        }
    }

    /// Convert an SRT-formatted (or existing WebVTT) subtitle string to standard
    /// WebVTT format, with optional time offset shifting (in seconds).
    pub fn srt_to_vtt(text: &str, offset_sec: f64) -> String {
        let stripped_bom = text.trim_start_matches('\u{feff}');
        let normalized = stripped_bom.replace("\r\n", "\n").replace('\r', "\n");
        let is_already_vtt = normalized.trim_start().starts_with("WEBVTT");

        if is_already_vtt {
            let cleaned = Self::clean_vtt_header(&normalized);
            if offset_sec == 0.0 {
                return cleaned;
            }
            let mut out = Vec::new();
            for line in cleaned.lines() {
                if line.contains("-->") {
                    if let Some((start_raw, end_and_rest)) = line.split_once("-->") {
                        let start_ts = start_raw.trim();
                        let trimmed_end = end_and_rest.trim();
                        let (end_ts, rest) = match trimmed_end.split_once(' ') {
                            Some((e, r)) => (e.trim(), format!(" {}", r)),
                            None => (trimmed_end, String::new()),
                        };
                        let s = Self::shift_timestamp(start_ts, offset_sec);
                        let e = Self::shift_timestamp(end_ts, offset_sec);
                        out.push(format!("{} --> {}{}", s, e, rest));
                        continue;
                    }
                }
                out.push(line.to_string());
            }
            return out.join("\n");
        }

        let mut out = Vec::new();
        out.push("WEBVTT\n".to_string());

        for line in normalized.lines() {
            let trimmed = line.trim();
            // Skip SRT cue index numbers (lines consisting only of digits)
            if trimmed.chars().all(|c| c.is_ascii_digit())
                && !trimmed.is_empty()
                && out
                    .last()
                    .map(|l| l.is_empty() || l.starts_with("WEBVTT"))
                    .unwrap_or(true)
            {
                continue;
            }

            if line.contains("-->") {
                if let Some((start_raw, end_and_rest)) = line.split_once("-->") {
                    let start_ts = start_raw.trim();
                    let trimmed_end = end_and_rest.trim();
                    let (end_ts, rest) = match trimmed_end.split_once(' ') {
                        Some((e, r)) => (e.trim(), format!(" {}", r)),
                        None => (trimmed_end, String::new()),
                    };

                    let s = if offset_sec != 0.0 {
                        Self::shift_timestamp(start_ts, offset_sec)
                    } else {
                        start_ts.replace(',', ".")
                    };

                    let e = if offset_sec != 0.0 {
                        Self::shift_timestamp(end_ts, offset_sec)
                    } else {
                        end_ts.replace(',', ".")
                    };

                    out.push(format!("{} --> {}{}", s, e, rest));
                } else {
                    out.push(line.to_string());
                }
            } else {
                out.push(line.to_string());
            }
        }

        out.join("\n")
    }

    /// Normalize an existing WebVTT or SRT subtitle payload to valid single-header WebVTT
    /// with optional timestamp offset shifting.
    pub fn normalize_vtt(text: &str, offset_sec: f64) -> String {
        Self::srt_to_vtt(text, offset_sec)
    }

    /// Shift a timestamp string (HH:MM:SS.mmm or MM:SS.mmm) by offset_sec.
    pub fn shift_timestamp(ts: &str, offset_sec: f64) -> String {
        let clean = ts.trim().replace(',', ".");
        let parts: Vec<&str> = clean.split(':').collect();
        let (h, m, s) = match parts.len() {
            3 => (
                parts[0].parse::<f64>().unwrap_or(0.0),
                parts[1].parse::<f64>().unwrap_or(0.0),
                parts[2].parse::<f64>().unwrap_or(0.0),
            ),
            2 => (
                0.0,
                parts[0].parse::<f64>().unwrap_or(0.0),
                parts[1].parse::<f64>().unwrap_or(0.0),
            ),
            _ => return ts.to_string(),
        };

        let total_s = (h * 3600.0 + m * 60.0 + s + offset_sec).max(0.0);
        let nh = (total_s / 3600.0).floor() as u64;
        let nm = ((total_s % 3600.0) / 60.0).floor() as u64;
        let ns = total_s % 60.0;
        format!("{:02}:{:02}:{:06.3}", nh, nm, ns)
    }

    /// Detect ISO 639-1 language code from subtitle text content.
    pub fn detect_subtitle_language(text: &str) -> String {
        let lines: Vec<&str> = text
            .lines()
            .map(|l| l.trim())
            .filter(|l| {
                !l.is_empty()
                    && !l.chars().all(|c| c.is_ascii_digit())
                    && !l.contains("-->")
                    && !l.starts_with("WEBVTT")
            })
            .take(100)
            .collect();

        if lines.is_empty() {
            return "und".to_string();
        }

        let sample = lines.join(" ").to_lowercase();

        // 1. Non-Latin Unicode script checks
        for ch in sample.chars() {
            match ch {
                '\u{0900}'..='\u{097F}' => return "hi".to_string(), // Devanagari / Hindi
                '\u{0400}'..='\u{04FF}' => return "ru".to_string(), // Cyrillic / Russian
                '\u{4E00}'..='\u{9FFF}' => return "zh".to_string(), // Hanzi / Chinese
                '\u{3040}'..='\u{30FF}' => return "ja".to_string(), // Hiragana / Katakana
                '\u{AC00}'..='\u{D7AF}' => return "ko".to_string(), // Hangul / Korean
                '\u{0600}'..='\u{06FF}' => return "ar".to_string(), // Arabic
                '\u{0980}'..='\u{09FF}' => return "bn".to_string(), // Bengali
                _ => {}
            }
        }

        // 2. Vocabulary stop-word frequency analysis
        let words: HashSet<&str> = sample
            .split(|c: char| !c.is_alphabetic())
            .filter(|w| w.len() >= 2)
            .collect();

        if words.is_empty() {
            return "und".to_string();
        }

        let en_words: HashSet<&str> = [
            "the", "and", "to", "of", "in", "is", "it", "you", "that", "he", "was", "for", "on",
            "are", "with", "as", "his", "they", "at", "have", "this", "from", "or", "had", "by",
            "not", "but", "what", "some", "we", "can", "out", "other", "were", "all", "there",
            "when", "up", "your", "how", "said", "an", "each", "she",
        ]
        .iter()
        .copied()
        .collect();

        let es_words: HashSet<&str> = [
            "que", "de", "no", "la", "el", "es", "en", "lo", "un", "por", "me", "una", "te", "los",
            "se", "con", "para", "mi", "está", "si", "bien", "pero", "yo", "eso", "las", "más",
        ]
        .iter()
        .copied()
        .collect();

        let fr_words: HashSet<&str> = [
            "de", "je", "est", "pas", "que", "le", "la", "tu", "un", "il", "et", "ce", "en", "on",
            "une", "les", "pour", "des", "dans", "moi", "qui", "nous", "elle", "mais", "du",
        ]
        .iter()
        .copied()
        .collect();

        let de_words: HashSet<&str> = [
            "das", "ist", "du", "nicht", "die", "es", "und", "sie", "der", "was", "wir", "zu",
            "ein", "ich", "in", "dem", "mit", "den", "so", "eine", "auf", "mich", "dass",
        ]
        .iter()
        .copied()
        .collect();

        let it_words: HashSet<&str> = [
            "che", "non", "di", "la", "il", "un", "sono", "per", "una", "in", "mi", "ho", "ma",
            "ha", "si", "lo", "ti", "le", "cosa", "con", "ci", "io", "questo", "bene",
        ]
        .iter()
        .copied()
        .collect();

        let pt_words: HashSet<&str> = [
            "que", "não", "de", "um", "para", "uma", "com", "ele", "em", "os", "no", "se", "na",
            "por", "mais", "as", "dos", "como", "mas", "foi", "ao", "das",
        ]
        .iter()
        .copied()
        .collect();

        let scores = [
            ("en", words.intersection(&en_words).count()),
            ("es", words.intersection(&es_words).count()),
            ("fr", words.intersection(&fr_words).count()),
            ("de", words.intersection(&de_words).count()),
            ("it", words.intersection(&it_words).count()),
            ("pt", words.intersection(&pt_words).count()),
        ];

        let mut best_lang = "und";
        let mut best_score = 0;
        for (lang, score) in scores {
            if score > best_score {
                best_score = score;
                best_lang = lang;
            }
        }

        if best_score >= 3 {
            return best_lang.to_string();
        }
        if words.intersection(&en_words).count() >= 1 {
            return "en".to_string();
        }

        "und".to_string()
    }

    /// Derive normalized short movie name (e.g. "gladiator", "the_odyssey").
    pub fn get_short_movie_name(path: &Path) -> String {
        let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("video");

        let clean: String = stem
            .chars()
            .map(|c| {
                if c.is_alphanumeric() {
                    c.to_ascii_lowercase()
                } else {
                    '_'
                }
            })
            .collect();

        let trimmed = clean.trim_matches('_');
        if trimmed.is_empty() {
            "video".to_string()
        } else {
            trimmed.to_string()
        }
    }

    /// Resolve a sidecar subtitle file next to the video or across mirror storage roots.
    pub fn resolve_sidecar_file(
        video_path: &Path,
        name: &str,
        roots: &[PathBuf],
    ) -> Result<PathBuf, AppError> {
        let ext = Path::new(name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_lowercase();

        if ext != "srt" && ext != "vtt" {
            return Err(AppError::BadRequest(
                "Only .srt and .vtt subtitles are supported".to_string(),
            ));
        }

        // Traversal rejection for subtitle name
        for comp in Path::new(name).components() {
            match comp {
                Component::ParentDir | Component::Prefix(_) | Component::RootDir => {
                    return Err(AppError::Forbidden("Invalid subtitle name".to_string()));
                }
                _ => {}
            }
        }

        let parent_dir = video_path
            .parent()
            .ok_or_else(|| AppError::NotFound("Video directory not found".to_string()))?;

        // 1. Direct sibling in video's directory
        let direct_candidate = parent_dir.join(name);
        if direct_candidate.is_file() {
            return Self::verify_containment(&direct_candidate, roots);
        }

        // 2. Cross-root mirror discovery (e.g. archived media)
        for root in roots {
            if let Ok(rel) = parent_dir.strip_prefix(root) {
                let clean_parts: Vec<_> = rel
                    .components()
                    .filter(|c| c.as_os_str() != ".archive")
                    .collect();
                let mut clean_rel = PathBuf::new();
                for p in clean_parts {
                    clean_rel.push(p.as_os_str());
                }

                for other_root in roots {
                    let cand = other_root.join(&clean_rel).join(name);
                    if cand.is_file() {
                        return Self::verify_containment(&cand, roots);
                    }
                }
            }
        }

        // 3. Fallback to root directly
        for root in roots {
            let cand = root.join(name);
            if cand.is_file() {
                return Self::verify_containment(&cand, roots);
            }
        }

        Err(AppError::NotFound(format!("Subtitle '{}' not found", name)))
    }

    fn verify_containment(path: &Path, roots: &[PathBuf]) -> Result<PathBuf, AppError> {
        if let Ok(canon_path) = path.canonicalize() {
            for root in roots {
                if let Ok(canon_root) = root.canonicalize() {
                    if canon_path.starts_with(&canon_root) {
                        return Ok(canon_path);
                    }
                }
            }
        }
        Err(AppError::Forbidden(
            "Subtitle outside authorized media roots".to_string(),
        ))
    }

    /// Detect whether a subtitle title or filename marks a forced / signs-and-songs track.
    pub fn is_forced_label(text: &str) -> bool {
        text.split(|c: char| !c.is_alphanumeric()).any(|tok| {
            tok.eq_ignore_ascii_case("forced")
                || tok.eq_ignore_ascii_case("signs")
                || tok.eq_ignore_ascii_case("songs")
        })
    }

    /// Mark the first non-forced English track as default (clearing any prior default flags).
    pub fn mark_default_track(tracks: &mut [SubtitleTrack]) {
        for t in tracks.iter_mut() {
            t.default = false;
        }
        if let Some(track) = tracks.iter_mut().find(|t| t.lang == "en" && !t.is_forced) {
            track.default = true;
        }
    }

    /// Discover available local sidecar subtitle tracks for a movie.
    pub fn list_tracks(
        video_path: &Path,
        rel_filename: &str,
        roots: &[PathBuf],
    ) -> Vec<SubtitleTrack> {
        let mut results = Vec::new();
        let mut seen_names = HashSet::new();

        let video_stem = video_path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_lowercase();
        let short_name = Self::get_short_movie_name(video_path);

        let parent_dir = match video_path.parent() {
            Some(p) => p,
            None => return results,
        };

        // Collect search directories: parent_dir + mirror directories across roots
        let mut search_dirs = vec![parent_dir.to_path_buf()];
        for root in roots {
            if let Ok(rel) = parent_dir.strip_prefix(root) {
                let clean_parts: Vec<_> = rel
                    .components()
                    .filter(|c| c.as_os_str() != ".archive")
                    .collect();
                let mut clean_rel = PathBuf::new();
                for p in clean_parts {
                    clean_rel.push(p.as_os_str());
                }
                for other_root in roots {
                    let cand_dir = other_root.join(&clean_rel);
                    if cand_dir.is_dir() && !search_dirs.contains(&cand_dir) {
                        search_dirs.push(cand_dir);
                    }
                }
            }
        }

        for dir in search_dirs {
            let entries = match fs::read_dir(dir) {
                Ok(e) => e,
                Err(_) => continue,
            };

            for entry in entries.flatten() {
                let sub_path = entry.path();
                if !sub_path.is_file() {
                    continue;
                }

                let ext = sub_path
                    .extension()
                    .and_then(|e| e.to_str())
                    .unwrap_or("")
                    .to_lowercase();

                if ext != "srt" && ext != "vtt" {
                    continue;
                }

                let sub_name = match sub_path.file_name().and_then(|n| n.to_str()) {
                    Some(n) => n.to_string(),
                    None => continue,
                };

                if seen_names.contains(&sub_name) {
                    continue;
                }

                let sub_stem = sub_path
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .unwrap_or("")
                    .to_lowercase();

                let is_match = sub_stem == video_stem
                    || sub_stem.starts_with(&(video_stem.clone() + "."))
                    || sub_stem.starts_with(&(short_name.clone() + "_"));

                if is_match {
                    seen_names.insert(sub_name.clone());

                    // Read content for language detection
                    let text = fs::read_to_string(&sub_path).unwrap_or_default();
                    let mut lang = Self::detect_subtitle_language(&text);
                    if lang == "und"
                        && (sub_stem.ends_with(".en")
                            || sub_stem.ends_with(".eng")
                            || sub_stem.contains("_en_")
                            || sub_stem.ends_with("_en"))
                    {
                        lang = "en".to_string();
                    }

                    let label = match lang.as_str() {
                        "en" => "English",
                        "hi" => "Hindi",
                        "es" => "Spanish",
                        "fr" => "French",
                        "de" => "German",
                        "it" => "Italian",
                        "pt" => "Portuguese",
                        "ru" => "Russian",
                        "ja" => "Japanese",
                        "zh" => "Chinese",
                        "ko" => "Korean",
                        "ar" => "Arabic",
                        "bn" => "Bengali",
                        _ => "Subtitles",
                    };

                    let is_forced = Self::is_forced_label(&sub_stem);
                    let display_label = if is_forced {
                        format!("{} - Forced (Local)", label)
                    } else {
                        format!("{} (Local)", label)
                    };

                    results.push(SubtitleTrack {
                        id: format!("dir:{}", sub_name),
                        name: sub_name.clone(),
                        src: format!("/subtitles/{}/{}", rel_filename, sub_name),
                        lang,
                        label: display_label,
                        default: false,
                        is_forced,
                    });
                }
            }
        }

        Self::mark_default_track(&mut results);

        results
    }

    /// Compute 64-bit OpenSubtitles checksum hash for a media file.
    pub fn compute_opensubtitles_hash(path: &Path) -> Option<(String, u64)> {
        let file = fs::File::open(path).ok()?;
        let metadata = file.metadata().ok()?;
        let filesize = metadata.len();
        if filesize < 65536 * 2 {
            return None;
        }

        let mut hash_val: u64 = filesize;
        let mut reader = BufReader::new(file);
        let mut buf = [0u8; 8];

        // Read first 64KB (8192 64-bit unsigned words in little-endian)
        for _ in 0..(65536 / 8) {
            reader.read_exact(&mut buf).ok()?;
            let val = u64::from_le_bytes(buf);
            hash_val = hash_val.wrapping_add(val);
        }

        // Read last 64KB
        reader.seek(SeekFrom::Start(filesize - 65536)).ok()?;
        for _ in 0..(65536 / 8) {
            reader.read_exact(&mut buf).ok()?;
            let val = u64::from_le_bytes(buf);
            hash_val = hash_val.wrapping_add(val);
        }

        Some((format!("{:016x}", hash_val), filesize))
    }

    /// Fetch online English subtitles from OpenSubtitles via hash or movie title, saving to cache.
    ///
    /// Implements 24-hour negative match caching via `{short_hash}.nomatch` so titles without
    /// online subtitles do not repeatedly suffer an 8-second network delay on every playback or scan.
    pub async fn fetch_online_subtitle(
        video_path: &Path,
        title: &str,
        cache_dir: &Path,
    ) -> Option<PathBuf> {
        let meta = fs::metadata(video_path).ok()?;
        let size = meta.len();
        let path_str = video_path.to_string_lossy();
        let clean_path = path_str.strip_prefix(r"\\?\").unwrap_or(&path_str);
        let stamp = format!("{}:{}", clean_path, size);
        let mut hasher = Sha256::new();
        hasher.update(stamp.as_bytes());
        let short_hash = &hex::encode(hasher.finalize())[..16];

        let online_cache_dir = cache_dir.join("subtitles").join("online");
        tokio::fs::create_dir_all(&online_cache_dir).await.ok()?;
        let target = online_cache_dir.join(format!("{}.vtt", short_hash));
        if target.is_file() {
            if let Ok(m) = target.metadata() {
                if m.len() > 0 {
                    return Some(target);
                }
            }
        }

        // Check 24-hour negative-match cache marker
        let nomatch_target = online_cache_dir.join(format!("{}.nomatch", short_hash));
        if nomatch_target.is_file() {
            if let Ok(m) = nomatch_target.metadata() {
                if let Ok(modified) = m.modified() {
                    if let Ok(elapsed) = modified.elapsed() {
                        if elapsed < Duration::from_secs(24 * 3600) {
                            debug!(
                                "Proactive subtitles: 24h negative cache active for {} ('{}')",
                                short_hash, title
                            );
                            return None;
                        }
                    }
                }
            }
        }

        let client = match reqwest::Client::builder()
            .timeout(Duration::from_secs(8))
            .build()
        {
            Ok(c) => c,
            Err(_) => return None,
        };

        let mut download_url: Option<String> = None;

        // 1. Search by 64-bit MovieHash
        if let Some((hash, sz)) = Self::compute_opensubtitles_hash(video_path) {
            let url = format!(
                "https://rest.opensubtitles.org/search/moviebytesize-{}/moviehash-{}/sublanguageid-eng",
                sz, hash
            );
            if let Ok(res) = client
                .get(&url)
                .header("User-Agent", "TemporaryUserAgent")
                .send()
                .await
            {
                if res.status().is_success() {
                    if let Ok(items) = res.json::<serde_json::Value>().await {
                        if let Some(arr) = items.as_array() {
                            for item in arr {
                                if let Some(link) =
                                    item.get("SubDownloadLink").and_then(|l| l.as_str())
                                {
                                    download_url = Some(link.to_string());
                                    break;
                                }
                            }
                        }
                    }
                }
            }
        }

        // 2. Fallback search by title
        if download_url.is_none() && !title.is_empty() {
            let clean_title: String = title
                .chars()
                .filter(|c| c.is_alphanumeric() || c.is_whitespace())
                .collect();
            let encoded_title = clean_title.trim().replace(' ', "%20");
            if !encoded_title.is_empty() {
                let url = format!(
                    "https://rest.opensubtitles.org/search/query-{}/sublanguageid-eng",
                    encoded_title
                );
                if let Ok(res) = client
                    .get(&url)
                    .header("User-Agent", "TemporaryUserAgent")
                    .send()
                    .await
                {
                    if res.status().is_success() {
                        if let Ok(items) = res.json::<serde_json::Value>().await {
                            if let Some(arr) = items.as_array() {
                                for item in arr {
                                    if let Some(link) =
                                        item.get("SubDownloadLink").and_then(|l| l.as_str())
                                    {
                                        download_url = Some(link.to_string());
                                        break;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // 3. Download & decompress
        let Some(dl) = download_url else {
            // Write 24h negative-match cache marker
            let _ = tokio::fs::write(&nomatch_target, b"no_match").await;
            return None;
        };

        let dl_res = match client
            .get(&dl)
            .header("User-Agent", "TemporaryUserAgent")
            .send()
            .await
        {
            Ok(r) if r.status().is_success() => r,
            _ => return None,
        };

        let raw_bytes = dl_res.bytes().await.ok()?;

        // Decompress gzip payload or fallback to raw string
        let text = {
            let mut decoder = flate2::read::GzDecoder::new(&raw_bytes[..]);
            let mut decompressed = String::new();
            if decoder.read_to_string(&mut decompressed).is_ok() && !decompressed.is_empty() {
                decompressed
            } else {
                String::from_utf8_lossy(&raw_bytes).to_string()
            }
        };

        let vtt = Self::srt_to_vtt(&text, 0.0);
        let temp_target = online_cache_dir.join(format!("{}.part.vtt", short_hash));
        tokio::fs::write(&temp_target, vtt.as_bytes()).await.ok()?;
        tokio::fs::rename(&temp_target, &target).await.ok()?;

        // Remove negative cache marker if present
        let _ = tokio::fs::remove_file(&nomatch_target).await;

        Some(target)
    }

    /// Check whether a movie already has English subtitles available
    /// (via local sidecars, embedded container tracks, or cached online subtitles).
    pub async fn has_english_subtitles(
        video_path: &Path,
        rel_filename: &str,
        roots: &[PathBuf],
        cache_dir: &Path,
    ) -> bool {
        // 1. Check local sidecars
        let local_tracks = Self::list_tracks(video_path, rel_filename, roots);
        if local_tracks.iter().any(|t| t.lang == "en" && !t.is_forced) {
            return true;
        }

        // 2. Check if already cached from OpenSubtitles
        if let Ok(meta) = fs::metadata(video_path) {
            let size = meta.len();
            let path_str = video_path.to_string_lossy();
            let clean_path = path_str.strip_prefix(r"\\?\").unwrap_or(&path_str);
            let stamp = format!("{}:{}", clean_path, size);
            let mut hasher = Sha256::new();
            hasher.update(stamp.as_bytes());
            let short_hash = &hex::encode(hasher.finalize())[..16];
            let online_target = cache_dir
                .join("subtitles")
                .join("online")
                .join(format!("{}.vtt", short_hash));
            if online_target.is_file() {
                if let Ok(m) = online_target.metadata() {
                    if m.len() > 0 {
                        return true;
                    }
                }
            }
        }

        // 3. Check embedded tracks
        let embedded = Self::probe_embedded_subtitles(video_path).await;
        embedded.iter().any(|s| {
            !s.is_forced
                && (s.language == "eng"
                    || s.language == "en"
                    || s.title
                        .as_deref()
                        .unwrap_or("")
                        .to_lowercase()
                        .contains("english"))
        })
    }

    /// Proactively acquire online subtitles for a movie if it lacks English subtitles.
    /// Returns Ok(true) if a new subtitle was downloaded, Ok(false) if already present or not found.
    pub async fn ensure_subtitles_for_movie(
        video_path: &Path,
        rel_filename: &str,
        title: &str,
        roots: &[PathBuf],
        cache_dir: &Path,
    ) -> bool {
        if Self::has_english_subtitles(video_path, rel_filename, roots, cache_dir).await {
            return false;
        }

        info!(
            "Proactive subtitles: acquiring English subtitles for '{}' (rel: '{}')",
            title, rel_filename
        );
        let result = Self::fetch_online_subtitle(video_path, title, cache_dir).await;
        if result.is_some() {
            info!(
                "Proactive subtitles: successfully cached English subtitles for '{}'",
                title
            );
            true
        } else {
            debug!(
                "Proactive subtitles: no OpenSubtitles match for '{}'",
                title
            );
            false
        }
    }

    /// Compute canonical stamp (`{clean_path}:{size}:{mtime_ns}`) and 16-char hash
    /// for embedded subtitle cache files.
    pub fn embedded_stamp_and_hash(video_path: &Path) -> Result<(String, String), AppError> {
        let meta = fs::metadata(video_path)
            .map_err(|e| AppError::NotFound(format!("Video file metadata not found: {}", e)))?;
        let size = meta.len();
        let mtime = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_nanos())
            .unwrap_or(0);

        let stamp = {
            let path_str = video_path.to_string_lossy();
            let clean_path = path_str.strip_prefix(r"\\?\").unwrap_or(&path_str);
            format!("{}:{}:{}", clean_path, size, mtime)
        };
        let short_hash = Self::embedded_short_hash(&stamp);
        Ok((stamp, short_hash))
    }

    /// Compute 16-char hex cache prefix from an embedded cache key stamp.
    pub fn embedded_short_hash(key_stamp: &str) -> String {
        let mut hasher = Sha256::new();
        hasher.update(key_stamp.as_bytes());
        hex::encode(hasher.finalize())[..16].to_string()
    }

    /// Resolve path to cached WebVTT file for an embedded subtitle stream.
    pub fn embedded_vtt_cache_path(
        cache_dir: &Path,
        short_hash: &str,
        stream_idx: usize,
    ) -> PathBuf {
        cache_dir
            .join("subtitles")
            .join("embedded")
            .join(format!("{}_{}.vtt", short_hash, stream_idx))
    }

    fn resolve_mkvtoolnix_bins() -> Option<MkvToolBinaries> {
        MKV_TOOL_BINS
            .get_or_init(|| {
                let mkvmerge = Self::find_executable("mkvmerge")?;
                let mkvextract = Self::find_executable("mkvextract")?;
                info!(
                    "Detected MKVToolNix binaries: mkvmerge={}, mkvextract={}",
                    mkvmerge.display(),
                    mkvextract.display()
                );
                Some(MkvToolBinaries {
                    mkvmerge,
                    mkvextract,
                })
            })
            .clone()
    }

    fn find_executable(base_name: &str) -> Option<PathBuf> {
        #[cfg(windows)]
        let file_name = format!("{}.exe", base_name);
        #[cfg(not(windows))]
        let file_name = base_name.to_string();

        if let Some(path_var) = std::env::var_os("PATH") {
            for dir in std::env::split_paths(&path_var) {
                let cand = dir.join(&file_name);
                if cand.is_file() {
                    return Some(cand);
                }
            }
        }

        #[cfg(windows)]
        {
            for dir in [
                r"C:\Program Files\MKVToolNix",
                r"C:\Program Files (x86)\MKVToolNix",
            ] {
                let cand = Path::new(dir).join(&file_name);
                if cand.is_file() {
                    return Some(cand);
                }
            }
        }

        None
    }

    fn apply_background_priority(cmd: &mut tokio::process::Command) {
        #[cfg(windows)]
        {
            const BELOW_NORMAL_PRIORITY_CLASS: u32 = 0x0000_4000;
            cmd.creation_flags(BELOW_NORMAL_PRIORITY_CLASS);
        }
        #[cfg(not(windows))]
        let _ = cmd;
    }

    fn is_local_matroska(target_input: &str) -> bool {
        if target_input.starts_with("http://") || target_input.starts_with("https://") {
            return false;
        }
        Path::new(target_input)
            .extension()
            .and_then(|e| e.to_str())
            .map(|e| {
                let lower = e.to_ascii_lowercase();
                lower == "mkv" || lower == "webm"
            })
            .unwrap_or(false)
    }

    fn is_usable_vtt_file(path: &Path) -> bool {
        path.is_file() && path.metadata().map(|m| m.len() > 6).unwrap_or(false)
    }

    fn codec_matches_mkv(ffprobe_codec: &str, mkv_codec_id: &str) -> bool {
        let cid = mkv_codec_id.to_ascii_uppercase();
        match ffprobe_codec {
            "subrip" | "text" => cid.starts_with("S_TEXT/UTF8") || cid.starts_with("S_TEXT/ASCII"),
            "ass" => cid.starts_with("S_TEXT/ASS"),
            "ssa" => cid.starts_with("S_TEXT/SSA") || cid.starts_with("S_TEXT/ASS"),
            "webvtt" => cid.starts_with("S_TEXT/WEBVTT"),
            "mov_text" => cid.starts_with("S_TEXT/"),
            _ => false,
        }
    }

    fn raw_ext_for_codec(codec_name: &str) -> &'static str {
        match codec_name {
            "ass" => "ass",
            "ssa" => "ssa",
            "webvtt" => "vtt",
            _ => "srt",
        }
    }

    async fn probe_embedded_subtitles_with_ordinals(target: &str) -> Vec<FfprobeSubtitleMapping> {
        let output = match tokio::process::Command::new("ffprobe")
            .args([
                "-v",
                "quiet",
                "-print_format",
                "json",
                "-show_streams",
                target,
            ])
            .output()
            .await
        {
            Ok(out) if out.status.success() => out,
            _ => return Vec::new(),
        };

        let parsed: serde_json::Value = match serde_json::from_slice(&output.stdout) {
            Ok(v) => v,
            Err(_) => return Vec::new(),
        };

        let streams = match parsed.get("streams").and_then(|s| s.as_array()) {
            Some(s) => s,
            None => return Vec::new(),
        };

        let mut results = Vec::new();
        let mut subtitle_ordinal = 0usize;

        for s in streams {
            if s.get("codec_type").and_then(|c| c.as_str()) != Some("subtitle") {
                continue;
            }
            let current_ordinal = subtitle_ordinal;
            subtitle_ordinal += 1;

            let codec = s
                .get("codec_name")
                .and_then(|c| c.as_str())
                .unwrap_or("")
                .to_lowercase();
            if !SUPPORTED_EMBEDDED_CODECS.contains(&codec.as_str()) {
                continue;
            }
            let index = match s.get("index").and_then(|i| i.as_u64()) {
                Some(idx) => idx as usize,
                None => continue,
            };

            let tags = s.get("tags");
            let language = tags
                .and_then(|t| t.get("language"))
                .and_then(|l| l.as_str())
                .unwrap_or("und")
                .to_lowercase();
            let title = tags
                .and_then(|t| t.get("title"))
                .and_then(|t| t.as_str())
                .map(String::from);
            let forced_disposition = s
                .get("disposition")
                .and_then(|d| d.get("forced"))
                .and_then(|f| f.as_i64())
                == Some(1);
            let is_forced = forced_disposition
                || title
                    .as_deref()
                    .map(Self::is_forced_label)
                    .unwrap_or(false);

            results.push(FfprobeSubtitleMapping {
                stream: EmbeddedSubtitleStream {
                    index,
                    codec_name: codec,
                    language,
                    title,
                    is_forced,
                },
                subtitle_ordinal: current_ordinal,
            });
        }

        results
    }

    /// Probe container media streams via ffprobe for embedded subtitle tracks.
    pub async fn probe_embedded_subtitles(video_path: &Path) -> Vec<EmbeddedSubtitleStream> {
        Self::probe_embedded_subtitles_target(&video_path.to_string_lossy()).await
    }

    pub async fn probe_embedded_subtitles_target(target: &str) -> Vec<EmbeddedSubtitleStream> {
        Self::probe_embedded_subtitles_with_ordinals(target)
            .await
            .into_iter()
            .map(|m| m.stream)
            .collect()
    }

    async fn read_mkv_subtitle_track_ids(
        mkvmerge_bin: &Path,
        target_input: &str,
        mappings: &[FfprobeSubtitleMapping],
    ) -> Result<HashMap<usize, u64>, String> {
        let mut cmd = tokio::process::Command::new(mkvmerge_bin);
        cmd.args(["-J", target_input]).kill_on_drop(true);
        let output = tokio::time::timeout(Duration::from_secs(20), cmd.output())
            .await
            .map_err(|_| "mkvmerge -J timed out".to_string())?
            .map_err(|e| format!("Failed to spawn mkvmerge: {}", e))?;

        if !output.status.success() {
            return Err(format!("mkvmerge -J exited with {}", output.status));
        }

        let json: serde_json::Value = serde_json::from_slice(&output.stdout)
            .map_err(|e| format!("Invalid mkvmerge JSON: {}", e))?;
        let mkv_sub_tracks: Vec<&serde_json::Value> = json
            .get("tracks")
            .and_then(|t| t.as_array())
            .ok_or_else(|| "mkvmerge JSON missing tracks array".to_string())?
            .iter()
            .filter(|t| t.get("type").and_then(|ty| ty.as_str()) == Some("subtitles"))
            .collect();

        let mut id_map = HashMap::new();
        for mapping in mappings {
            let mkv_track = mkv_sub_tracks
                .get(mapping.subtitle_ordinal)
                .ok_or_else(|| {
                    format!(
                        "mkvmerge subtitle track ordinal {} missing (total {})",
                        mapping.subtitle_ordinal,
                        mkv_sub_tracks.len()
                    )
                })?;

            let mkv_id = mkv_track
                .get("id")
                .and_then(|id| id.as_u64())
                .ok_or_else(|| "mkvmerge track missing numeric id".to_string())?;
            let codec_id = mkv_track
                .get("properties")
                .and_then(|p| p.get("codec_id"))
                .and_then(|c| c.as_str())
                .unwrap_or("");
            if !Self::codec_matches_mkv(&mapping.stream.codec_name, codec_id) {
                return Err(format!(
                    "MKV codec mismatch for stream {}: ffprobe={}, mkv={}",
                    mapping.stream.index, mapping.stream.codec_name, codec_id
                ));
            }
            id_map.insert(mapping.stream.index, mkv_id);
        }

        Ok(id_map)
    }

    async fn convert_raw_subtitle_to_vtt(
        raw_path: &Path,
        codec_name: &str,
        final_vtt_path: &Path,
        part_vtt_path: &Path,
    ) -> Result<(), String> {
        let vtt_text = match codec_name {
            "ass" | "ssa" => {
                let mut cmd = tokio::process::Command::new("ffmpeg");
                cmd.args([
                    "-y",
                    "-v",
                    "error",
                    "-i",
                    raw_path.to_str().unwrap_or(""),
                    "-c:s",
                    "webvtt",
                    "-f",
                    "webvtt",
                    part_vtt_path.to_str().unwrap_or(""),
                ]);
                let status = cmd
                    .status()
                    .await
                    .map_err(|e| format!("FFmpeg ASS->VTT failed: {}", e))?;
                if !status.success() {
                    return Err(format!("FFmpeg ASS->VTT exited with {}", status));
                }
                let bytes = tokio::fs::read(part_vtt_path)
                    .await
                    .map_err(|e| format!("Failed reading converted VTT: {}", e))?;
                let raw_text = String::from_utf8_lossy(&bytes);
                Self::clean_vtt_header(&raw_text)
            }
            "webvtt" => {
                let bytes = tokio::fs::read(raw_path)
                    .await
                    .map_err(|e| format!("Failed reading extracted VTT: {}", e))?;
                let raw_text = String::from_utf8_lossy(&bytes);
                Self::clean_vtt_header(&raw_text)
            }
            _ => {
                let bytes = tokio::fs::read(raw_path)
                    .await
                    .map_err(|e| format!("Failed reading extracted SRT: {}", e))?;
                let raw_text = String::from_utf8_lossy(&bytes);
                Self::srt_to_vtt(&raw_text, 0.0)
            }
        };

        if vtt_text.trim().is_empty() {
            return Err("Converted subtitle content is empty".to_string());
        }

        tokio::fs::write(part_vtt_path, vtt_text)
            .await
            .map_err(|e| format!("Failed writing VTT temp file: {}", e))?;
        tokio::fs::rename(part_vtt_path, final_vtt_path)
            .await
            .map_err(|e| format!("Failed finalizing VTT cache file: {}", e))?;
        Ok(())
    }

    async fn run_mkvextract_batch(
        bins: &MkvToolBinaries,
        target_input: &str,
        short_hash: &str,
        cache_dir: &Path,
        embed_cache_dir: &Path,
        pending: &[FfprobeSubtitleMapping],
        all_mappings: &[FfprobeSubtitleMapping],
    ) -> Result<usize, String> {
        let track_ids =
            Self::read_mkv_subtitle_track_ids(&bins.mkvmerge, target_input, all_mappings).await?;

        let mut args: Vec<String> = vec!["tracks".to_string(), target_input.to_string()];
        let mut temp_entries: Vec<(usize, String, PathBuf, PathBuf, PathBuf)> = Vec::new();

        for m in pending {
            let tid = track_ids
                .get(&m.stream.index)
                .copied()
                .ok_or_else(|| format!("Missing MKV track id for stream {}", m.stream.index))?;
            let ext = Self::raw_ext_for_codec(&m.stream.codec_name);
            let raw_temp = embed_cache_dir.join(format!(
                "{}_{}.raw.{}.part",
                short_hash, m.stream.index, ext
            ));
            let part_vtt =
                embed_cache_dir.join(format!("{}_{}.part.vtt", short_hash, m.stream.index));
            let final_vtt = Self::embedded_vtt_cache_path(cache_dir, short_hash, m.stream.index);
            args.push(format!("{}:{}", tid, raw_temp.to_string_lossy()));
            temp_entries.push((
                m.stream.index,
                m.stream.codec_name.clone(),
                raw_temp,
                part_vtt,
                final_vtt,
            ));
        }

        let mut cmd = tokio::process::Command::new(&bins.mkvextract);
        cmd.args(&args).kill_on_drop(false);
        Self::apply_background_priority(&mut cmd);

        info!(
            "Starting single-pass mkvextract batch ({} tracks) for {}",
            temp_entries.len(),
            short_hash
        );

        let output = cmd
            .output()
            .await
            .map_err(|e| format!("Failed to run mkvextract: {}", e))?;

        let mut written = 0usize;
        if output.status.success() {
            for (_, codec, raw_temp, part_vtt, final_vtt) in &temp_entries {
                if raw_temp.is_file() {
                    if let Err(err) =
                        Self::convert_raw_subtitle_to_vtt(raw_temp, codec, final_vtt, part_vtt)
                            .await
                    {
                        warn!("Subtitle conversion failed for {:?}: {}", raw_temp, err);
                    } else {
                        written += 1;
                    }
                }
            }
        }

        for (_, _, raw_temp, part_vtt, _) in &temp_entries {
            let _ = tokio::fs::remove_file(raw_temp).await;
            let _ = tokio::fs::remove_file(part_vtt).await;
        }

        if !output.status.success() {
            let stderr = String::from_utf8_lossy(&output.stderr);
            return Err(format!(
                "mkvextract exited with {}: {}",
                output.status,
                stderr.trim()
            ));
        }

        info!(
            "Completed single-pass mkvextract batch for {} ({}/{} tracks cached)",
            short_hash,
            written,
            temp_entries.len()
        );
        Ok(written)
    }

    async fn run_ffmpeg_single_pass(
        target_input: &str,
        short_hash: &str,
        cache_dir: &Path,
        embed_cache_dir: &Path,
        stream_indices: &[usize],
    ) -> Result<usize, String> {
        let mut args: Vec<String> = vec![
            "-y".to_string(),
            "-v".to_string(),
            "error".to_string(),
            "-vn".to_string(),
            "-an".to_string(),
            "-dn".to_string(),
            "-i".to_string(),
            target_input.to_string(),
        ];

        let mut outputs: Vec<(usize, PathBuf, PathBuf)> = Vec::with_capacity(stream_indices.len());
        for &idx in stream_indices {
            let part_vtt = embed_cache_dir.join(format!("{}_{}.part.vtt", short_hash, idx));
            let final_vtt = Self::embedded_vtt_cache_path(cache_dir, short_hash, idx);
            args.push("-map".to_string());
            args.push(format!("0:{}", idx));
            args.push("-c:s".to_string());
            args.push("webvtt".to_string());
            args.push("-f".to_string());
            args.push("webvtt".to_string());
            args.push(part_vtt.to_string_lossy().to_string());
            outputs.push((idx, part_vtt, final_vtt));
        }

        let mut cmd = tokio::process::Command::new("ffmpeg");
        cmd.args(&args).kill_on_drop(false);
        Self::apply_background_priority(&mut cmd);

        info!(
            "Starting single-pass FFmpeg subtitle extraction ({} tracks) for {}",
            outputs.len(),
            short_hash
        );

        let output = cmd
            .output()
            .await
            .map_err(|e| format!("Failed to spawn ffmpeg: {}", e))?;

        let mut written = 0usize;
        if output.status.success() {
            for (_, part_vtt, final_vtt) in &outputs {
                if part_vtt.is_file() {
                    if let Ok(bytes) = tokio::fs::read(part_vtt).await {
                        let cleaned = Self::clean_vtt_header(&String::from_utf8_lossy(&bytes));
                        if !cleaned.trim().is_empty()
                            && tokio::fs::write(part_vtt, cleaned).await.is_ok()
                            && tokio::fs::rename(part_vtt, final_vtt).await.is_ok()
                        {
                            written += 1;
                        }
                    }
                }
            }
        }

        for (_, part_vtt, _) in &outputs {
            let _ = tokio::fs::remove_file(part_vtt).await;
        }

        if !output.status.success() {
            let stderr = String::from_utf8_lossy(&output.stderr);
            return Err(format!(
                "ffmpeg subtitle batch exited with {}: {}",
                output.status,
                stderr.trim()
            ));
        }

        Ok(written)
    }

    async fn execute_batch_extraction(
        target_input: &str,
        short_hash: &str,
        requested_stream: Option<usize>,
        cache_dir: &Path,
        mode: EmbeddedExtractMode,
    ) -> Result<(), String> {
        let embed_cache_dir = cache_dir.join("subtitles").join("embedded");
        tokio::fs::create_dir_all(&embed_cache_dir)
            .await
            .map_err(|e| format!("Failed creating subtitle cache dir: {}", e))?;

        let mappings = Self::probe_embedded_subtitles_with_ordinals(target_input).await;
        let pending: Vec<FfprobeSubtitleMapping> = mappings
            .iter()
            .filter(|m| {
                let p = Self::embedded_vtt_cache_path(cache_dir, short_hash, m.stream.index);
                !Self::is_usable_vtt_file(&p)
            })
            .cloned()
            .collect();

        if pending.is_empty() {
            if let Some(req_idx) = requested_stream {
                let req_path = Self::embedded_vtt_cache_path(cache_dir, short_hash, req_idx);
                if Self::is_usable_vtt_file(&req_path) {
                    return Ok(());
                }
            } else {
                return Ok(());
            }
        }

        // 1. Prefer MKVToolNix single-pass demux on local .mkv/.webm containers
        let can_use_mkvextract = match mode {
            EmbeddedExtractMode::ForceFfmpeg => false,
            EmbeddedExtractMode::ForceMkvExtract | EmbeddedExtractMode::Auto => {
                Self::is_local_matroska(target_input) && Self::resolve_mkvtoolnix_bins().is_some()
            }
        };

        if can_use_mkvextract && !pending.is_empty() {
            if let Some(bins) = Self::resolve_mkvtoolnix_bins() {
                match Self::run_mkvextract_batch(
                    &bins,
                    target_input,
                    short_hash,
                    cache_dir,
                    &embed_cache_dir,
                    &pending,
                    &mappings,
                )
                .await
                {
                    Ok(n) if n > 0 => {
                        if let Some(req_idx) = requested_stream {
                            let req_path =
                                Self::embedded_vtt_cache_path(cache_dir, short_hash, req_idx);
                            if Self::is_usable_vtt_file(&req_path) {
                                return Ok(());
                            }
                        } else {
                            return Ok(());
                        }
                    }
                    Ok(_) => {
                        warn!(
                            "mkvextract produced 0 tracks for {}; falling back to single-pass ffmpeg",
                            short_hash
                        );
                    }
                    Err(err) => {
                        if mode == EmbeddedExtractMode::ForceMkvExtract {
                            return Err(err);
                        }
                        warn!(
                            "mkvextract batch failed for {} ({}); falling back to ffmpeg",
                            short_hash, err
                        );
                    }
                }
            }
        } else if mode == EmbeddedExtractMode::ForceMkvExtract {
            return Err("MKVToolNix not available or non-Matroska input".to_string());
        }

        // 2. Fallback: Single-pass FFmpeg for all pending supported tracks
        let stream_indices: Vec<usize> = if !pending.is_empty() {
            pending.iter().map(|m| m.stream.index).collect()
        } else if let Some(req_idx) = requested_stream {
            vec![req_idx]
        } else {
            return Ok(());
        };

        match Self::run_ffmpeg_single_pass(
            target_input,
            short_hash,
            cache_dir,
            &embed_cache_dir,
            &stream_indices,
        )
        .await
        {
            Ok(_) => Ok(()),
            Err(batch_err) => {
                if let Some(req_idx) = requested_stream {
                    if stream_indices.len() > 1 {
                        warn!(
                            "Multi-stream ffmpeg fallback for {} ({}); retrying single stream {}",
                            short_hash, batch_err, req_idx
                        );
                        Self::run_ffmpeg_single_pass(
                            target_input,
                            short_hash,
                            cache_dir,
                            &embed_cache_dir,
                            &[req_idx],
                        )
                        .await
                        .map(|_| ())
                    } else {
                        Err(batch_err)
                    }
                } else {
                    Err(batch_err)
                }
            }
        }
    }

    fn ensure_batch_job_started(
        target_input: &str,
        key_stamp: &str,
        requested_stream: Option<usize>,
        cache_dir: &Path,
        mode: EmbeddedExtractMode,
    ) -> watch::Receiver<BatchExtractState> {
        let short_hash = Self::embedded_short_hash(key_stamp);
        let job_key = format!("{}::{}", cache_dir.to_string_lossy(), key_stamp);
        let registry = EMBEDDED_BATCH_JOBS.get_or_init(|| Mutex::new(HashMap::new()));

        let mut guard = registry.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(existing_tx) = guard.get(&job_key) {
            let rx = existing_tx.subscribe();
            if *rx.borrow() == BatchExtractState::Running {
                return rx;
            }
        }

        let (tx, rx) = watch::channel(BatchExtractState::Running);
        guard.insert(job_key.clone(), tx.clone());
        drop(guard);

        let target_owned = target_input.to_string();
        let cache_owned = cache_dir.to_path_buf();
        tokio::spawn(async move {
            let result = Self::execute_batch_extraction(
                &target_owned,
                &short_hash,
                requested_stream,
                &cache_owned,
                mode,
            )
            .await;

            let final_state = match result {
                Ok(()) => BatchExtractState::Done,
                Err(msg) => BatchExtractState::Failed(msg),
            };
            let _ = tx.send(final_state);

            if let Some(reg) = EMBEDDED_BATCH_JOBS.get() {
                if let Ok(mut map) = reg.lock() {
                    if let Some(cur) = map.get(&job_key) {
                        if cur.same_channel(&tx) {
                            map.remove(&job_key);
                        }
                    }
                }
            }
        });

        rx
    }

    /// Trigger non-blocking background batch extraction for a local video file if
    /// any supported embedded subtitle track is missing from cache.
    pub fn trigger_embedded_batch_extraction(video_path: &Path, cache_dir: &Path) {
        let Ok((stamp, _)) = Self::embedded_stamp_and_hash(video_path) else {
            return;
        };
        let target = video_path.to_string_lossy().to_string();
        let _ = Self::ensure_batch_job_started(
            &target,
            &stamp,
            None,
            cache_dir,
            EmbeddedExtractMode::Auto,
        );
    }

    /// Sequentially warm embedded subtitle caches for a list of local media paths
    /// without starving interactive requests or flooding HDD I/O.
    pub fn spawn_embedded_warmup_queue(paths: Vec<PathBuf>, cache_dir: PathBuf) {
        if paths.is_empty() {
            return;
        }
        tokio::spawn(async move {
            let sem = WARMUP_SEMAPHORE.get_or_init(|| Semaphore::new(1));
            let Ok(_permit) = sem.acquire().await else {
                return;
            };
            for video_path in paths {
                let Ok((stamp, short_hash)) = Self::embedded_stamp_and_hash(&video_path) else {
                    continue;
                };
                let embedded = Self::probe_embedded_subtitles(&video_path).await;
                if embedded.is_empty() {
                    continue;
                }
                let all_cached = embedded.iter().all(|s| {
                    let p = Self::embedded_vtt_cache_path(&cache_dir, &short_hash, s.index);
                    Self::is_usable_vtt_file(&p)
                });
                if all_cached {
                    continue;
                }
                let mut rx = Self::ensure_batch_job_started(
                    &video_path.to_string_lossy(),
                    &stamp,
                    None,
                    &cache_dir,
                    EmbeddedExtractMode::Auto,
                );
                while *rx.borrow() == BatchExtractState::Running {
                    if rx.changed().await.is_err() {
                        break;
                    }
                }
                tokio::time::sleep(Duration::from_millis(250)).await;
            }
        });
    }

    /// Extract embedded subtitle track from container using bounded wait for HTTP handlers.
    pub async fn extract_embedded_subtitle_with_wait(
        video_path: &Path,
        stream_idx: usize,
        cache_dir: &Path,
        wait_budget: Option<Duration>,
    ) -> Result<EmbeddedExtractStatus, AppError> {
        let (stamp, _) = Self::embedded_stamp_and_hash(video_path)?;
        Self::extract_embedded_subtitle_target_with_wait(
            &video_path.to_string_lossy(),
            &stamp,
            stream_idx,
            cache_dir,
            wait_budget,
            EmbeddedExtractMode::Auto,
        )
        .await
    }

    /// Extract embedded subtitle track from a local path or presigned URL with bounded wait.
    pub async fn extract_embedded_subtitle_target_with_wait(
        target_input: &str,
        key_stamp: &str,
        stream_idx: usize,
        cache_dir: &Path,
        wait_budget: Option<Duration>,
        mode: EmbeddedExtractMode,
    ) -> Result<EmbeddedExtractStatus, AppError> {
        let short_hash = Self::embedded_short_hash(key_stamp);
        let embed_cache_dir = cache_dir.join("subtitles").join("embedded");
        tokio::fs::create_dir_all(&embed_cache_dir)
            .await
            .map_err(|e| {
                AppError::Internal(format!("Failed creating subtitle cache dir: {}", e))
            })?;

        let target = Self::embedded_vtt_cache_path(cache_dir, &short_hash, stream_idx);
        if Self::is_usable_vtt_file(&target) {
            return Ok(EmbeddedExtractStatus::Ready(target));
        }

        let mut rx = Self::ensure_batch_job_started(
            target_input,
            key_stamp,
            Some(stream_idx),
            cache_dir,
            mode,
        );

        let wait_fut = async {
            loop {
                if Self::is_usable_vtt_file(&target) {
                    return Ok(EmbeddedExtractStatus::Ready(target.clone()));
                }
                let state = rx.borrow().clone();
                match state {
                    BatchExtractState::Running => {
                        if rx.changed().await.is_err() {
                            return Err(AppError::Internal(
                                "Embedded subtitle worker terminated unexpectedly".to_string(),
                            ));
                        }
                    }
                    BatchExtractState::Done => {
                        if Self::is_usable_vtt_file(&target) {
                            return Ok(EmbeddedExtractStatus::Ready(target.clone()));
                        }
                        return Err(AppError::NotFound(format!(
                            "Embedded subtitle stream {} not present in container",
                            stream_idx
                        )));
                    }
                    BatchExtractState::Failed(msg) => {
                        if Self::is_usable_vtt_file(&target) {
                            return Ok(EmbeddedExtractStatus::Ready(target.clone()));
                        }
                        return Err(AppError::Internal(format!(
                            "Embedded subtitle extraction failed: {}",
                            msg
                        )));
                    }
                }
            }
        };

        match wait_budget {
            Some(budget) => match tokio::time::timeout(budget, wait_fut).await {
                Ok(res) => res,
                Err(_) => Ok(EmbeddedExtractStatus::InProgress),
            },
            None => wait_fut.await,
        }
    }

    /// Extract embedded subtitle track from container into WebVTT cache (blocking until done).
    pub async fn extract_embedded_subtitle(
        video_path: &Path,
        stream_idx: usize,
        cache_dir: &Path,
    ) -> Result<PathBuf, AppError> {
        match Self::extract_embedded_subtitle_with_wait(video_path, stream_idx, cache_dir, None)
            .await?
        {
            EmbeddedExtractStatus::Ready(path) => Ok(path),
            EmbeddedExtractStatus::InProgress => Err(AppError::Internal(
                "Unexpected in-progress state without timeout".to_string(),
            )),
        }
    }

    /// Extract embedded subtitle track from a local path or presigned URL into WebVTT cache.
    pub async fn extract_embedded_subtitle_target(
        target_input: &str,
        key_stamp: &str,
        stream_idx: usize,
        cache_dir: &Path,
    ) -> Result<PathBuf, AppError> {
        match Self::extract_embedded_subtitle_target_with_wait(
            target_input,
            key_stamp,
            stream_idx,
            cache_dir,
            None,
            EmbeddedExtractMode::Auto,
        )
        .await?
        {
            EmbeddedExtractStatus::Ready(path) => Ok(path),
            EmbeddedExtractStatus::InProgress => Err(AppError::Internal(
                "Unexpected in-progress state without timeout".to_string(),
            )),
        }
    }

    /// List all subtitle tracks asynchronously: local sidecars, embedded container tracks,
    /// and online OpenSubtitles fallback.
    pub async fn list_tracks_async(
        video_path: &Path,
        rel_filename: &str,
        roots: &[PathBuf],
        cache_dir: &Path,
        movie_title: Option<&str>,
    ) -> Vec<SubtitleTrack> {
        let mut results = Vec::new();
        let mut found_english = false;

        // 1. Local directory sidecars
        let local_tracks = Self::list_tracks(video_path, rel_filename, roots);
        for track in local_tracks {
            if track.lang == "en" && !track.is_forced {
                found_english = true;
            }
            results.push(track);
        }

        // 2. Embedded subtitle tracks
        let embedded = Self::probe_embedded_subtitles(video_path).await;
        if !embedded.is_empty() {
            if let Ok((_, short_hash)) = Self::embedded_stamp_and_hash(video_path) {
                let any_missing = embedded.iter().any(|s| {
                    let cached = Self::embedded_vtt_cache_path(cache_dir, &short_hash, s.index);
                    !Self::is_usable_vtt_file(&cached)
                });
                if any_missing {
                    Self::trigger_embedded_batch_extraction(video_path, cache_dir);
                }
            }
        }
        let lang_map = [
            ("eng", "English"),
            ("en", "English"),
            ("hin", "Hindi"),
            ("hi", "Hindi"),
            ("spa", "Spanish"),
            ("es", "Spanish"),
            ("fre", "French"),
            ("fra", "French"),
            ("fr", "French"),
            ("ger", "German"),
            ("deu", "German"),
            ("de", "German"),
            ("ita", "Italian"),
            ("it", "Italian"),
            ("jpn", "Japanese"),
            ("ja", "Japanese"),
            ("kor", "Korean"),
            ("ko", "Korean"),
            ("chi", "Chinese"),
            ("zho", "Chinese"),
            ("zh", "Chinese"),
            ("rus", "Russian"),
            ("ru", "Russian"),
            ("ind", "Indonesian"),
            ("id", "Indonesian"),
            ("por", "Portuguese"),
            ("pt", "Portuguese"),
        ];

        for stream in embedded {
            let is_eng = stream.language == "eng"
                || stream.language == "en"
                || stream
                    .title
                    .as_deref()
                    .unwrap_or("")
                    .to_lowercase()
                    .contains("english");

            if is_eng && !stream.is_forced {
                found_english = true;
            }

            let lang_code = if is_eng {
                "en".to_string()
            } else if stream.language != "und" {
                stream.language.clone()
            } else {
                "und".to_string()
            };

            let lang_label = lang_map
                .iter()
                .find(|(k, _)| *k == stream.language.as_str())
                .map(|(_, v)| *v)
                .unwrap_or_else(|| {
                    if stream.language != "und" {
                        &stream.language
                    } else {
                        "Subtitles"
                    }
                });

            let title_has_forced = stream
                .title
                .as_deref()
                .map(|t| t.to_lowercase().contains("forced"))
                .unwrap_or(false);
            let forced_suffix = if stream.is_forced && !title_has_forced {
                " - Forced"
            } else {
                ""
            };
            let full_label = match &stream.title {
                Some(t) if !t.is_empty() && !t.eq_ignore_ascii_case(lang_label) => {
                    format!("{} - {}{} (Embedded)", lang_label, t, forced_suffix)
                }
                _ => format!("{}{} (Embedded)", lang_label, forced_suffix),
            };

            results.push(SubtitleTrack {
                id: format!("embed:{}", stream.index),
                name: format!("embedded_{}.vtt", stream.index),
                src: format!("/subtitles/embedded/{}/{}.vtt", rel_filename, stream.index),
                lang: lang_code,
                label: full_label,
                default: false,
                is_forced: stream.is_forced,
            });
        }

        // 3. Online OpenSubtitles fallback if no English subtitle found
        if !found_english {
            let title = movie_title.unwrap_or("");
            if let Some(_target) = Self::fetch_online_subtitle(video_path, title, cache_dir).await {
                results.push(SubtitleTrack {
                    id: "online:en".to_string(),
                    name: "online_en.vtt".to_string(),
                    src: format!("/subtitles/online/{}.vtt", rel_filename),
                    lang: "en".to_string(),
                    label: "English (OpenSubtitles)".to_string(),
                    default: false,
                    is_forced: false,
                });
            }
        }

        Self::mark_default_track(&mut results);

        results
    }
}
