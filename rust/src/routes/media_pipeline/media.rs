use crate::error::AppError;
use crate::services::path_resolver::ResolvedMedia;
use crate::services::range_service::RangeService;
use crate::services::s3_media::S3MediaService;
use axum::{
    body::Body,
    extract::{Path, State},
    http::{header, HeaderMap, HeaderValue, Method, Response, StatusCode},
};
use std::path::PathBuf;
use std::sync::Arc;

pub async fn media_handler(
    State(roots): State<Arc<Vec<PathBuf>>>,
    headers: HeaderMap,
    method: Method,
    Path(filename): Path<String>,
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
        return Ok(res);
    }

    match ResolvedMedia::resolve(&filename, &roots).await? {
        ResolvedMedia::Local(resolved_path) => {
            RangeService::stream_file(resolved_path, headers, method).await
        }
        ResolvedMedia::S3(obj) => {
            let s3 = S3MediaService::global()
                .await
                .ok_or_else(|| AppError::Internal("S3 media service unavailable".to_string()))?;
            let mime = mime_guess::from_path(&obj.rel_path)
                .first_or_octet_stream()
                .as_ref()
                .to_string();

            if method == Method::HEAD {
                let mut res = Response::new(Body::empty());
                *res.status_mut() = StatusCode::OK;
                let h = res.headers_mut();
                h.insert(header::ACCEPT_RANGES, HeaderValue::from_static("bytes"));
                if let Ok(ct) = HeaderValue::from_str(&mime) {
                    h.insert(header::CONTENT_TYPE, ct);
                }
                h.insert(header::CONTENT_LENGTH, HeaderValue::from(obj.size));
                h.insert(
                    header::CACHE_CONTROL,
                    HeaderValue::from_static("private, max-age=300"),
                );
                return Ok(res);
            }

            let signed = s3.delivery_url(&obj.key, 4 * 3600).await?;
            let mut res = Response::new(Body::empty());
            *res.status_mut() = StatusCode::FOUND;
            let h = res.headers_mut();
            h.insert(
                header::LOCATION,
                HeaderValue::from_str(&signed)
                    .map_err(|e| AppError::Internal(format!("Invalid Location header: {}", e)))?,
            );
            h.insert(
                header::CACHE_CONTROL,
                HeaderValue::from_static("private, max-age=300"),
            );
            h.insert(
                header::HeaderName::from_static("access-control-expose-headers"),
                HeaderValue::from_static("Location, Content-Length, Content-Range, Accept-Ranges"),
            );
            Ok(res)
        }
    }
}
