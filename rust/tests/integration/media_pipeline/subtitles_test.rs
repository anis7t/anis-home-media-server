use axum::{
    body::Body,
    http::{header, Method, Request, StatusCode},
};
use http_body_util::BodyExt;
use media_server_api::{
    create_app, db,
    models::subtitle::SubtitleListResponse,
    services::{subtitle_service::SubtitleService, system_service::SystemService},
};
use std::fs;
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};
use tower::ServiceExt;

static TEST_COUNTER: AtomicUsize = AtomicUsize::new(100);

struct TestSubtitleHarness {
    app: axum::Router,
    test_dir: PathBuf,
    cache_dir: PathBuf,
}

impl Drop for TestSubtitleHarness {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.test_dir);
        let _ = fs::remove_dir_all(&self.cache_dir);
    }
}

async fn setup_subtitle_test() -> TestSubtitleHarness {
    let count = TEST_COUNTER.fetch_add(1, Ordering::SeqCst);
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let test_dir = std::env::temp_dir().join(format!(
        "rust_sub_test_{}_{}_{}",
        std::process::id(),
        now,
        count
    ));
    let cache_dir = std::env::temp_dir().join(format!(
        "rust_sub_cache_{}_{}_{}",
        std::process::id(),
        now,
        count
    ));
    fs::create_dir_all(&test_dir).expect("Failed to create test directory");
    fs::create_dir_all(&cache_dir).expect("Failed to create cache directory");

    let config = media_server_api::test_support::test_config().await;
    let pool = db::create_pool(&config.database_url)
        .await
        .expect("Failed to connect to test database");
    let system_service = SystemService::new();

    let roots = vec![test_dir.clone()];
    let app = create_app(pool, system_service, roots, cache_dir.clone());

    TestSubtitleHarness {
        app,
        test_dir,
        cache_dir,
    }
}

#[test]
fn test_srt_to_vtt_conversion() {
    let srt = "1\r\n00:01:20,123 --> 00:01:24,456\r\nHello, world!\r\n\r\n2\r\n00:01:25,000 --> 00:01:28,000\r\nSecond subtitle.\r\n";
    let vtt = SubtitleService::srt_to_vtt(srt, 0.0);

    assert!(vtt.starts_with("WEBVTT\n"));
    assert!(vtt.contains("00:01:20.123 --> 00:01:24.456"));
    assert!(vtt.contains("00:01:25.000 --> 00:01:28.000"));
    assert!(vtt.contains("Hello, world!"));
    assert!(vtt.contains("Second subtitle."));
    // Sequence numbers should be stripped
    assert!(!vtt.contains("\n1\n") && !vtt.contains("\n2\n"));
}

#[test]
fn test_srt_to_vtt_offset_shift() {
    let srt = "1\n00:01:00,000 --> 00:01:05,000\nShift me forward.\n";
    let vtt = SubtitleService::srt_to_vtt(srt, 2.5);

    assert!(vtt.contains("00:01:02.500 --> 00:01:07.500"));

    let vtt_back = SubtitleService::srt_to_vtt(srt, -10.0);
    assert!(vtt_back.contains("00:00:50.000 --> 00:00:55.000"));

    // Clamping to 0
    let vtt_clamp = SubtitleService::srt_to_vtt(srt, -100.0);
    assert!(vtt_clamp.contains("00:00:00.000 --> 00:00:00.000"));
}

#[test]
fn test_detect_subtitle_language() {
    let hindi = "1\n00:00:01,000 --> 00:00:04,000\nनमस्ते दुनिया, यह हिंदी में एक उपशीर्षक है।\n";
    assert_eq!(SubtitleService::detect_subtitle_language(hindi), "hi");

    let russian = "1\n00:00:01,000 --> 00:00:04,000\nПривет, мир! Это русские субтитры.\n";
    assert_eq!(SubtitleService::detect_subtitle_language(russian), "ru");

    let english = "1\n00:00:01,000 --> 00:00:04,000\nThis is a test subtitle with english words and sentences that should match vocabulary.\n";
    assert_eq!(SubtitleService::detect_subtitle_language(english), "en");

    let spanish = "1\n00:00:01,000 --> 00:00:04,000\nHola que tal es una pelicula con mas palabras para ver bien.\n";
    assert_eq!(SubtitleService::detect_subtitle_language(spanish), "es");

    let unknown = "1\n00:00:01,000 --> 00:00:04,000\n1234 5678 9999\n";
    assert_eq!(SubtitleService::detect_subtitle_language(unknown), "und");
}

#[test]
fn test_get_short_movie_name() {
    let path = PathBuf::from("D:/Flicks/Gladiator.2000.1080p.BluRay.mkv");
    let short = SubtitleService::get_short_movie_name(&path);
    assert_eq!(short, "gladiator_2000_1080p_bluray");
}

#[tokio::test]
async fn test_stream_subtitle_vtt_200() {
    let harness = setup_subtitle_test().await;

    // Create dummy video and sidecar subtitle
    let video_file = harness.test_dir.join("sample_movie.mp4");
    fs::write(&video_file, b"fake video bytes").unwrap();

    let sub_file = harness.test_dir.join("sample_movie.en.srt");
    let srt_content = "1\n00:00:02,000 --> 00:00:05,000\nDirect streaming subtitle test.\n";
    fs::write(&sub_file, srt_content).unwrap();

    let req = Request::builder()
        .method(Method::GET)
        .uri("/subtitles/sample_movie.mp4/sample_movie.en.srt")
        .body(Body::empty())
        .unwrap();

    let res = harness.app.clone().oneshot(req).await.unwrap();
    assert_eq!(res.status(), StatusCode::OK);
    assert_eq!(
        res.headers().get(header::CONTENT_TYPE).unwrap(),
        "text/vtt; charset=utf-8"
    );
    assert_eq!(
        res.headers().get("access-control-allow-origin").unwrap(),
        "*"
    );
    assert_eq!(
        res.headers().get("cross-origin-resource-policy").unwrap(),
        "cross-origin"
    );

    let bytes = res.into_body().collect().await.unwrap().to_bytes();
    let text = String::from_utf8(bytes.to_vec()).unwrap();
    assert!(text.starts_with("WEBVTT\n"));
    assert!(text.contains("00:00:02.000 --> 00:00:05.000"));
    assert!(text.contains("Direct streaming subtitle test."));
}

#[tokio::test]
async fn test_stream_subtitle_with_offset() {
    let harness = setup_subtitle_test().await;

    let video_file = harness.test_dir.join("offset_movie.mp4");
    fs::write(&video_file, b"fake video bytes").unwrap();

    let sub_file = harness.test_dir.join("offset_movie.en.srt");
    let srt_content = "1\n00:00:10,000 --> 00:00:15,000\nTesting offset.\n";
    fs::write(&sub_file, srt_content).unwrap();

    let req = Request::builder()
        .method(Method::GET)
        .uri("/subtitles/offset_movie.mp4/offset_movie.en.srt?offset=3.5")
        .body(Body::empty())
        .unwrap();

    let res = harness.app.clone().oneshot(req).await.unwrap();
    assert_eq!(res.status(), StatusCode::OK);

    let bytes = res.into_body().collect().await.unwrap().to_bytes();
    let text = String::from_utf8(bytes.to_vec()).unwrap();
    assert!(text.contains("00:00:13.500 --> 00:00:18.500"));
}

#[tokio::test]
async fn test_stream_subtitle_head_request() {
    let harness = setup_subtitle_test().await;

    let video_file = harness.test_dir.join("head_movie.mp4");
    fs::write(&video_file, b"fake video bytes").unwrap();

    let sub_file = harness.test_dir.join("head_movie.en.srt");
    fs::write(&sub_file, "1\n00:00:01,000 --> 00:00:02,000\nHead test\n").unwrap();

    let req = Request::builder()
        .method(Method::HEAD)
        .uri("/subtitles/head_movie.mp4/head_movie.en.srt")
        .body(Body::empty())
        .unwrap();

    let res = harness.app.clone().oneshot(req).await.unwrap();
    assert_eq!(res.status(), StatusCode::OK);
    assert_eq!(
        res.headers().get(header::CONTENT_TYPE).unwrap(),
        "text/vtt; charset=utf-8"
    );

    let bytes = res.into_body().collect().await.unwrap().to_bytes();
    assert_eq!(bytes.len(), 0);
}

#[tokio::test]
async fn test_stream_subtitle_options_cors() {
    let harness = setup_subtitle_test().await;

    let req = Request::builder()
        .method(Method::OPTIONS)
        .uri("/subtitles/sample.mp4/sample.en.srt")
        .body(Body::empty())
        .unwrap();

    let res = harness.app.clone().oneshot(req).await.unwrap();
    assert_eq!(res.status(), StatusCode::OK);
    assert_eq!(
        res.headers().get("access-control-allow-origin").unwrap(),
        "*"
    );
}

#[tokio::test]
async fn test_list_subtitles_catalog() {
    let harness = setup_subtitle_test().await;

    let video_file = harness.test_dir.join("gladiator.mp4");
    fs::write(&video_file, b"fake video bytes").unwrap();

    let sub_en = harness.test_dir.join("gladiator.en.srt");
    fs::write(
        &sub_en,
        "1\n00:00:01,000 --> 00:00:02,000\nThis is the english subtitle track.\n",
    )
    .unwrap();

    let sub_hi = harness.test_dir.join("gladiator.hi.srt");
    fs::write(
        &sub_hi,
        "1\n00:00:01,000 --> 00:00:02,000\nनमस्ते दुनिया यह हिंदी है।\n",
    )
    .unwrap();

    let req = Request::builder()
        .method(Method::GET)
        .uri("/api/subtitles/gladiator.mp4")
        .body(Body::empty())
        .unwrap();

    let res = harness.app.clone().oneshot(req).await.unwrap();
    assert_eq!(res.status(), StatusCode::OK);

    let bytes = res.into_body().collect().await.unwrap().to_bytes();
    let catalog: SubtitleListResponse = serde_json::from_slice(&bytes).unwrap();

    assert_eq!(catalog.tracks.len(), 2);

    let en_track = catalog.tracks.iter().find(|t| t.lang == "en").unwrap();
    assert_eq!(en_track.label, "English (Local)");
    assert!(en_track.default);
    assert_eq!(en_track.src, "/subtitles/gladiator.mp4/gladiator.en.srt");

    let hi_track = catalog.tracks.iter().find(|t| t.lang == "hi").unwrap();
    assert_eq!(hi_track.label, "Hindi (Local)");
    assert!(!hi_track.default);
}

#[tokio::test]
async fn test_upload_subtitle_multipart() {
    let harness = setup_subtitle_test().await;

    let video_file = harness.test_dir.join("avatar.mp4");
    fs::write(&video_file, b"fake video bytes").unwrap();

    let boundary = "---------------------------12345678901234567890";
    let spanish_srt = "1\r\n00:00:01,000 --> 00:00:04,000\r\nHola amigo, esta es una pelicula con muchas palabras en español para verificar.\r\n";

    let body = format!(
        "--{boundary}\r\n\
         Content-Disposition: form-data; name=\"subtitle\"; filename=\"avatar_raw.srt\"\r\n\
         Content-Type: text/plain\r\n\r\n\
         {spanish_srt}\r\n\
         --{boundary}--\r\n"
    );

    let req = Request::builder()
        .method(Method::POST)
        .uri("/api/upload-subtitle/avatar.mp4")
        .header(
            header::CONTENT_TYPE,
            format!("multipart/form-data; boundary={boundary}"),
        )
        .body(Body::from(body))
        .unwrap();

    let res = harness.app.clone().oneshot(req).await.unwrap();
    assert_eq!(res.status(), StatusCode::OK);

    let bytes = res.into_body().collect().await.unwrap().to_bytes();
    let json: serde_json::Value = serde_json::from_slice(&bytes).unwrap();

    assert_eq!(json["success"], true);
    assert_eq!(json["language"], "es");
    assert_eq!(json["filename"], "avatar_es_1.srt");

    // Verify file actually exists on disk next to video
    let saved_path = harness.test_dir.join("avatar_es_1.srt");
    assert!(saved_path.is_file());
    let saved_content = fs::read_to_string(saved_path).unwrap();
    assert!(saved_content.contains("Hola amigo"));
}

#[tokio::test]
async fn test_upload_subtitle_invalid_extension() {
    let harness = setup_subtitle_test().await;

    let video_file = harness.test_dir.join("inception.mp4");
    fs::write(&video_file, b"fake video bytes").unwrap();

    let boundary = "---------------------------12345678901234567890";
    let body = format!(
        "--{boundary}\r\n\
         Content-Disposition: form-data; name=\"subtitle\"; filename=\"inception.exe\"\r\n\
         Content-Type: application/octet-stream\r\n\r\n\
         bad content\r\n\
         --{boundary}--\r\n"
    );

    let req = Request::builder()
        .method(Method::POST)
        .uri("/api/upload-subtitle/inception.mp4")
        .header(
            header::CONTENT_TYPE,
            format!("multipart/form-data; boundary={boundary}"),
        )
        .body(Body::from(body))
        .unwrap();

    let res = harness.app.clone().oneshot(req).await.unwrap();
    assert_eq!(res.status(), StatusCode::UNSUPPORTED_MEDIA_TYPE);
}

#[tokio::test]
async fn test_subtitle_traversal_denied() {
    let harness = setup_subtitle_test().await;

    let video_file = harness.test_dir.join("secure.mp4");
    fs::write(&video_file, b"fake video bytes").unwrap();

    let req = Request::builder()
        .method(Method::GET)
        .uri("/subtitles/secure.mp4/..%2Fsecret.srt")
        .body(Body::empty())
        .unwrap();

    let res = harness.app.clone().oneshot(req).await.unwrap();
    assert!(
        res.status() == StatusCode::FORBIDDEN
            || res.status() == StatusCode::NOT_FOUND
            || res.status() == StatusCode::BAD_REQUEST
    );
}

#[test]
fn test_compute_opensubtitles_hash_under_size() {
    let tmp = std::env::temp_dir().join(format!("small_{}.bin", std::process::id()));
    fs::write(&tmp, b"small payload").unwrap();
    let res = SubtitleService::compute_opensubtitles_hash(&tmp);
    let _ = fs::remove_file(&tmp);
    assert_eq!(res, None);
}

#[test]
fn test_compute_opensubtitles_hash_exact() {
    let tmp = std::env::temp_dir().join(format!("dummy_video_{}.bin", std::process::id()));
    let dummy = vec![1u8; 131072]; // 128KB exactly
    fs::write(&tmp, &dummy).unwrap();
    let res = SubtitleService::compute_opensubtitles_hash(&tmp);
    let _ = fs::remove_file(&tmp);
    assert!(res.is_some());
    let (hash, size) = res.unwrap();
    assert_eq!(size, 131072);
    assert_eq!(hash.len(), 16);
}

#[tokio::test]
async fn test_embedded_subtitle_cached_serving() {
    use sha2::{Digest, Sha256};
    let harness = setup_subtitle_test().await;

    let video_file = harness.test_dir.join("matrix.mkv");
    fs::write(&video_file, b"fake video bytes").unwrap();

    let canon_video = video_file.canonicalize().unwrap();
    let meta = fs::metadata(&canon_video).unwrap();
    let size = meta.len();
    let mtime = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_nanos())
        .unwrap_or(0);

    let stamp = {
        let path_str = canon_video.to_string_lossy();
        let clean_path = path_str.strip_prefix(r"\\?\").unwrap_or(&path_str);
        format!("{}:{}:{}", clean_path, size, mtime)
    };
    let mut hasher = Sha256::new();
    hasher.update(stamp.as_bytes());
    let short_hash = &hex::encode(hasher.finalize())[..16];

    let embed_dir = harness.cache_dir.join("subtitles").join("embedded");
    fs::create_dir_all(&embed_dir).unwrap();
    let vtt_file = embed_dir.join(format!("{}_2.vtt", short_hash));
    fs::write(
        &vtt_file,
        b"WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nFollow the white rabbit.\n",
    )
    .unwrap();

    let req = Request::builder()
        .method(Method::GET)
        .uri("/subtitles/embedded/matrix.mkv/2.vtt")
        .body(Body::empty())
        .unwrap();

    let res = harness.app.clone().oneshot(req).await.unwrap();
    assert_eq!(res.status(), StatusCode::OK);
    assert_eq!(
        res.headers().get(header::CONTENT_TYPE).unwrap(),
        "text/vtt; charset=utf-8"
    );

    let bytes = res.into_body().collect().await.unwrap().to_bytes();
    let text = String::from_utf8(bytes.to_vec()).unwrap();
    assert!(text.contains("Follow the white rabbit."));
}

#[tokio::test]
async fn test_online_subtitle_cached_serving() {
    use sha2::{Digest, Sha256};
    let harness = setup_subtitle_test().await;

    let video_file = harness.test_dir.join("space.mp4");
    fs::write(&video_file, b"fake video bytes").unwrap();

    let canon_video = video_file.canonicalize().unwrap();
    let meta = fs::metadata(&canon_video).unwrap();
    let size = meta.len();
    let stamp = {
        let path_str = canon_video.to_string_lossy();
        let clean_path = path_str.strip_prefix(r"\\?\").unwrap_or(&path_str);
        format!("{}:{}", clean_path, size)
    };
    let mut hasher = Sha256::new();
    hasher.update(stamp.as_bytes());
    let short_hash = &hex::encode(hasher.finalize())[..16];

    let online_dir = harness.cache_dir.join("subtitles").join("online");
    fs::create_dir_all(&online_dir).unwrap();
    let vtt_file = online_dir.join(format!("{}.vtt", short_hash));
    fs::write(
        &vtt_file,
        b"WEBVTT\n\n00:00:05.000 --> 00:00:08.000\nI am sorry Dave, I cannot do that.\n",
    )
    .unwrap();

    let req = Request::builder()
        .method(Method::GET)
        .uri("/subtitles/online/space.mp4.vtt")
        .body(Body::empty())
        .unwrap();

    let res = harness.app.clone().oneshot(req).await.unwrap();
    assert_eq!(res.status(), StatusCode::OK);
    assert_eq!(
        res.headers().get(header::CONTENT_TYPE).unwrap(),
        "text/vtt; charset=utf-8"
    );

    let bytes = res.into_body().collect().await.unwrap().to_bytes();
    let text = String::from_utf8(bytes.to_vec()).unwrap();
    assert!(text.contains("I am sorry Dave, I cannot do that."));
}

struct SubtitleTestDir(PathBuf);

impl SubtitleTestDir {
    fn new(name: &str) -> Self {
        let p = std::env::temp_dir().join(format!(
            "ms_test_{}_{}_{}",
            name,
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        Self(p)
    }

    fn path(&self) -> &std::path::Path {
        &self.0
    }
}

impl Drop for SubtitleTestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn test_opensubtitles_hash_computation() {
    use std::io::Write;
    let dir = SubtitleTestDir::new("hash");
    let video_path = dir.path().join("sample_movie.mp4");

    // Write a file > 128KB (e.g. 200KB)
    let size = 200 * 1024;
    let mut file = fs::File::create(&video_path).unwrap();
    let data = vec![0xABu8; size];
    file.write_all(&data).unwrap();
    drop(file);

    let res = SubtitleService::compute_opensubtitles_hash(&video_path);
    assert!(
        res.is_some(),
        "Must successfully compute hash for file >= 128KB"
    );

    let (hash_str, filesize) = res.unwrap();
    assert_eq!(filesize, size as u64);
    assert_eq!(
        hash_str.len(),
        16,
        "OpenSubtitles hash must be 16-character hex string"
    );

    // For files < 128KB, should return None
    let small_path = dir.path().join("small.mp4");
    fs::write(&small_path, b"short").unwrap();
    assert!(SubtitleService::compute_opensubtitles_hash(&small_path).is_none());
}

#[tokio::test]
async fn test_has_english_subtitles_detection() {
    use sha2::{Digest, Sha256};
    let dir = SubtitleTestDir::new("detect");
    let roots = vec![dir.path().to_path_buf()];
    let cache_dir = dir.path().join("cache");
    fs::create_dir_all(&cache_dir).unwrap();

    let movie_dir = dir.path().join("ActionMovie (2024)");
    fs::create_dir_all(&movie_dir).unwrap();
    let video_path = movie_dir.join("ActionMovie.mkv");
    // Write 150KB dummy video
    fs::write(&video_path, vec![0u8; 150 * 1024]).unwrap();

    let rel_filename = "ActionMovie (2024)/ActionMovie.mkv";

    // 1. Without any subtitles -> false
    assert!(
        !SubtitleService::has_english_subtitles(&video_path, rel_filename, &roots, &cache_dir)
            .await
    );

    // 2. Add an English sidecar `.en.srt` -> true
    let sidecar_srt = movie_dir.join("ActionMovie.en.srt");
    fs::write(
        &sidecar_srt,
        "1\n00:00:01,000 --> 00:00:04,000\nThis is the beginning of the movie and we are with you.\n",
    )
    .unwrap();

    assert!(
        SubtitleService::has_english_subtitles(&video_path, rel_filename, &roots, &cache_dir).await
    );

    // 3. Remove sidecar, but simulate pre-cached online OpenSubtitles track -> true
    fs::remove_file(&sidecar_srt).unwrap();
    assert!(
        !SubtitleService::has_english_subtitles(&video_path, rel_filename, &roots, &cache_dir)
            .await
    );

    // Compute online short_hash
    let meta = fs::metadata(&video_path).unwrap();
    let size = meta.len();
    let path_str = video_path.to_string_lossy();
    let clean_path = path_str.strip_prefix(r"\\?\").unwrap_or(&path_str);
    let stamp = format!("{}:{}", clean_path, size);
    let mut hasher = Sha256::new();
    hasher.update(stamp.as_bytes());
    let short_hash = &hex::encode(hasher.finalize())[..16];

    let online_dir = cache_dir.join("subtitles").join("online");
    fs::create_dir_all(&online_dir).unwrap();
    let online_vtt = online_dir.join(format!("{}.vtt", short_hash));
    fs::write(
        &online_vtt,
        "WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nCached Subtitle\n",
    )
    .unwrap();

    assert!(
        SubtitleService::has_english_subtitles(&video_path, rel_filename, &roots, &cache_dir).await
    );
}

#[tokio::test]
async fn test_negative_match_cache_fast_path() {
    use sha2::{Digest, Sha256};
    let dir = SubtitleTestDir::new("negcache");
    let cache_dir = dir.path().join("cache");
    let video_path = dir.path().join("MysteryMovie.mp4");
    fs::write(&video_path, vec![0x12u8; 150 * 1024]).unwrap();

    let meta = fs::metadata(&video_path).unwrap();
    let size = meta.len();
    let path_str = video_path.to_string_lossy();
    let clean_path = path_str.strip_prefix(r"\\?\").unwrap_or(&path_str);
    let stamp = format!("{}:{}", clean_path, size);
    let mut hasher = Sha256::new();
    hasher.update(stamp.as_bytes());
    let short_hash = &hex::encode(hasher.finalize())[..16];

    let online_dir = cache_dir.join("subtitles").join("online");
    fs::create_dir_all(&online_dir).unwrap();
    let nomatch_file = online_dir.join(format!("{}.nomatch", short_hash));

    // Place a 24h negative-match cache marker
    fs::write(&nomatch_file, b"no_match").unwrap();

    let start = std::time::Instant::now();
    let res =
        SubtitleService::fetch_online_subtitle(&video_path, "Mystery Movie", &cache_dir).await;
    let elapsed = start.elapsed();

    // Must return None instantly (< 100ms) without attempting external HTTP queries
    assert!(res.is_none());
    assert!(
        elapsed < std::time::Duration::from_millis(100),
        "Negative match cache must return instantly, took {:?}",
        elapsed
    );
}

#[tokio::test]
async fn test_ensure_subtitles_skips_when_english_present() {
    let dir = SubtitleTestDir::new("skip");
    let roots = vec![dir.path().to_path_buf()];
    let cache_dir = dir.path().join("cache");
    let video_path = dir.path().join("Drama.mkv");
    fs::write(&video_path, vec![0u8; 150 * 1024]).unwrap();

    // Create an English sidecar
    let sidecar = dir.path().join("Drama.en.vtt");
    fs::write(
        &sidecar,
        "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nThis is the beginning of the movie and we are with you.\n",
    )
    .unwrap();

    let acquired = SubtitleService::ensure_subtitles_for_movie(
        &video_path,
        "Drama.mkv",
        "Drama",
        &roots,
        &cache_dir,
    )
    .await;

    // Should return false (skipped because English subtitles already exist)
    assert!(
        !acquired,
        "Must skip subtitle acquisition when English subtitle already exists"
    );
}

#[test]
fn test_scanner_report_telemetry_includes_subtitles() {
    use media_server_api::scanner::ScannerReport;
    use media_server_api::services::scan_service::ScanResponse;

    let report = ScannerReport {
        files_discovered: 10,
        subtitles_acquired: 3,
        ..Default::default()
    };

    assert_eq!(report.subtitles_acquired, 3);

    let res = ScanResponse {
        status: "idle".to_string(),
        busy: false,
        files_discovered: report.files_discovered,
        unindexed_discovered: 0,
        movies_indexed: 0,
        orphans_pruned: 0,
        subtitles_acquired: report.subtitles_acquired,
        errors: 0,
        transcodes_queued: 0,
        transcodes_started: 0,
        transcodes_skipped: 0,
        transcodes_errors: 0,
    };

    let json = serde_json::to_string(&res).unwrap();
    assert!(json.contains("\"subtitles_acquired\":3"));
}

#[test]
fn test_vtt_header_dedup_and_offset_shift() {
    let double_header = "WEBVTT\n\nWEBVTT\n\n00:00:01.000 --> 00:00:03.000\nLine one.\n";
    let cleaned = SubtitleService::clean_vtt_header(double_header);
    assert_eq!(cleaned.matches("WEBVTT").count(), 1);
    assert!(cleaned.starts_with("WEBVTT\n\n00:00:01.000 --> 00:00:03.000"));

    let shifted = SubtitleService::srt_to_vtt(double_header, 2.0);
    assert_eq!(shifted.matches("WEBVTT").count(), 1);
    assert!(shifted.contains("00:00:03.000 --> 00:00:05.000"));
    assert!(shifted.contains("Line one."));
}

fn build_multitrack_sub_mkv(dir: &std::path::Path, name: &str) -> PathBuf {
    let srt_path = dir.join("eng_track.srt");
    let ass_path = dir.join("spa_track.ass");
    let mkv_path = dir.join(name);

    fs::write(
        &srt_path,
        "1\n00:00:00,200 --> 00:00:01,000\nEnglish embedded cue\n",
    )
    .unwrap();
    fs::write(
        &ass_path,
        "[Script Info]\nScriptType: v4.00+\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\nStyle: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,2,2,10,10,10,1\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:00.20,0:00:01.00,Default,,0,0,0,,Spanish ASS cue\n",
    )
    .unwrap();

    let status = std::process::Command::new("ffmpeg")
        .args([
            "-y",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "testsrc=duration=2:size=160x120:rate=24",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            "-i",
            srt_path.to_str().unwrap(),
            "-i",
            ass_path.to_str().unwrap(),
            "-map",
            "0:v:0",
            "-map",
            "1:a:0",
            "-map",
            "2:0",
            "-map",
            "3:0",
            "-c:v",
            "libx264",
            "-preset",
            "ultrafast",
            "-c:a",
            "aac",
            "-c:s:0",
            "subrip",
            "-metadata:s:s:0",
            "language=eng",
            "-c:s:1",
            "ass",
            "-metadata:s:s:1",
            "language=spa",
            mkv_path.to_str().unwrap(),
        ])
        .status()
        .expect("Failed to invoke ffmpeg for test MKV fixture");
    assert!(status.success(), "FFmpeg MKV fixture creation failed");
    mkv_path
}

#[tokio::test]
async fn test_embedded_mkv_batch_mkvextract_and_ffmpeg_fallback() {
    use media_server_api::services::subtitle_service::{
        EmbeddedExtractMode, EmbeddedExtractStatus,
    };

    let harness = setup_subtitle_test().await;
    let mkv_path = build_multitrack_sub_mkv(&harness.test_dir, "odyssey_fixture.mkv");
    let streams = SubtitleService::probe_embedded_subtitles(&mkv_path).await;
    assert_eq!(
        streams.len(),
        2,
        "Expected 2 text subtitle streams in fixture"
    );
    let idx_srt = streams[0].index;
    let idx_ass = streams[1].index;

    let (stamp, short_hash) = SubtitleService::embedded_stamp_and_hash(&mkv_path).unwrap();

    // 1. Exercise MKVToolNix single-pass batch extraction (skipped only if host lacks mkvextract)
    if let Ok(status) = SubtitleService::extract_embedded_subtitle_target_with_wait(
        mkv_path.to_str().unwrap(),
        &stamp,
        idx_srt,
        &harness.cache_dir,
        None,
        EmbeddedExtractMode::ForceMkvExtract,
    )
    .await
    {
        assert!(matches!(status, EmbeddedExtractStatus::Ready(_)));
        let srt_vtt = fs::read_to_string(SubtitleService::embedded_vtt_cache_path(
            &harness.cache_dir,
            &short_hash,
            idx_srt,
        ))
        .unwrap();
        let ass_vtt = fs::read_to_string(SubtitleService::embedded_vtt_cache_path(
            &harness.cache_dir,
            &short_hash,
            idx_ass,
        ))
        .unwrap();
        assert_eq!(srt_vtt.matches("WEBVTT").count(), 1);
        assert!(srt_vtt.contains("English embedded cue"));
        assert_eq!(ass_vtt.matches("WEBVTT").count(), 1);
        assert!(ass_vtt.contains("Spanish ASS cue"));
    }

    // 2. Wipe cache and verify single-pass FFmpeg fallback produces identical clean VTT outputs
    let _ = fs::remove_dir_all(harness.cache_dir.join("subtitles"));
    let ffmpeg_status = SubtitleService::extract_embedded_subtitle_target_with_wait(
        mkv_path.to_str().unwrap(),
        &stamp,
        idx_srt,
        &harness.cache_dir,
        None,
        EmbeddedExtractMode::ForceFfmpeg,
    )
    .await
    .expect("Single-pass FFmpeg fallback extraction should succeed");
    assert!(matches!(ffmpeg_status, EmbeddedExtractStatus::Ready(_)));

    let srt_vtt = fs::read_to_string(SubtitleService::embedded_vtt_cache_path(
        &harness.cache_dir,
        &short_hash,
        idx_srt,
    ))
    .unwrap();
    let ass_vtt = fs::read_to_string(SubtitleService::embedded_vtt_cache_path(
        &harness.cache_dir,
        &short_hash,
        idx_ass,
    ))
    .unwrap();
    assert_eq!(srt_vtt.matches("WEBVTT").count(), 1);
    assert!(srt_vtt.contains("English embedded cue"));
    assert_eq!(ass_vtt.matches("WEBVTT").count(), 1);
    assert!(ass_vtt.contains("Spanish ASS cue"));
}

#[tokio::test]
async fn test_embedded_subtitle_nonblocking_in_progress_and_http_serving() {
    use media_server_api::services::subtitle_service::{
        EmbeddedExtractMode, EmbeddedExtractStatus,
    };
    use std::time::Duration;

    let harness = setup_subtitle_test().await;
    let mkv_path = build_multitrack_sub_mkv(&harness.test_dir, "singleflight_fixture.mkv");
    let streams = SubtitleService::probe_embedded_subtitles(&mkv_path).await;
    let idx_srt = streams[0].index;
    let (stamp, _) = SubtitleService::embedded_stamp_and_hash(&mkv_path).unwrap();

    // Instant timeout returns InProgress without aborting background extraction
    let initial = SubtitleService::extract_embedded_subtitle_target_with_wait(
        mkv_path.to_str().unwrap(),
        &format!("{}:nonblocking", stamp),
        idx_srt,
        &harness.cache_dir,
        Some(Duration::from_nanos(1)),
        EmbeddedExtractMode::Auto,
    )
    .await
    .unwrap();
    assert_eq!(initial, EmbeddedExtractStatus::InProgress);

    // Concurrent blocking call attaches cleanly to the same job and serves Ready
    let ready = SubtitleService::extract_embedded_subtitle_target_with_wait(
        mkv_path.to_str().unwrap(),
        &format!("{}:nonblocking", stamp),
        idx_srt,
        &harness.cache_dir,
        None,
        EmbeddedExtractMode::Auto,
    )
    .await
    .unwrap();
    assert!(matches!(ready, EmbeddedExtractStatus::Ready(_)));

    // HTTP endpoint serves extracted subtitle cleanly with single WEBVTT header
    let req = Request::builder()
        .method(Method::GET)
        .uri(format!(
            "/subtitles/embedded/singleflight_fixture.mkv/{}.vtt",
            idx_srt
        ))
        .body(Body::empty())
        .unwrap();
    let res = harness.app.clone().oneshot(req).await.unwrap();
    assert_eq!(res.status(), StatusCode::OK);
    let body =
        String::from_utf8(res.into_body().collect().await.unwrap().to_bytes().to_vec()).unwrap();
    assert_eq!(body.matches("WEBVTT").count(), 1);
    assert!(body.contains("English embedded cue"));
}

#[test]
fn test_is_forced_label_and_mark_default_track() {
    use media_server_api::models::subtitle::SubtitleTrack;

    assert!(SubtitleService::is_forced_label("movie_forced_en"));
    assert!(SubtitleService::is_forced_label("English Forced"));
    assert!(SubtitleService::is_forced_label("Signs & Songs"));
    assert!(SubtitleService::is_forced_label("eng.signs"));
    assert!(!SubtitleService::is_forced_label("enforced"));
    assert!(!SubtitleService::is_forced_label("designs"));
    assert!(!SubtitleService::is_forced_label("English (Local)"));

    let mut tracks = vec![
        SubtitleTrack {
            id: "es".to_string(),
            name: "es.srt".to_string(),
            src: "/subtitles/m.mkv/es.srt".to_string(),
            lang: "es".to_string(),
            label: "Spanish (Local)".to_string(),
            default: true,
            is_forced: false,
        },
        SubtitleTrack {
            id: "en-forced".to_string(),
            name: "m.en.forced.srt".to_string(),
            src: "/subtitles/m.mkv/m.en.forced.srt".to_string(),
            lang: "en".to_string(),
            label: "English - Forced (Local)".to_string(),
            default: true,
            is_forced: true,
        },
        SubtitleTrack {
            id: "en-full".to_string(),
            name: "m.en.srt".to_string(),
            src: "/subtitles/m.mkv/m.en.srt".to_string(),
            lang: "en".to_string(),
            label: "English (Local)".to_string(),
            default: false,
            is_forced: false,
        },
    ];
    SubtitleService::mark_default_track(&mut tracks);
    assert!(!tracks[0].default);
    assert!(!tracks[1].default);
    assert!(tracks[2].default);

    let mut forced_only = vec![
        tracks[1].clone(),
        SubtitleTrack {
            id: "und".to_string(),
            name: "und.vtt".to_string(),
            src: "/subtitles/embedded/m.mkv/2.vtt".to_string(),
            lang: "und".to_string(),
            label: "Subtitles (Embedded)".to_string(),
            default: true,
            is_forced: false,
        },
    ];
    SubtitleService::mark_default_track(&mut forced_only);
    assert!(forced_only.iter().all(|t| !t.default));
}

#[tokio::test]
async fn test_has_english_subtitles_ignores_forced_sidecar() {
    let dir = SubtitleTestDir::new("forced_sidecar");
    let roots = vec![dir.path().to_path_buf()];
    let cache_dir = dir.path().join("cache");
    fs::create_dir_all(&cache_dir).unwrap();

    let video_path = dir.path().join("Cinema.mkv");
    fs::write(&video_path, vec![0u8; 150 * 1024]).unwrap();

    let forced_sidecar = dir.path().join("Cinema.en.forced.srt");
    fs::write(
        &forced_sidecar,
        "1\n00:00:01,000 --> 00:00:03,000\nThis is a forced sign translation for the movie.\n",
    )
    .unwrap();

    let listed = SubtitleService::list_tracks(&video_path, "Cinema.mkv", &roots);
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].lang, "en");
    assert!(listed[0].is_forced);
    assert!(!listed[0].default);
    assert!(listed[0].label.contains("Forced (Local)"));

    assert!(
        !SubtitleService::has_english_subtitles(&video_path, "Cinema.mkv", &roots, &cache_dir)
            .await
    );
}

#[tokio::test]
async fn test_forced_embedded_disposition_and_und_not_promoted() {
    use sha2::{Digest, Sha256};

    let dir = SubtitleTestDir::new("forced_embed");
    let roots = vec![dir.path().to_path_buf()];
    let cache_dir = dir.path().join("cache");
    fs::create_dir_all(&cache_dir).unwrap();

    let forced_srt = dir.path().join("forced.srt");
    let full_srt = dir.path().join("full.srt");
    let und_srt = dir.path().join("und.srt");
    let mixed_mkv = dir.path().join("mixed_forced.mkv");
    let forced_only_mkv = dir.path().join("forced_only.mkv");

    fs::write(&forced_srt, "1\n00:00:00,200 --> 00:00:01,000\n[SIGN]\n").unwrap();
    fs::write(
        &full_srt,
        "1\n00:00:00,200 --> 00:00:01,000\nFull English line\n",
    )
    .unwrap();
    fs::write(&und_srt, "1\n00:00:00,200 --> 00:00:01,000\nUnknown line\n").unwrap();

    let status_mixed = std::process::Command::new("ffmpeg")
        .args([
            "-y",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "testsrc=duration=1:size=160x120:rate=24",
            "-i",
            forced_srt.to_str().unwrap(),
            "-i",
            full_srt.to_str().unwrap(),
            "-i",
            und_srt.to_str().unwrap(),
            "-map",
            "0:v:0",
            "-map",
            "1:0",
            "-map",
            "2:0",
            "-map",
            "3:0",
            "-c:v",
            "libx264",
            "-preset",
            "ultrafast",
            "-c:s:0",
            "subrip",
            "-metadata:s:s:0",
            "language=eng",
            "-disposition:s:0",
            "forced",
            "-c:s:1",
            "subrip",
            "-metadata:s:s:1",
            "language=eng",
            "-metadata:s:s:1",
            "title=Full English",
            "-c:s:2",
            "subrip",
            "-metadata:s:s:2",
            "language=und",
            mixed_mkv.to_str().unwrap(),
        ])
        .status()
        .expect("Failed to invoke ffmpeg for mixed forced MKV fixture");
    assert!(status_mixed.success());

    let probed = SubtitleService::probe_embedded_subtitles(&mixed_mkv).await;
    assert_eq!(probed.len(), 3);
    assert!(probed[0].is_forced);
    assert!(!probed[1].is_forced);
    assert!(!probed[2].is_forced);

    let tracks = SubtitleService::list_tracks_async(
        &mixed_mkv,
        "mixed_forced.mkv",
        &roots,
        &cache_dir,
        Some("Mixed"),
    )
    .await;
    assert_eq!(tracks.len(), 3);
    assert!(tracks[0].is_forced);
    assert!(!tracks[0].default);
    assert!(tracks[0].label.contains("Forced"));
    assert!(!tracks[1].is_forced);
    assert!(tracks[1].default);
    assert_eq!(tracks[2].lang, "und");
    assert!(!tracks[2].default);

    // Build MKV with only a forced English track + an undetermined track.
    let status_only = std::process::Command::new("ffmpeg")
        .args([
            "-y",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "testsrc=duration=1:size=160x120:rate=24",
            "-i",
            forced_srt.to_str().unwrap(),
            "-i",
            und_srt.to_str().unwrap(),
            "-map",
            "0:v:0",
            "-map",
            "1:0",
            "-map",
            "2:0",
            "-c:v",
            "libx264",
            "-preset",
            "ultrafast",
            "-c:s:0",
            "subrip",
            "-metadata:s:s:0",
            "language=eng",
            "-metadata:s:s:0",
            "title=Signs & Songs",
            "-c:s:1",
            "subrip",
            "-metadata:s:s:1",
            "language=und",
            forced_only_mkv.to_str().unwrap(),
        ])
        .status()
        .expect("Failed to invoke ffmpeg for forced-only MKV fixture");
    assert!(status_only.success());

    // Add negative-match marker so list_tracks_async does not hit OpenSubtitles.
    let meta = fs::metadata(&forced_only_mkv).unwrap();
    let path_str = forced_only_mkv.to_string_lossy();
    let clean_path = path_str.strip_prefix(r"\\?\").unwrap_or(&path_str);
    let stamp = format!("{}:{}", clean_path, meta.len());
    let mut hasher = Sha256::new();
    hasher.update(stamp.as_bytes());
    let short_hash = &hex::encode(hasher.finalize())[..16];
    let online_dir = cache_dir.join("subtitles").join("online");
    fs::create_dir_all(&online_dir).unwrap();
    fs::write(
        online_dir.join(format!("{}.nomatch", short_hash)),
        b"no_match",
    )
    .unwrap();

    assert!(
        !SubtitleService::has_english_subtitles(
            &forced_only_mkv,
            "forced_only.mkv",
            &roots,
            &cache_dir
        )
        .await
    );

    let forced_only_tracks = SubtitleService::list_tracks_async(
        &forced_only_mkv,
        "forced_only.mkv",
        &roots,
        &cache_dir,
        Some("Forced Only"),
    )
    .await;
    assert_eq!(forced_only_tracks.len(), 2);
    assert!(forced_only_tracks[0].is_forced);
    assert!(forced_only_tracks[0].label.contains("Forced"));
    assert_eq!(forced_only_tracks[1].lang, "und");
    assert!(forced_only_tracks.iter().all(|t| !t.default));
}
