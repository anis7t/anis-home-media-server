use media_server_api::services::chunk_transcode::{
    ChunkTranscodeService, SEGMENTS_PER_CHUNK_STRIDE,
};
use std::fs;
use std::sync::atomic::{AtomicUsize, Ordering};

static TEST_COUNTER: AtomicUsize = AtomicUsize::new(0);

#[test]
fn test_plan_chunks_empty_or_zero() {
    assert!(ChunkTranscodeService::plan_chunks(0.0, 60.0).is_empty());
    assert!(ChunkTranscodeService::plan_chunks(-10.0, 60.0).is_empty());
}

#[test]
fn test_plan_chunks_stride_and_boundary_invariants() {
    let duration = 185.0; // 3 full 60s chunks + one 5s chunk
    let chunks = ChunkTranscodeService::plan_chunks(duration, 60.0);

    assert_eq!(chunks.len(), 4);

    // Verify chunk 0
    assert_eq!(chunks[0].chunk_id, 0);
    assert_eq!(chunks[0].start_time, 0.0);
    assert_eq!(chunks[0].duration, 60.0);
    assert_eq!(chunks[0].start_seg, 0);
    assert_eq!(chunks[0].expected_segs, 15); // 60 / 4

    // Verify chunk 1
    assert_eq!(chunks[1].chunk_id, 1);
    assert_eq!(chunks[1].start_time, 60.0);
    assert_eq!(chunks[1].duration, 60.0);
    assert_eq!(chunks[1].start_seg, 32); // 1 * 32
    assert_eq!(chunks[1].expected_segs, 15);

    // Verify chunk 2
    assert_eq!(chunks[2].chunk_id, 2);
    assert_eq!(chunks[2].start_time, 120.0);
    assert_eq!(chunks[2].duration, 60.0);
    assert_eq!(chunks[2].start_seg, 64); // 2 * 32
    assert_eq!(chunks[2].expected_segs, 15);

    // Verify chunk 3
    assert_eq!(chunks[3].chunk_id, 3);
    assert_eq!(chunks[3].start_time, 180.0);
    assert_eq!(chunks[3].duration, 5.0);
    assert_eq!(chunks[3].start_seg, 96); // 3 * 32
    assert_eq!(chunks[3].expected_segs, 1); // round(5 / 4)

    // Stride monotonicity
    for (i, chunk) in chunks.iter().enumerate() {
        assert_eq!(chunk.start_seg, i * SEGMENTS_PER_CHUNK_STRIDE);
    }
}

#[test]
fn test_plan_chunks_drops_zero_frame_float_residue() {
    // 600.0000000000002 should NOT emit an 11th chunk of 2e-13s
    let duration = 600.0000000000002;
    let chunks = ChunkTranscodeService::plan_chunks(duration, 60.0);
    assert_eq!(chunks.len(), 10);
    assert_eq!(chunks[9].start_time, 540.0);
    assert_eq!(chunks[9].duration, 60.0);
}

#[test]
fn test_update_master_playlist_discontinuities_and_healing() {
    let count = TEST_COUNTER.fetch_add(1, Ordering::SeqCst);
    let hls_dir =
        std::env::temp_dir().join(format!("rust_chunk_test_{}_{}", std::process::id(), count));
    let _ = fs::remove_dir_all(&hls_dir);
    fs::create_dir_all(&hls_dir).unwrap();
    let playlist_path = hls_dir.join("playlist.m3u8");

    // Create dummy segment files on disk
    // Chunk 0: segment_000000.ts, segment_000001.ts
    // Chunk 1: segment_000032.ts, segment_000033.ts
    fs::write(hls_dir.join("segment_000000.ts"), b"data0").unwrap();
    fs::write(hls_dir.join("segment_000001.ts"), b"data1").unwrap();
    fs::write(hls_dir.join("segment_000032.ts"), b"data32").unwrap();
    fs::write(hls_dir.join("segment_000033.ts"), b"data33").unwrap();

    // Create chunk playlist with custom durations
    let chunk0_pl =
        "#EXTM3U\n#EXTINF:4.123456,\nsegment_000000.ts\n#EXTINF:3.876544,\nsegment_000001.ts\n";
    fs::write(hls_dir.join("chunk_0.m3u8"), chunk0_pl).unwrap();

    let chunk1_pl =
        "#EXTM3U\n#EXTINF:4.000000,\nsegment_000032.ts\n#EXTINF:4.000000,\nsegment_000033.ts\n";
    fs::write(hls_dir.join("chunk_1.m3u8"), chunk1_pl).unwrap();

    // 1. Partial update (in progress)
    let encoded_sec =
        ChunkTranscodeService::update_master_playlist(&hls_dir, &playlist_path, 120.0, false)
            .unwrap();

    assert!(encoded_sec > 15.0);
    let content = fs::read_to_string(&playlist_path).unwrap();
    assert!(content.contains("#EXT-X-PLAYLIST-TYPE:EVENT"));
    assert!(content.contains("#EXT-X-START:TIME-OFFSET=0"));
    assert!(content.contains("#EXT-X-INDEPENDENT-SEGMENTS"));
    assert!(!content.contains("#EXT-X-ENDLIST"));

    // Verify #EXT-X-DISCONTINUITY is placed right before chunk 1's start segment (segment_000032.ts)
    let disc_pos = content
        .find("#EXT-X-DISCONTINUITY")
        .expect("must contain discontinuity");
    let seg32_pos = content
        .find("segment_000032.ts")
        .expect("must contain segment_000032.ts");
    assert!(disc_pos < seg32_pos);

    // 2. Complete update (finished)
    let final_sec =
        ChunkTranscodeService::update_master_playlist(&hls_dir, &playlist_path, 120.0, true)
            .unwrap();

    assert_eq!(final_sec, encoded_sec);
    let final_content = fs::read_to_string(&playlist_path).unwrap();
    assert!(!final_content.contains("#EXT-X-PLAYLIST-TYPE:EVENT"));
    assert!(!final_content.contains("#EXT-X-START:TIME-OFFSET=0"));
    assert!(final_content.contains("#EXT-X-ENDLIST"));

    // Verify .seg_layout marker was stamped
    let marker_path = hls_dir.join(".seg_layout");
    assert!(marker_path.is_file());
    assert_eq!(fs::read_to_string(marker_path).unwrap(), "stride32");

    let _ = fs::remove_dir_all(&hls_dir);
}

#[test]
fn test_parse_job_mode_and_qualities() {
    // Defaults
    assert_eq!(
        ChunkTranscodeService::parse_job_mode("hls"),
        ("hls".into(), Some(1080), "1080p".into())
    );
    assert_eq!(
        ChunkTranscodeService::parse_job_mode(""),
        ("hls".into(), Some(1080), "1080p".into())
    );

    // Explicit quality tiers
    assert_eq!(
        ChunkTranscodeService::parse_job_mode("hls:1080p"),
        ("hls".into(), Some(1080), "1080p".into())
    );
    assert_eq!(
        ChunkTranscodeService::parse_job_mode("hls:720p"),
        ("hls".into(), Some(720), "720p".into())
    );
    assert_eq!(
        ChunkTranscodeService::parse_job_mode("hls:480p"),
        ("hls".into(), Some(1080), "1080p".into())
    );
    assert_eq!(
        ChunkTranscodeService::parse_job_mode("hls:360p"),
        ("hls".into(), Some(1080), "1080p".into())
    );
    assert_eq!(
        ChunkTranscodeService::parse_job_mode("hls:1440p"),
        ("hls".into(), Some(1440), "1440p".into())
    );
    assert_eq!(
        ChunkTranscodeService::parse_job_mode("hls:2k"),
        ("hls".into(), Some(1440), "1440p".into())
    );
    assert_eq!(
        ChunkTranscodeService::parse_job_mode("hls:2160p"),
        ("hls".into(), Some(2160), "2160p".into())
    );
    assert_eq!(
        ChunkTranscodeService::parse_job_mode("hls:4k"),
        ("hls".into(), Some(2160), "2160p".into())
    );

    // Direct and compat modes
    assert_eq!(
        ChunkTranscodeService::parse_job_mode("direct"),
        ("direct".into(), None, "source".into())
    );
    assert_eq!(
        ChunkTranscodeService::parse_job_mode("compat"),
        ("compat".into(), Some(1080), "1080p".into())
    );

    // Quality validator and normalizer
    assert!(ChunkTranscodeService::is_quality_string("1080p"));
    assert!(ChunkTranscodeService::is_quality_string("720p"));
    assert!(ChunkTranscodeService::is_quality_string("4k"));
    assert!(ChunkTranscodeService::is_quality_string("2K"));
    assert!(!ChunkTranscodeService::is_quality_string("480p"));
    assert!(!ChunkTranscodeService::is_quality_string("360p"));
    assert!(!ChunkTranscodeService::is_quality_string("invalid_quality"));
    assert!(!ChunkTranscodeService::is_quality_string("movie.mkv"));
}

#[test]
fn test_update_master_playlist_fmp4_discontinuities_and_maps() {
    let count = TEST_COUNTER.fetch_add(1, Ordering::SeqCst);
    let hls_dir =
        std::env::temp_dir().join(format!("rust_fmp4_test_{}_{}", std::process::id(), count));
    let _ = fs::remove_dir_all(&hls_dir);
    fs::create_dir_all(&hls_dir).unwrap();
    let playlist_path = hls_dir.join("playlist.m3u8");

    // Create dummy fMP4 segment files and init files on disk
    // Chunk 0: init_chunk_0.mp4, segment_000000.m4s, segment_000001.m4s
    // Chunk 1: init_chunk_1.mp4 (different header), segment_000032.m4s, segment_000033.m4s
    // Chunk 2: init_chunk_2.mp4 (identical to init_chunk_1), segment_000064.m4s
    fs::write(hls_dir.join("init_chunk_0.mp4"), b"ftypisom0").unwrap();
    fs::write(hls_dir.join("segment_000000.m4s"), b"moof0").unwrap();
    fs::write(hls_dir.join("segment_000001.m4s"), b"moof1").unwrap();

    fs::write(hls_dir.join("init_chunk_1.mp4"), b"ftypisom1").unwrap();
    fs::write(hls_dir.join("segment_000032.m4s"), b"moof32").unwrap();
    fs::write(hls_dir.join("segment_000033.m4s"), b"moof33").unwrap();

    fs::write(hls_dir.join("init_chunk_2.mp4"), b"ftypisom1").unwrap();
    fs::write(hls_dir.join("segment_000064.m4s"), b"moof64").unwrap();

    // Create chunk playlists with custom durations
    let chunk0_pl = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-MAP:URI=\"init_chunk_0.mp4\"\n#EXTINF:4.000000,\nsegment_000000.m4s\n#EXTINF:4.000000,\nsegment_000001.m4s\n";
    fs::write(hls_dir.join("chunk_0.m3u8"), chunk0_pl).unwrap();

    let chunk1_pl = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-MAP:URI=\"init_chunk_1.mp4\"\n#EXTINF:4.000000,\nsegment_000032.m4s\n#EXTINF:4.000000,\nsegment_000033.m4s\n";
    fs::write(hls_dir.join("chunk_1.m3u8"), chunk1_pl).unwrap();

    let chunk2_pl = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-MAP:URI=\"init_chunk_2.mp4\"\n#EXTINF:4.000000,\nsegment_000064.m4s\n";
    fs::write(hls_dir.join("chunk_2.m3u8"), chunk2_pl).unwrap();

    // Verify chunk_output_ok for fMP4
    let chunk0 = media_server_api::services::chunk_transcode::TranscodeChunk {
        chunk_id: 0,
        start_time: 0.0,
        duration: 8.0,
        start_seg: 0,
        expected_segs: 2,
    };
    assert!(ChunkTranscodeService::chunk_output_ok(&hls_dir, &chunk0));

    // Update master playlist
    let encoded_sec =
        ChunkTranscodeService::update_master_playlist(&hls_dir, &playlist_path, 180.0, true)
            .unwrap();

    assert_eq!(encoded_sec, 20.0);
    let content = fs::read_to_string(&playlist_path).unwrap();

    // Must be version 7 for fMP4
    assert!(content.contains("#EXT-X-VERSION:7"));
    assert!(content.contains("#EXT-X-MAP:URI=\"init_chunk_0.mp4\""));
    assert!(
        content.contains("#EXT-X-MAP:URI=\"init_chunk_1.mp4\""),
        "heterogeneous init_chunk_1.mp4 must emit its own EXT-X-MAP"
    );
    assert!(
        !content.contains("init_chunk_2.mp4"),
        "identical init_chunk_2.mp4 must be deduplicated"
    );
    assert!(!content.contains("#EXT-X-DISCONTINUITY"));
    assert!(content.contains("#EXT-X-ENDLIST"));

    // Verify ordering: init_chunk_0 before seg 0, init_chunk_1 between seg 1 and seg 32
    let map0_pos = content
        .find("init_chunk_0.mp4")
        .expect("must have init_chunk_0");
    let seg0_pos = content
        .find("segment_000000.m4s")
        .expect("must have segment 0");
    let map1_pos = content
        .find("init_chunk_1.mp4")
        .expect("must have init_chunk_1");
    let seg32_pos = content
        .find("segment_000032.m4s")
        .expect("must have segment 32");
    assert!(map0_pos < seg0_pos);
    assert!(seg0_pos < map1_pos);
    assert!(map1_pos < seg32_pos);

    let _ = fs::remove_dir_all(&hls_dir);
}

fn build_mp4_box(btype: &[u8; 4], payload: &[u8]) -> Vec<u8> {
    let size = (8 + payload.len()) as u32;
    let mut out = Vec::with_capacity(size as usize);
    out.extend_from_slice(&size.to_be_bytes());
    out.extend_from_slice(btype);
    out.extend_from_slice(payload);
    out
}

fn build_test_init_mp4(tracks: &[(u32, u32)]) -> Vec<u8> {
    let mut traks = Vec::new();
    for &(track_id, timescale) in tracks {
        // tkhd v0: version/flags(4) + ctime(4) + mtime(4) + track_id(4) + ...
        let mut tkhd_payload = vec![0u8; 84];
        tkhd_payload[12..16].copy_from_slice(&track_id.to_be_bytes());
        let tkhd = build_mp4_box(b"tkhd", &tkhd_payload);

        // mdhd v0: version/flags(4) + ctime(4) + mtime(4) + timescale(4) + ...
        let mut mdhd_payload = vec![0u8; 24];
        mdhd_payload[12..16].copy_from_slice(&timescale.to_be_bytes());
        let mdhd = build_mp4_box(b"mdhd", &mdhd_payload);
        let mdia = build_mp4_box(b"mdia", &mdhd);

        let mut trak_body = tkhd;
        trak_body.extend_from_slice(&mdia);
        traks.extend_from_slice(&build_mp4_box(b"trak", &trak_body));
    }
    build_mp4_box(b"moov", &traks)
}

fn build_test_m4s_segment(video_tfdt: u64, audio_tfdt: u64) -> Vec<u8> {
    let mut moof_body = Vec::new();
    for (tid, tfdt_val) in [(1u32, video_tfdt), (2u32, audio_tfdt)] {
        let mut tfhd_payload = vec![0u8; 8];
        tfhd_payload[4..8].copy_from_slice(&tid.to_be_bytes());
        let tfhd = build_mp4_box(b"tfhd", &tfhd_payload);

        // tfdt v1: version(1) + flags(3) + baseMediaDecodeTime(8)
        let mut tfdt_payload = vec![0u8; 12];
        tfdt_payload[0] = 1;
        tfdt_payload[4..12].copy_from_slice(&tfdt_val.to_be_bytes());
        let tfdt = build_mp4_box(b"tfdt", &tfdt_payload);

        let mut traf_body = tfhd;
        traf_body.extend_from_slice(&tfdt);
        moof_body.extend_from_slice(&build_mp4_box(b"traf", &traf_body));
    }
    build_mp4_box(b"moof", &moof_body)
}

fn read_test_m4s_tfdts(data: &[u8]) -> Vec<(u32, u64)> {
    let mut out = Vec::new();
    let mut pos = 0;
    while let Some(rel) = data[pos..].windows(4).position(|w| w == b"traf") {
        let traf_pos = pos + rel;
        let tfhd_pos = traf_pos
            + data[traf_pos..]
                .windows(4)
                .position(|w| w == b"tfhd")
                .unwrap();
        let tfdt_pos = traf_pos
            + data[traf_pos..]
                .windows(4)
                .position(|w| w == b"tfdt")
                .unwrap();
        let tid = u32::from_be_bytes(data[tfhd_pos + 8..tfhd_pos + 12].try_into().unwrap());
        let val = u64::from_be_bytes(data[tfdt_pos + 8..tfdt_pos + 16].try_into().unwrap());
        out.push((tid, val));
        pos = traf_pos + 4;
    }
    out
}

#[test]
fn test_stamp_and_repair_tfdt_uses_real_24000_mdhd_timescale() {
    let count = TEST_COUNTER.fetch_add(1, Ordering::SeqCst);
    let hls_dir = std::env::temp_dir().join(format!(
        "rust_tfdt_24k_test_{}_{}",
        std::process::id(),
        count
    ));
    let _ = fs::remove_dir_all(&hls_dir);
    fs::create_dir_all(&hls_dir).unwrap();

    // 23.976fps fMP4 init: track 1 = 24000, track 2 = 48000
    let init_bytes = build_test_init_mp4(&[(1, 24000), (2, 48000)]);
    let init_path = hls_dir.join("init_chunk_0.mp4");
    fs::write(&init_path, &init_bytes).unwrap();

    let parsed = ChunkTranscodeService::read_track_timescales(&init_path);
    assert_eq!(parsed.get(&1), Some(&24000));
    assert_eq!(parsed.get(&2), Some(&48000));

    // 1. Fresh chunk 2 (start_time = 120s): video starts near 0, audio already at 120s (-output_ts_offset)
    let seg64 = hls_dir.join("segment_000064.m4s");
    fs::write(&seg64, build_test_m4s_segment(512, 120 * 48000)).unwrap();

    let stamped = ChunkTranscodeService::stamp_chunk_segments_tfdt(&hls_dir, 2, 120.0, 64).unwrap();
    assert_eq!(stamped, 1);

    let tfdts = read_test_m4s_tfdts(&fs::read(&seg64).unwrap());
    assert_eq!(tfdts, vec![(1, 512 + 120 * 24000), (2, 120 * 48000)]);

    // 2. Legacy broken segment (chunk 2 stamped with hardcoded 12288 on a 24000-timescale track)
    let seg65 = hls_dir.join("segment_000065.m4s");
    fs::write(
        &seg65,
        build_test_m4s_segment(120 * 12288 + 96000, 124 * 48000),
    )
    .unwrap();

    let repaired = ChunkTranscodeService::repair_cached_video_tfdt(&hls_dir).unwrap();
    assert_eq!(
        repaired, 1,
        "only legacy 12288-stamped seg65 should be repaired"
    );

    let repaired_tfdts = read_test_m4s_tfdts(&fs::read(&seg65).unwrap());
    assert_eq!(
        repaired_tfdts,
        vec![(1, 120 * 24000 + 96000), (2, 124 * 48000)]
    );

    // 3. Idempotent: running repair a second time changes 0 segments
    let repaired_again = ChunkTranscodeService::repair_cached_video_tfdt(&hls_dir).unwrap();
    assert_eq!(repaired_again, 0);

    let _ = fs::remove_dir_all(&hls_dir);
}

#[test]
fn test_fmp4_real_ffmpeg_chunk_generation_and_probe() {
    let count = TEST_COUNTER.fetch_add(1, Ordering::SeqCst);
    let hls_dir = std::env::temp_dir().join(format!(
        "rust_ffmpeg_fmp4_test_{}_{}",
        std::process::id(),
        count
    ));
    let _ = fs::remove_dir_all(&hls_dir);
    fs::create_dir_all(&hls_dir).unwrap();

    // Render a real 2.0s fMP4 test chunk with FFmpeg
    let mut cmd = std::process::Command::new("ffmpeg");
    cmd.current_dir(&hls_dir);
    cmd.args([
        "-hide_banner",
        "-y",
        "-f",
        "lavfi",
        "-i",
        "color=c=purple:s=640x360:d=2",
        "-f",
        "lavfi",
        "-i",
        "anullsrc=r=44100:cl=stereo",
        "-t",
        "2",
        "-c:v",
        "libx264",
        "-preset",
        "ultrafast",
        "-c:a",
        "aac",
        "-f",
        "hls",
        "-hls_time",
        "2",
        "-hls_segment_type",
        "fmp4",
        "-hls_fmp4_init_filename",
        "init_chunk_0.mp4",
        "-hls_segment_filename",
        "segment_%06d.m4s",
        "chunk_0.m3u8",
    ]);

    let output = cmd.output().expect("ffmpeg must execute");
    assert!(
        output.status.success(),
        "ffmpeg command failed: {:?}",
        String::from_utf8_lossy(&output.stderr)
    );

    // Verify files on disk
    let init_path = hls_dir.join("init_chunk_0.mp4");
    let seg_path = hls_dir.join("segment_000000.m4s");
    let chunk_pl_path = hls_dir.join("chunk_0.m3u8");

    assert!(init_path.is_file(), "init_chunk_0.mp4 must exist");
    assert!(seg_path.is_file(), "segment_000000.m4s must exist");
    assert!(chunk_pl_path.is_file(), "chunk_0.m3u8 must exist");

    assert!(fs::metadata(&init_path).unwrap().len() > 0);
    assert!(fs::metadata(&seg_path).unwrap().len() > 0);

    // Verify chunk_output_ok returns true
    let chunk = media_server_api::services::chunk_transcode::TranscodeChunk {
        chunk_id: 0,
        start_time: 0.0,
        duration: 2.0,
        start_seg: 0,
        expected_segs: 1,
    };
    assert!(ChunkTranscodeService::chunk_output_ok(&hls_dir, &chunk));

    let _ = fs::remove_dir_all(&hls_dir);
}

#[test]
fn test_completed_fmp4_playlist_omits_ext_x_start() {
    let count = TEST_COUNTER.fetch_add(1, Ordering::SeqCst);
    let hls_dir = std::env::temp_dir().join(format!(
        "rust_chunk_test_fmp4_{}_{}",
        std::process::id(),
        count
    ));
    let _ = fs::remove_dir_all(&hls_dir);
    fs::create_dir_all(&hls_dir).unwrap();
    let playlist_path = hls_dir.join("playlist.m3u8");

    // Create dummy fmp4 segments
    fs::write(hls_dir.join("segment_000000.m4s"), b"data0").unwrap();
    fs::write(hls_dir.join("segment_000001.m4s"), b"data1").unwrap();
    fs::write(hls_dir.join("init_chunk_0.mp4"), b"init0").unwrap();

    // 1. In progress transcode: MUST include #EXT-X-START:TIME-OFFSET=0 and #EXT-X-PLAYLIST-TYPE:EVENT
    ChunkTranscodeService::update_master_playlist(&hls_dir, &playlist_path, 60.0, false).unwrap();
    let in_progress = fs::read_to_string(&playlist_path).unwrap();
    assert!(in_progress.contains("#EXT-X-START:TIME-OFFSET=0"));
    assert!(in_progress.contains("#EXT-X-PLAYLIST-TYPE:EVENT"));
    assert!(!in_progress.contains("#EXT-X-ENDLIST"));

    // 2. Completed transcode: MUST omit #EXT-X-START:TIME-OFFSET=0 and #EXT-X-PLAYLIST-TYPE:EVENT, MUST have #EXT-X-ENDLIST
    ChunkTranscodeService::update_master_playlist(&hls_dir, &playlist_path, 60.0, true).unwrap();
    let completed = fs::read_to_string(&playlist_path).unwrap();
    assert!(!completed.contains("#EXT-X-START:TIME-OFFSET=0"));
    assert!(!completed.contains("#EXT-X-PLAYLIST-TYPE:EVENT"));
    assert!(completed.contains("#EXT-X-ENDLIST"));

    let _ = fs::remove_dir_all(&hls_dir);
}

#[test]
fn test_repair_init_chunk_elst_removes_duplicate_chunk_offset_idempotently() {
    let count = TEST_COUNTER.fetch_add(1, Ordering::SeqCst);
    let hls_dir =
        std::env::temp_dir().join(format!("rust_chunk_elst_{}_{}", std::process::id(), count));
    let _ = fs::remove_dir_all(&hls_dir);
    fs::create_dir_all(&hls_dir).unwrap();

    fn mp4_box(btype: &[u8; 4], payload: &[u8]) -> Vec<u8> {
        let len = (8 + payload.len()) as u32;
        let mut out = Vec::with_capacity(len as usize);
        out.extend_from_slice(&len.to_be_bytes());
        out.extend_from_slice(btype);
        out.extend_from_slice(payload);
        out
    }

    // Minimal mvhd (ver=0, timescale=48000 at payload+12)
    let mut mvhd_payload = vec![0u8; 96];
    mvhd_payload[12..16].copy_from_slice(&48000u32.to_be_bytes());

    // elst v0 with 2 entries:
    //   entry 0: segment_duration=2882002 (60s * 48000 + 2002 A/V frame offset), media_time=-1
    //   entry 1: segment_duration=0, media_time=1001
    let mut elst_payload = Vec::new();
    elst_payload.extend_from_slice(&0u32.to_be_bytes()); // version + flags
    elst_payload.extend_from_slice(&2u32.to_be_bytes()); // entry_count
    elst_payload.extend_from_slice(&2882002u32.to_be_bytes());
    elst_payload.extend_from_slice(&(-1i32).to_be_bytes());
    elst_payload.extend_from_slice(&1u32.to_be_bytes());
    elst_payload.extend_from_slice(&0u32.to_be_bytes());
    elst_payload.extend_from_slice(&1001i32.to_be_bytes());
    elst_payload.extend_from_slice(&1u32.to_be_bytes());

    let edts = mp4_box(b"edts", &mp4_box(b"elst", &elst_payload));
    let trak = mp4_box(b"trak", &edts);
    let mut moov_payload = mp4_box(b"mvhd", &mvhd_payload);
    moov_payload.extend_from_slice(&trak);
    let init_bytes = mp4_box(b"moov", &moov_payload);

    let init_path = hls_dir.join("init_chunk_1.mp4");
    fs::write(&init_path, &init_bytes).unwrap();

    // First pass strips 60s * 48000 = 2880000, leaving only 2002 frame sync offset
    let changed = ChunkTranscodeService::repair_init_chunk_elst(&hls_dir, 1, 60.0).unwrap();
    assert!(changed);

    let after = fs::read(&init_path).unwrap();
    let elst_pos = after.windows(4).position(|w| w == b"elst").unwrap();
    let remaining_dur = u32::from_be_bytes([
        after[elst_pos + 12],
        after[elst_pos + 13],
        after[elst_pos + 14],
        after[elst_pos + 15],
    ]);
    assert_eq!(remaining_dur, 2002);

    // Second pass is idempotent
    let changed_again = ChunkTranscodeService::repair_init_chunk_elst(&hls_dir, 1, 60.0).unwrap();
    assert!(!changed_again);

    let _ = fs::remove_dir_all(&hls_dir);
}

#[test]
fn test_chunk_output_ok_rejects_truncated_full_chunks() {
    let count = TEST_COUNTER.fetch_add(1, Ordering::SeqCst);
    let hls_dir =
        std::env::temp_dir().join(format!("rust_chunk_yield_{}_{}", std::process::id(), count));
    let _ = fs::remove_dir_all(&hls_dir);
    fs::create_dir_all(&hls_dir).unwrap();
    fs::write(hls_dir.join("init_chunk_0.mp4"), b"init0").unwrap();
    fs::write(hls_dir.join("segment_000000.m4s"), b"seg0").unwrap();

    // Truncated 45s out of 60s planned chunk must be rejected (would cause 15s subtitle drift)
    fs::write(
        hls_dir.join("chunk_0.m3u8"),
        "#EXTM3U\n#EXTINF:45.000000,\nsegment_000000.m4s\n",
    )
    .unwrap();
    let full_chunk = media_server_api::services::chunk_transcode::TranscodeChunk {
        chunk_id: 0,
        start_time: 0.0,
        duration: 60.0,
        start_seg: 0,
        expected_segs: 15,
    };
    assert!(!ChunkTranscodeService::chunk_output_ok(
        &hls_dir,
        &full_chunk
    ));

    // Nearly complete 59.93s out of 60s chunk passes
    fs::write(
        hls_dir.join("chunk_0.m3u8"),
        "#EXTM3U\n#EXTINF:59.934900,\nsegment_000000.m4s\n",
    )
    .unwrap();
    assert!(ChunkTranscodeService::chunk_output_ok(
        &hls_dir,
        &full_chunk
    ));

    let _ = fs::remove_dir_all(&hls_dir);
}

#[test]
fn test_repair_cached_video_tfdt_handles_unstamped_video_and_audio_segments() {
    let count = TEST_COUNTER.fetch_add(1, Ordering::SeqCst);
    let hls_dir = std::env::temp_dir().join(format!(
        "rust_tfdt_unstamped_{}_{}",
        std::process::id(),
        count
    ));
    let _ = fs::remove_dir_all(&hls_dir);
    fs::create_dir_all(&hls_dir).unwrap();

    fs::write(
        hls_dir.join("init_chunk_0.mp4"),
        build_test_init_mp4(&[(1, 24000), (2, 48000)]),
    )
    .unwrap();

    // Case A: Chunk 1 (start=60s) late segment (>54s local) completely unstamped on both tracks
    let seg46 = hls_dir.join("segment_000046.m4s");
    fs::write(&seg46, build_test_m4s_segment(56 * 24000, 56 * 48000)).unwrap();

    // Case B: Chunk 2 (start=120s) segment where audio has +120s (176s) but video is unstamped (56s < wrong_offset)
    let seg78 = hls_dir.join("segment_000078.m4s");
    fs::write(&seg78, build_test_m4s_segment(56 * 24000, 176 * 48000)).unwrap();

    // Case C: Chunk 1 segment at 32.5s raw (> 60*12288 ticks) where audio has +60s (92.5s) but video is unstamped
    let seg40 = hls_dir.join("segment_000040.m4s");
    fs::write(&seg40, build_test_m4s_segment(32 * 24000, 92 * 48000)).unwrap();

    let repaired = ChunkTranscodeService::repair_cached_video_tfdt(&hls_dir).unwrap();
    assert_eq!(repaired, 3);

    assert_eq!(
        read_test_m4s_tfdts(&fs::read(&seg46).unwrap()),
        vec![(1, 116 * 24000), (2, 116 * 48000)]
    );
    assert_eq!(
        read_test_m4s_tfdts(&fs::read(&seg78).unwrap()),
        vec![(1, 176 * 24000), (2, 176 * 48000)]
    );
    assert_eq!(
        read_test_m4s_tfdts(&fs::read(&seg40).unwrap()),
        vec![(1, 92 * 24000), (2, 92 * 48000)]
    );

    // Must remain strictly idempotent on re-run
    assert_eq!(
        ChunkTranscodeService::repair_cached_video_tfdt(&hls_dir).unwrap(),
        0
    );

    let _ = fs::remove_dir_all(&hls_dir);
}
