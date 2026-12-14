use crate::error::AppError;
use crate::services::hls_service::HlsService;
use crate::services::path_resolver::ResolvedMedia;
use crate::services::range_service::RangeService;
use axum::{
    body::Body,
    extract::{Path, State},
    http::{header, HeaderMap, Method, Response, StatusCode},
};
use std::path::PathBuf;
use std::sync::Arc;

#[derive(Clone)]
pub struct HlsState {
    pub roots: Arc<Vec<PathBuf>>,
    pub cache_dir: Arc<PathBuf>,
}

#[derive(serde::Deserialize, Default)]
pub struct HlsQuery {
    pub start: Option<f64>,
    pub offset: Option<f64>,
}

pub async fn hls_handler(
    State(state): State<HlsState>,
    axum::extract::Query(query): axum::extract::Query<HlsQuery>,
    headers: HeaderMap,
    method: Method,
    Path(path): Path<String>,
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
            "access-control-expose-headers",
            "Content-Length, Content-Range, Accept-Ranges"
                .parse()
                .unwrap(),
        );
        h.insert(
            "cross-origin-resource-policy",
            "cross-origin".parse().unwrap(),
        );
        return Ok(res);
    }

    let (filename, target) = match path.rsplit_once('/') {
        Some((f, t)) => (f, t),
        None => return Err(AppError::NotFound("Invalid HLS path format".to_string())),
    };

    // Traversal safety: filename and target must not escape
    if target.contains("..") || target.contains('/') || target.contains('\\') {
        return Err(AppError::NotFound("Invalid HLS path".to_string()));
    }

    // Check if filename contains a quality subpath e.g. "movie.mkv/1080p"
    let (raw_filename, quality) = match filename.rsplit_once('/') {
        Some((parent, possible_quality))
            if crate::services::chunk_transcode::ChunkTranscodeService::is_quality_string(
                possible_quality,
            ) =>
        {
            (parent, Some(possible_quality))
        }
        _ => (filename, None),
    };

    let media = ResolvedMedia::resolve(raw_filename, &state.roots).await?;
    let base_hls_dir = media.hls_dir(&state.roots, &state.cache_dir);
    let hls_dir = media.hls_quality_dir(&state.roots, &state.cache_dir, quality);

    // 1. Multi-Variant Master Playlist request: GET /hls/{path}/master.m3u8
    if target == "master.m3u8" {
        let master_file = base_hls_dir.join("master.m3u8");
        let content_opt = if master_file.is_file() {
            tokio::fs::read_to_string(&master_file)
                .await
                .ok()
                .filter(|s| s.contains("#EXT-X-STREAM-INF"))
        } else {
            None
        };

        let content = match content_opt {
            Some(c) => c,
            None => match HlsService::build_master_playlist(&base_hls_dir) {
                Some(built) => {
                    let _ = tokio::fs::write(&master_file, &built).await;
                    built
                }
                None => match HlsService::get_master_playlist_from_s3(&base_hls_dir).await {
                    Some(s3_master) => s3_master,
                    None => {
                        // No streams are ready yet; return 503 retry response
                        let empty_body = "#EXTM3U\n#EXT-X-VERSION:7\n";
                        let mut res = Response::new(Body::from(empty_body));
                        *res.status_mut() = StatusCode::SERVICE_UNAVAILABLE;
                        let h = res.headers_mut();
                        h.insert(
                            header::CONTENT_TYPE,
                            "application/vnd.apple.mpegurl".parse().unwrap(),
                        );
                        h.insert(
                            header::CACHE_CONTROL,
                            "no-cache, no-store, must-revalidate".parse().unwrap(),
                        );
                        h.insert(header::RETRY_AFTER, "1".parse().unwrap());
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
                            "Content-Length, Content-Range, Accept-Ranges"
                                .parse()
                                .unwrap(),
                        );
                        h.insert(
                            "cross-origin-resource-policy",
                            "cross-origin".parse().unwrap(),
                        );
                        return Ok(res);
                    }
                },
            },
        };

        let mut res = Response::new(Body::from(content));
        *res.status_mut() = StatusCode::OK;
        let h = res.headers_mut();
        h.insert(
            header::CONTENT_TYPE,
            "application/vnd.apple.mpegurl".parse().unwrap(),
        );
        h.insert(
            header::CACHE_CONTROL,
            "no-cache, max-age=0".parse().unwrap(),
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
            "access-control-expose-headers",
            "Content-Length, Content-Range, Accept-Ranges"
                .parse()
                .unwrap(),
        );
        h.insert(
            "cross-origin-resource-policy",
            "cross-origin".parse().unwrap(),
        );
        return Ok(res);
    }

    if target == "playlist.m3u8" {
        // If no quality was explicitly requested and multiple quality tiers exist,
        // serve the multi-variant master playlist so adaptive players can auto-select quality
        if quality.is_none() && HlsService::has_multiple_qualities(&base_hls_dir) {
            if let Some(master_content) = HlsService::build_master_playlist(&base_hls_dir) {
                let mut res = Response::new(Body::from(master_content));
                *res.status_mut() = StatusCode::OK;
                let h = res.headers_mut();
                h.insert(
                    header::CONTENT_TYPE,
                    "application/vnd.apple.mpegurl".parse().unwrap(),
                );
                h.insert(
                    header::CACHE_CONTROL,
                    "no-cache, max-age=0".parse().unwrap(),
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
                    "access-control-expose-headers",
                    "Content-Length, Content-Range, Accept-Ranges"
                        .parse()
                        .unwrap(),
                );
                h.insert(
                    "cross-origin-resource-policy",
                    "cross-origin".parse().unwrap(),
                );
                return Ok(res);
            }
        }

        let playlist_file = hls_dir.join("playlist.m3u8");
        let playlist_text_opt = if playlist_file.is_file() {
            tokio::fs::read_to_string(&playlist_file)
                .await
                .ok()
                .filter(|c| c.contains("segment_"))
        } else {
            HlsService::get_quality_playlist_from_s3(&base_hls_dir, quality).await
        };

        if let Some(content) = playlist_text_opt {
            let honest_content = HlsService::honest_target_duration(&content);
            let start_sec = query.start.or(query.offset).unwrap_or(0.0);
            let final_content = if start_sec > 0.0 {
                HlsService::slice_playlist_at_offset(&honest_content, start_sec)
            } else {
                honest_content
            };

            let mut res = Response::new(Body::from(final_content));
            *res.status_mut() = StatusCode::OK;
            let h = res.headers_mut();
            h.insert(
                header::CONTENT_TYPE,
                "application/vnd.apple.mpegurl".parse().unwrap(),
            );
            h.insert(
                header::CACHE_CONTROL,
                "no-cache, max-age=0".parse().unwrap(),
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
                "access-control-expose-headers",
                "Content-Length, Content-Range, Accept-Ranges"
                    .parse()
                    .unwrap(),
            );
            h.insert(
                "cross-origin-resource-policy",
                "cross-origin".parse().unwrap(),
            );
            return Ok(res);
        }

        // Playlist does not exist yet or has no segments: return 503 retry response
        let empty_body = "#EXTM3U\n#EXT-X-VERSION:7\n";
        let mut res = Response::new(Body::from(empty_body));
        *res.status_mut() = StatusCode::SERVICE_UNAVAILABLE;
        let h = res.headers_mut();
        h.insert(
            header::CONTENT_TYPE,
            "application/vnd.apple.mpegurl".parse().unwrap(),
        );
        h.insert(
            header::CACHE_CONTROL,
            "no-cache, no-store, must-revalidate".parse().unwrap(),
        );
        h.insert(header::RETRY_AFTER, "1".parse().unwrap());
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
            "Content-Length, Content-Range, Accept-Ranges"
                .parse()
                .unwrap(),
        );
        h.insert(
            "cross-origin-resource-policy",
            "cross-origin".parse().unwrap(),
        );
        return Ok(res);
    }

    if HlsService::is_valid_segment_name(target) {
        let segment_file = hls_dir.join(target);
        if !segment_file.is_file() {
            if let Some(s3_url) =
                HlsService::resolve_s3_segment_url(&base_hls_dir, quality, target).await
            {
                let mut res = Response::new(Body::empty());
                *res.status_mut() = StatusCode::FOUND;
                let h = res.headers_mut();
                if let Ok(loc) = s3_url.parse() {
                    h.insert(header::LOCATION, loc);
                }
                h.insert(
                    header::CACHE_CONTROL,
                    "public, max-age=3600".parse().unwrap(),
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
                    "access-control-expose-headers",
                    "Content-Length, Content-Range, Accept-Ranges"
                        .parse()
                        .unwrap(),
                );
                h.insert(
                    "cross-origin-resource-policy",
                    "cross-origin".parse().unwrap(),
                );
                return Ok(res);
            }
            return Err(AppError::NotFound(format!("Segment {} not found", target)));
        }

        let mut res = RangeService::stream_file(segment_file, headers, method).await?;
        let seg_mimetype = if target.ends_with(".ts") {
            "video/mp2t"
        } else if target.ends_with(".m4s") {
            "video/iso.segment"
        } else {
            "video/mp4"
        };

        let h = res.headers_mut();
        h.insert(header::CONTENT_TYPE, seg_mimetype.parse().unwrap());
        h.insert(
            header::CACHE_CONTROL,
            "public, max-age=3600".parse().unwrap(),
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
            "access-control-expose-headers",
            "Content-Length, Content-Range, Accept-Ranges"
                .parse()
                .unwrap(),
        );
        h.insert(
            "cross-origin-resource-policy",
            "cross-origin".parse().unwrap(),
        );
        return Ok(res);
    }

    Err(AppError::NotFound(format!(
        "Unrecognized HLS target: {}",
        target
    )))
}
