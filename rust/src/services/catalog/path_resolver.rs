use crate::error::AppError;
use crate::services::hls_service::HlsService;
use crate::services::preview_service::PreviewService;
use crate::services::probe_service::{
    cached_probe, cached_probe_keyed, cached_source_video_duration,
    cached_source_video_duration_keyed, ProbeResult, ProbeService,
};
use crate::services::s3_media::{S3MediaObject, S3MediaService};
use std::path::{Component, Path, PathBuf};

#[derive(Debug, Clone)]
pub enum ResolvedMedia {
    Local(PathBuf),
    S3(S3MediaObject),
}

impl ResolvedMedia {
    /// Resolve a requested media filename via S3 (when configured) or local media roots.
    pub async fn resolve(filename: &str, roots: &[PathBuf]) -> Result<Self, AppError> {
        if let Some(s3) = S3MediaService::global().await {
            let obj = s3.resolve_object(filename).await?;
            return Ok(Self::S3(obj));
        }
        PathResolver::resolve_media_path(filename, roots).map(Self::Local)
    }

    /// Return the relative catalog key (`filename`) for database queries and job enqueueing.
    pub fn rel_path(&self, roots: &[PathBuf]) -> String {
        match self {
            Self::Local(p) => crate::scanner::ScannerEngine::compute_relative_path(p, roots),
            Self::S3(o) => o.rel_path.clone(),
        }
    }

    pub fn file_name(&self) -> String {
        match self {
            Self::Local(p) => p
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_default(),
            Self::S3(o) => Path::new(&o.rel_path)
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_default(),
        }
    }

    pub fn extension(&self) -> String {
        match self {
            Self::Local(p) => p
                .extension()
                .and_then(|e| e.to_str())
                .unwrap_or("")
                .to_ascii_lowercase(),
            Self::S3(o) => Path::new(&o.rel_path)
                .extension()
                .and_then(|e| e.to_str())
                .unwrap_or("")
                .to_ascii_lowercase(),
        }
    }

    pub fn is_video_extension(&self) -> bool {
        matches!(
            self.extension().as_str(),
            "mp4" | "mkv" | "webm" | "mov" | "avi" | "m4v"
        )
    }

    pub fn size(&self) -> u64 {
        match self {
            Self::Local(p) => std::fs::metadata(p).map(|m| m.len()).unwrap_or(0),
            Self::S3(o) => o.size,
        }
    }

    pub fn mtime_ns(&self) -> u128 {
        match self {
            Self::Local(p) => std::fs::metadata(p)
                .ok()
                .and_then(|m| m.modified().ok())
                .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                .map(|d| d.as_nanos())
                .unwrap_or(0),
            Self::S3(o) => o.mtime_ns,
        }
    }

    /// Return the input argument suitable for `ffmpeg` / `ffprobe` (local path or S3 presigned URL).
    pub async fn probe_target(&self) -> Result<String, AppError> {
        match self {
            Self::Local(p) => Ok(p.to_string_lossy().to_string()),
            Self::S3(o) => {
                let s3 = S3MediaService::global().await.ok_or_else(|| {
                    AppError::Internal("S3 media service unavailable".to_string())
                })?;
                s3.presign_get(&o.key, 6 * 3600).await
            }
        }
    }

    pub fn hls_dir(&self, roots: &[PathBuf], cache_dir: &Path) -> PathBuf {
        match self {
            Self::Local(p) => HlsService::find_hls_dir(p, roots, cache_dir),
            Self::S3(o) => {
                HlsService::find_hls_dir_for_s3(&o.rel_path, o.size, o.mtime_ns, cache_dir)
            }
        }
    }

    pub fn hls_quality_dir(
        &self,
        roots: &[PathBuf],
        cache_dir: &Path,
        quality: Option<&str>,
    ) -> PathBuf {
        match self {
            Self::Local(p) => HlsService::find_hls_quality_dir(p, roots, cache_dir, quality),
            Self::S3(o) => HlsService::find_hls_quality_dir_for_s3(
                &o.rel_path,
                o.size,
                o.mtime_ns,
                cache_dir,
                quality,
            ),
        }
    }

    pub fn transcode_cache_path(&self, mode: &str, cache_dir: &Path) -> PathBuf {
        match self {
            Self::Local(p) => HlsService::get_transcode_cache_path(p, mode, cache_dir),
            Self::S3(o) => HlsService::get_transcode_cache_path_for_s3(
                &o.rel_path,
                o.size,
                o.mtime_ns,
                mode,
                cache_dir,
            ),
        }
    }

    pub fn preview_dir(&self, roots: &[PathBuf], cache_dir: &Path) -> PathBuf {
        match self {
            Self::Local(p) => PreviewService::get_preview_dir(p, cache_dir, roots),
            Self::S3(o) => {
                PreviewService::get_preview_dir_for_s3(&o.rel_path, o.size, o.mtime_ns, cache_dir)
            }
        }
    }

    pub async fn cached_probe(&self) -> Result<ProbeResult, AppError> {
        match self {
            Self::Local(p) => Ok(cached_probe(p).await),
            Self::S3(o) => {
                let target = self.probe_target().await?;
                Ok(cached_probe_keyed(
                    (format!("s3:{}", o.rel_path), o.size, o.mtime_ns as i128),
                    &target,
                )
                .await)
            }
        }
    }

    pub async fn cached_source_video_duration(&self) -> Result<f64, AppError> {
        match self {
            Self::Local(p) => Ok(cached_source_video_duration(p).await),
            Self::S3(o) => {
                let target = self.probe_target().await?;
                Ok(cached_source_video_duration_keyed(
                    (format!("s3:{}", o.rel_path), o.size, o.mtime_ns as i128),
                    &target,
                )
                .await)
            }
        }
    }

    pub async fn probe_uncached(&self) -> Result<ProbeResult, AppError> {
        match self {
            Self::Local(p) => Ok(ProbeService::probe(p).await),
            Self::S3(_) => {
                let target = self.probe_target().await?;
                Ok(ProbeService::probe_target(&target).await)
            }
        }
    }

    pub async fn source_video_duration_uncached(&self) -> Result<f64, AppError> {
        match self {
            Self::Local(p) => Ok(ProbeService::source_video_duration(p).await),
            Self::S3(_) => {
                let target = self.probe_target().await?;
                Ok(ProbeService::source_video_duration_target(&target).await)
            }
        }
    }
}

pub struct PathResolver;

impl PathResolver {
    /// Resolve a sanitized relative video path across configured media roots.
    pub fn resolve_media_path(filename: &str, roots: &[PathBuf]) -> Result<PathBuf, AppError> {
        if filename.contains('\0') {
            return Err(AppError::NotFound("Invalid filename".to_string()));
        }

        let clean = filename.trim_start_matches(['/', '\\']);
        if clean.is_empty() {
            return Err(AppError::BadRequest("Filename cannot be empty".to_string()));
        }

        let rel_path = Path::new(clean);

        // Disallow any traversal or absolute components
        for comp in rel_path.components() {
            match comp {
                Component::ParentDir | Component::Prefix(_) | Component::RootDir => {
                    return Err(AppError::Forbidden(
                        "Directory traversal or absolute path denied".to_string(),
                    ));
                }
                _ => {}
            }
        }

        // 1. Try direct candidate paths across media roots
        for root in roots {
            let candidate = root.join(rel_path);
            if candidate.is_file() {
                if let (Ok(canon_cand), Ok(canon_root)) =
                    (candidate.canonicalize(), root.canonicalize())
                {
                    if canon_cand.starts_with(&canon_root) {
                        return Ok(canon_cand);
                    }
                }
            }
        }

        // 2. Fallback: Search media roots recursively if referenced by filename
        if let Some(target_os_name) = rel_path.file_name() {
            if let Some(target_name) = target_os_name.to_str() {
                for root in roots {
                    if let Ok(canon_root) = root.canonicalize() {
                        if let Some(found) = Self::find_in_dir(&canon_root, target_name, 0) {
                            return Ok(found);
                        }
                    }
                }
            }
        }

        Err(AppError::NotFound(format!(
            "Media file '{}' not found",
            filename
        )))
    }

    fn find_in_dir(dir: &Path, target: &str, depth: usize) -> Option<PathBuf> {
        if depth > 4 {
            return None;
        }
        if let Ok(entries) = std::fs::read_dir(dir) {
            let mut subdirs = Vec::new();
            for entry in entries.flatten() {
                if let Ok(ft) = entry.file_type() {
                    if ft.is_file() {
                        if entry.file_name() == target {
                            if let Ok(canon) = entry.path().canonicalize() {
                                return Some(canon);
                            }
                        }
                    } else if ft.is_dir() {
                        let name = entry.file_name();
                        let s = name.to_string_lossy();
                        if !s.starts_with('.') && s != "node_modules" {
                            subdirs.push(entry.path());
                        }
                    }
                }
            }
            for sub in subdirs {
                if let Some(found) = Self::find_in_dir(&sub, target, depth + 1) {
                    return Some(found);
                }
            }
        }
        None
    }
}
