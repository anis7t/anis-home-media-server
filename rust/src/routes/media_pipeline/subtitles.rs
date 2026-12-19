use crate::error::AppError;
use crate::models::subtitle::{SubtitleListResponse, SubtitleUploadResponse};
use crate::services::path_resolver::{PathResolver, ResolvedMedia};
use crate::services::s3_media::S3MediaService;
use crate::services::subtitle_service::{
    EmbeddedExtractMode, EmbeddedExtractStatus, SubtitleService,
};
use axum::{
    body::Body,
    extract::{Multipart, Path, Query, State},
    http::{header, HeaderMap, Method, Response, StatusCode},
    Json,
};
use serde::Deserialize;
use sqlx::PgPool;
use std::path::{Path as StdPath, PathBuf};
use std::sync::Arc;
use std::time::Duration;

const EMBEDDED_SYNC_WAIT: Duration = Duration::from_secs(2);

#[derive(Clone)]
pub struct SubtitleState {
    pub roots: Arc<Vec<PathBuf>>,
    pub cache_dir: Arc<PathBuf>,
    pub pool: PgPool,
}

#[derive(Debug, Deserialize, Default)]
pub struct SubtitleQuery {
    pub offset: Option<f64>,
}

fn make_vtt_response(vtt_text: String, method: Method) -> Response<Body> {
    let mut res = if method == Method::HEAD {
        Response::new(Body::empty())
    } else {
        Response::new(Body::from(vtt_text))
    };

    *res.status_mut() = StatusCode::OK;
    let h = res.headers_mut();
    h.insert(
        header::CONTENT_TYPE,
        "text/vtt; charset=utf-8".parse().unwrap(),
    );
    h.insert(
        header::CACHE_CONTROL,
        "private, max-age=3600".parse().unwrap(),
    );
    h.insert("access-control-allow-origin", "*".parse().unwrap());
    h.insert(
        "access-control-allow-methods",
        "GET, HEAD, OPTIONS".parse().unwrap(),
    );
    h.insert(
        "access-control-allow-headers",
        "Range, Origin, Accept, Content-Type".parse().unwrap(),
    );
    h.insert(
        "cross-origin-resource-policy",
        "cross-origin".parse().unwrap(),
    );

    res
}

fn make_vtt_extracting_response(method: Method) -> Response<Body> {
    let mut res = if method == Method::HEAD {
        Response::new(Body::empty())
    } else {
        Response::new(Body::from(r#"{"status":"extracting","retry_after":5}"#))
    };
    *res.status_mut() = StatusCode::ACCEPTED;
    let h = res.headers_mut();
    h.insert(
        header::CONTENT_TYPE,
        "application/json; charset=utf-8".parse().unwrap(),
    );
    h.insert(header::RETRY_AFTER, "5".parse().unwrap());
    h.insert(header::CACHE_CONTROL, "no-store".parse().unwrap());
    h.insert("x-subtitle-status", "extracting".parse().unwrap());
    h.insert("access-control-allow-origin", "*".parse().unwrap());
    h.insert(
        "access-control-allow-methods",
        "GET, HEAD, OPTIONS".parse().unwrap(),
    );
    h.insert(
        "access-control-allow-headers",
        "Range, Origin, Accept, Content-Type".parse().unwrap(),
    );
    h.insert(
        "access-control-expose-headers",
        "Retry-After, X-Subtitle-Status".parse().unwrap(),
    );
    h.insert(
        "cross-origin-resource-policy",
        "cross-origin".parse().unwrap(),
    );
    res
}

/// Serve subtitle file (sidecar, embedded, or online) converted on-the-fly to standard WebVTT format.
pub async fn subtitle_stream_handler(
    State(state): State<SubtitleState>,
    _headers: HeaderMap,
    method: Method,
    Query(query): Query<SubtitleQuery>,
    Path(subpath): Path<String>,
) -> Result<Response<Body>, AppError> {
    if method == Method::OPTIONS {
        let mut res = Response::new(Body::empty());
        *res.status_mut() = StatusCode::OK;
        let h = res.headers_mut();
        h.insert("access-control-allow-origin", "*".parse().unwrap());
        h.insert(
            "access-control-allow-methods",
            "GET, HEAD, OPTIONS".parse().unwrap(),
        );
        h.insert(
            "access-control-allow-headers",
            "Range, Origin, Accept, Content-Type".parse().unwrap(),
        );
        h.insert(
            "cross-origin-resource-policy",
            "cross-origin".parse().unwrap(),
        );
        return Ok(res);
    }

    let clean = subpath.trim_start_matches(['/', '\\']);

    // 1. Embedded subtitles: /subtitles/embedded/<rel_video>/<stream_idx>.vtt
    if let Some(rest) = clean.strip_prefix("embedded/") {
        let (rel_video, stream_file) = rest.rsplit_once('/').ok_or_else(|| {
            AppError::BadRequest(
                "Embedded subtitle path must include video path and stream index".to_string(),
            )
        })?;
        let stream_idx: usize = stream_file
            .strip_suffix(".vtt")
            .and_then(|s| s.parse().ok())
            .ok_or_else(|| {
                AppError::BadRequest("Invalid stream index in embedded subtitle path".to_string())
            })?;

        let media = ResolvedMedia::resolve(rel_video, &state.roots).await?;
        let status = match &media {
            ResolvedMedia::Local(video_path) => {
                SubtitleService::extract_embedded_subtitle_with_wait(
                    video_path,
                    stream_idx,
                    &state.cache_dir,
                    Some(EMBEDDED_SYNC_WAIT),
                )
                .await?
            }
            ResolvedMedia::S3(obj) => {
                let target = media.probe_target().await?;
                let stamp = format!("s3:{}:{}:{}", obj.rel_path, obj.size, obj.mtime_ns);
                SubtitleService::extract_embedded_subtitle_target_with_wait(
                    &target,
                    &stamp,
                    stream_idx,
                    &state.cache_dir,
                    Some(EMBEDDED_SYNC_WAIT),
                    EmbeddedExtractMode::Auto,
                )
                .await?
            }
        };
        let vtt_path = match status {
            EmbeddedExtractStatus::Ready(path) => path,
            EmbeddedExtractStatus::InProgress => {
                return Ok(make_vtt_extracting_response(method));
            }
        };
        let content = tokio::fs::read_to_string(&vtt_path)
            .await
            .map_err(|e| AppError::Internal(format!("Failed to read embedded subtitle: {}", e)))?;

        let offset_sec = query.offset.unwrap_or(0.0);
        let vtt_text = SubtitleService::normalize_vtt(&content, offset_sec);
        return Ok(make_vtt_response(vtt_text, method));
    }

    // 2. Online subtitles: /subtitles/online/<rel_video>.vtt
    if let Some(rest) = clean.strip_prefix("online/") {
        let rel_video = rest.strip_suffix(".vtt").ok_or_else(|| {
            AppError::BadRequest("Online subtitle path must end with .vtt".to_string())
        })?;

        let video_path = PathResolver::resolve_media_path(rel_video, &state.roots)?;
        let movie_title: Option<String> =
            sqlx::query_scalar("SELECT title FROM movies WHERE filename = $1")
                .bind(rel_video)
                .fetch_optional(&state.pool)
                .await
                .ok()
                .flatten();

        let title = movie_title.unwrap_or_default();
        let vtt_path =
            SubtitleService::fetch_online_subtitle(&video_path, &title, &state.cache_dir)
                .await
                .ok_or_else(|| AppError::NotFound("Online subtitle not found".to_string()))?;

        let content = tokio::fs::read_to_string(&vtt_path)
            .await
            .map_err(|e| AppError::Internal(format!("Failed to read online subtitle: {}", e)))?;

        let offset_sec = query.offset.unwrap_or(0.0);
        let vtt_text = if offset_sec != 0.0 {
            SubtitleService::srt_to_vtt(&content, offset_sec)
        } else {
            content
        };
        return Ok(make_vtt_response(vtt_text, method));
    }

    // 3. Local sidecar subtitles: /subtitles/<rel_video>/<sub_name>
    let (rel_video, sub_name) = clean.rsplit_once('/').ok_or_else(|| {
        AppError::BadRequest(
            "Subtitle path must include video path and subtitle filename".to_string(),
        )
    })?;

    let media = ResolvedMedia::resolve(rel_video, &state.roots).await?;
    let content = match &media {
        ResolvedMedia::Local(video_path) => {
            let sub_file =
                SubtitleService::resolve_sidecar_file(video_path, sub_name, &state.roots)?;
            tokio::fs::read_to_string(&sub_file)
                .await
                .map_err(|e| AppError::Internal(format!("Failed to read subtitle file: {}", e)))?
        }
        ResolvedMedia::S3(obj) => {
            if sub_name.contains("..") || sub_name.contains('/') || sub_name.contains('\\') {
                return Err(AppError::Forbidden("Invalid subtitle filename".to_string()));
            }
            let s3 = S3MediaService::global()
                .await
                .ok_or_else(|| AppError::Internal("S3 media service unavailable".to_string()))?;
            let parent = StdPath::new(&obj.rel_path)
                .parent()
                .map(|p| p.to_string_lossy().replace('\\', "/"))
                .unwrap_or_default();
            let sub_rel = if parent.is_empty() {
                sub_name.to_string()
            } else {
                format!("{}/{}", parent.trim_end_matches('/'), sub_name)
            };
            let bytes = s3.get_object_bytes(&s3.object_key(&sub_rel)).await?;
            String::from_utf8_lossy(&bytes).to_string()
        }
    };

    let offset_sec = query.offset.unwrap_or(0.0);
    let vtt_text = SubtitleService::srt_to_vtt(&content, offset_sec);

    Ok(make_vtt_response(vtt_text, method))
}

pub(crate) fn s3_sidecar_matches(video_stem: &str, short_name: &str, sub_name: &str) -> bool {
    let lower_name = sub_name.to_ascii_lowercase();
    if !(lower_name.ends_with(".srt") || lower_name.ends_with(".vtt")) {
        return false;
    }
    let sub_stem = StdPath::new(&lower_name)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("");
    let video_stem_l = video_stem.to_ascii_lowercase();
    let short_l = short_name.to_ascii_lowercase();
    sub_stem == video_stem_l
        || sub_stem.starts_with(&format!("{}.", video_stem_l))
        || (!short_l.is_empty() && sub_stem.starts_with(&format!("{}_", short_l)))
}

pub async fn list_s3_subtitle_tracks(
    obj: &crate::services::s3_media::S3MediaObject,
    media: &ResolvedMedia,
) -> Vec<crate::models::subtitle::SubtitleTrack> {
    let s3 = S3MediaService::global().await;
    let mut tracks = Vec::new();
    if let Some(ref s3_svc) = s3 {
        if let Ok(all_objs) = s3_svc.list_objects().await {
            let parent = StdPath::new(&obj.rel_path)
                .parent()
                .map(|p| p.to_string_lossy().replace('\\', "/"))
                .unwrap_or_default();
            let stem = StdPath::new(&obj.rel_path)
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("");
            let short = SubtitleService::get_short_movie_name(StdPath::new(&obj.rel_path));

            for cand in all_objs {
                let cand_parent = StdPath::new(&cand.rel_path)
                    .parent()
                    .map(|p| p.to_string_lossy().replace('\\', "/"))
                    .unwrap_or_default();
                if cand_parent != parent {
                    continue;
                }
                let Some(sub_name) = StdPath::new(&cand.rel_path)
                    .file_name()
                    .and_then(|n| n.to_str())
                else {
                    continue;
                };
                if !s3_sidecar_matches(stem, &short, sub_name) {
                    continue;
                }
                let lower = sub_name.to_ascii_lowercase();
                let sub_stem = StdPath::new(&lower)
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .unwrap_or("");
                let lang = if lower.contains("_hi_")
                    || lower.contains(".hi.")
                    || sub_stem.ends_with(".hi")
                    || sub_stem.ends_with("_hi")
                {
                    "hi"
                } else if lower.contains("_en_")
                    || lower.contains(".en.")
                    || lower.contains(".eng.")
                    || sub_stem.ends_with(".en")
                    || sub_stem.ends_with(".eng")
                    || sub_stem.ends_with("_en")
                {
                    "en"
                } else {
                    "und"
                };
                let base_label = match lang {
                    "hi" => "Hindi",
                    "en" => "English",
                    _ => "Subtitles",
                };
                let is_forced = SubtitleService::is_forced_label(sub_name);
                let label = if is_forced {
                    format!("{} - Forced", base_label)
                } else {
                    base_label.to_string()
                };
                tracks.push(crate::models::subtitle::SubtitleTrack {
                    id: sub_name.to_string(),
                    name: sub_name.to_string(),
                    src: format!("/subtitles/{}/{}", obj.rel_path, sub_name),
                    label,
                    lang: lang.to_string(),
                    default: false,
                    is_forced,
                });
            }
        }
    }
    if let Ok(target) = media.probe_target().await {
        for stream in SubtitleService::probe_embedded_subtitles_target(&target).await {
            let is_eng = stream.language == "eng"
                || stream.language == "en"
                || stream
                    .title
                    .as_deref()
                    .unwrap_or("")
                    .to_lowercase()
                    .contains("english");
            let lang = if is_eng {
                "en".to_string()
            } else {
                stream.language.clone()
            };
            let label_lang = if lang == "und" {
                "Subtitles".to_string()
            } else {
                lang.to_uppercase()
            };
            let title_has_forced = stream
                .title
                .as_deref()
                .map(|t| t.to_lowercase().contains("forced"))
                .unwrap_or(false);
            let label = stream
                .title
                .clone()
                .map(|t| {
                    if stream.is_forced && !title_has_forced {
                        format!("{} - Forced", t)
                    } else {
                        t
                    }
                })
                .unwrap_or_else(|| {
                    if stream.is_forced {
                        format!("Embedded ({}) - Forced", label_lang)
                    } else {
                        format!("Embedded ({})", label_lang)
                    }
                });
            let emb_name = if stream.is_forced {
                format!("Embedded ({}) - Forced", label_lang)
            } else {
                format!("Embedded ({})", label_lang)
            };
            tracks.push(crate::models::subtitle::SubtitleTrack {
                id: format!("embedded:{}", stream.index),
                name: emb_name,
                src: format!("/subtitles/embedded/{}/{}.vtt", obj.rel_path, stream.index),
                label,
                lang,
                default: false,
                is_forced: stream.is_forced,
            });
        }
    }
    SubtitleService::mark_default_track(&mut tracks);
    tracks
}

/// Return JSON listing of all available subtitle tracks for a movie (sidecars, embedded, online).
pub async fn list_subtitles_handler(
    State(state): State<SubtitleState>,
    Path(filename): Path<String>,
) -> Result<Json<SubtitleListResponse>, AppError> {
    let media = ResolvedMedia::resolve(&filename, &state.roots).await?;

    let movie_title: Option<String> =
        sqlx::query_scalar("SELECT title FROM movies WHERE filename = $1")
            .bind(&filename)
            .fetch_optional(&state.pool)
            .await
            .ok()
            .flatten();

    let tracks = match &media {
        ResolvedMedia::Local(video_path) => {
            SubtitleService::list_tracks_async(
                video_path,
                &filename,
                &state.roots,
                &state.cache_dir,
                movie_title.as_deref(),
            )
            .await
        }
        ResolvedMedia::S3(obj) => list_s3_subtitle_tracks(obj, &media).await,
    };

    Ok(Json(SubtitleListResponse { tracks }))
}

/// Upload a subtitle file (.srt or .vtt), auto-detect language, and save next to the media.
pub async fn upload_subtitle_handler(
    State(state): State<SubtitleState>,
    Path(filename): Path<String>,
    mut multipart: Multipart,
) -> Result<Json<SubtitleUploadResponse>, AppError> {
    let media = ResolvedMedia::resolve(&filename, &state.roots).await?;

    let mut found_file = None;
    while let Some(field) = multipart
        .next_field()
        .await
        .map_err(|e| AppError::BadRequest(e.to_string()))?
    {
        let name = field.name().unwrap_or("").to_string();
        if name == "subtitle" {
            let original_name = field.file_name().unwrap_or("").to_string();
            let bytes = field
                .bytes()
                .await
                .map_err(|e| AppError::BadRequest(e.to_string()))?;
            found_file = Some((original_name, bytes));
            break;
        }
    }

    let (original_name, bytes) = found_file.ok_or_else(|| {
        AppError::BadRequest("No subtitle file provided in multipart field 'subtitle'.".to_string())
    })?;

    let ext = StdPath::new(&original_name)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_lowercase();

    if ext != "srt" && ext != "vtt" {
        return Err(AppError::UnsupportedMediaType(format!(
            "Unsupported format '.{}'. Only .srt and .vtt are accepted.",
            ext
        )));
    }

    let text = String::from_utf8_lossy(&bytes);
    let lang = SubtitleService::detect_subtitle_language(&text);
    let short_name = SubtitleService::get_short_movie_name(StdPath::new(&media.file_name()));

    let (dest_name, dest_display_path) = match &media {
        ResolvedMedia::Local(video_path) => {
            let parent_dir = video_path.parent().ok_or_else(|| {
                AppError::NotFound("Target video directory not found".to_string())
            })?;
            let mut counter = 1;
            let (dest_name, dest_path) = loop {
                let name = format!("{}_{}_{}.{}", short_name, lang, counter, ext);
                let path = parent_dir.join(&name);
                if !path.exists() {
                    break (name, path);
                }
                counter += 1;
            };
            tokio::fs::write(&dest_path, &bytes)
                .await
                .map_err(|e| AppError::Internal(format!("Failed to write subtitle file: {}", e)))?;
            (dest_name, dest_path.to_string_lossy().to_string())
        }
        ResolvedMedia::S3(obj) => {
            let s3 = S3MediaService::global()
                .await
                .ok_or_else(|| AppError::Internal("S3 media service unavailable".to_string()))?;
            let parent = StdPath::new(&obj.rel_path)
                .parent()
                .map(|p| p.to_string_lossy().replace('\\', "/"))
                .unwrap_or_default();
            let existing: std::collections::HashSet<String> = s3
                .list_objects()
                .await
                .unwrap_or_default()
                .into_iter()
                .map(|o| o.rel_path)
                .collect();
            let mut counter = 1;
            let (dest_name, dest_rel) = loop {
                let name = format!("{}_{}_{}.{}", short_name, lang, counter, ext);
                let rel = if parent.is_empty() {
                    name.clone()
                } else {
                    format!("{}/{}", parent.trim_end_matches('/'), name)
                };
                if !existing.contains(&rel) {
                    break (name, rel);
                }
                counter += 1;
            };
            let dest_key = s3.object_key(&dest_rel);
            let ct = if ext == "vtt" {
                "text/vtt; charset=utf-8"
            } else {
                "application/x-subrip; charset=utf-8"
            };
            s3.put_object_bytes(&dest_key, bytes.to_vec(), ct).await?;
            (
                dest_name,
                format!("s3://{}/{}", s3.config().bucket, dest_key),
            )
        }
    };

    Ok(Json(SubtitleUploadResponse {
        success: true,
        filename: dest_name,
        language: lang,
        path: dest_display_path,
    }))
}

#[cfg(test)]
mod s3_sub_tests {
    use super::s3_sidecar_matches;

    #[test]
    fn s3_sidecar_matching_respects_stem_boundaries() {
        assert!(s3_sidecar_matches("Hero", "hero", "Hero.en.srt"));
        assert!(s3_sidecar_matches("Hero", "hero", "hero_en_1.vtt"));
        assert!(s3_sidecar_matches("Hero (2024)", "hero", "Hero (2024).srt"));
        assert!(!s3_sidecar_matches("Hero", "hero", "Heroine.srt"));
        assert!(!s3_sidecar_matches("Hero", "hero", "Hero.mp4"));
    }
}
