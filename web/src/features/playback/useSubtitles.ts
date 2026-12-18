import { useEffect, useRef, useState, useCallback, type RefObject } from 'react';

export interface SubtitleTrack {
  id?: string;
  name?: string;
  label: string;
  lang: string;
  src: string;
  default?: boolean;
  is_forced?: boolean;
}

export type SubtitleVerticalPos = 'lowered' | 'bottom' | 'raised' | 'middle' | 'top';

export interface SubtitlePrefs {
  enabled: boolean;
  trackIndex: number;
  color: string;
  bgOpacity: string;
  size: string;
  align: 'center' | 'left' | 'right';
  pos: number;
  verticalPos: SubtitleVerticalPos;
  offset: number;
}

export interface UseSubtitlesOptions {
  videoEl?: HTMLVideoElement | null;
  controlsVisible?: boolean;
  isPipActive?: boolean;
}

const SUB_KEY = 'media_sub_settings';
const SUB_TRACK_MAP_KEY = 'media_sub_track_by_file';
export const DEFAULT_SUB_SIZE = 'clamp(22px, 2.8vw, 36px)';

const VALID_VERTICAL_POS: ReadonlySet<string> = new Set<SubtitleVerticalPos>([
  'lowered',
  'bottom',
  'raised',
  'middle',
  'top',
]);

const VALID_ALIGN: ReadonlySet<string> = new Set(['center', 'left', 'right']);

export const SUB_SIZE_MAP: Record<string, string> = {
  '75%': 'clamp(17px, 2.1vw, 27px)',
  '100%': 'clamp(22px, 2.8vw, 36px)',
  '125%': 'clamp(28px, 3.5vw, 45px)',
  '150%': 'clamp(33px, 4.2vw, 54px)',
  '200%': 'clamp(44px, 5.6vw, 72px)',
};

const DEFAULT_PREFS: SubtitlePrefs = {
  enabled: true,
  trackIndex: -1,
  color: '#ffffff',
  bgOpacity: '0.75',
  size: DEFAULT_SUB_SIZE,
  align: 'center',
  pos: 50,
  verticalPos: 'lowered',
  offset: 0,
};

interface LiveCueConfig {
  prefs: SubtitlePrefs;
  controlsVisible: boolean;
}

const liveCueConfigByVideo = new WeakMap<HTMLVideoElement, LiveCueConfig>();

type TrackWithElevationFlag = TextTrack & { _cueElevated?: boolean };
type CueWithOrigTiming = VTTCue & { _origStartTime?: number; _origEndTime?: number };

export function loadSavedPrefs(): SubtitlePrefs {
  try {
    if (typeof localStorage === 'undefined' || typeof localStorage?.getItem !== 'function') {
      return DEFAULT_PREFS;
    }
    const saved = localStorage.getItem(SUB_KEY);
    if (!saved) return DEFAULT_PREFS;
    const parsed = JSON.parse(saved);
    const prefs: SubtitlePrefs = { ...DEFAULT_PREFS, ...parsed };

    if (prefs.size && SUB_SIZE_MAP[prefs.size]) {
      prefs.size = SUB_SIZE_MAP[prefs.size];
    } else if (!prefs.size || !prefs.size.includes('clamp')) {
      prefs.size = DEFAULT_SUB_SIZE;
    }
    if (!VALID_ALIGN.has(prefs.align)) prefs.align = 'center';
    if (typeof prefs.pos !== 'number' || Number.isNaN(prefs.pos)) {
      prefs.pos = prefs.align === 'left' ? 20 : prefs.align === 'right' ? 80 : 50;
    }
    if (!VALID_VERTICAL_POS.has(prefs.verticalPos)) {
      prefs.verticalPos = 'lowered';
    }
    if (typeof prefs.offset !== 'number' || Number.isNaN(prefs.offset)) {
      prefs.offset = 0;
    }
    return prefs;
  } catch {
    return DEFAULT_PREFS;
  }
}

function savePrefs(prefs: SubtitlePrefs) {
  try {
    if (typeof localStorage !== 'undefined' && typeof localStorage?.setItem === 'function') {
      localStorage.setItem(SUB_KEY, JSON.stringify(prefs));
    }
  } catch {
    // Ignore storage quota / privacy mode errors
  }
}

function loadSavedTrackMap(): Record<string, string> {
  try {
    if (typeof localStorage === 'undefined' || typeof localStorage?.getItem !== 'function') {
      return {};
    }
    const raw = localStorage.getItem(SUB_TRACK_MAP_KEY);
    if (!raw) return {};
    const parsed: unknown = JSON.parse(raw);
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed)
      ? (parsed as Record<string, string>)
      : {};
  } catch {
    return {};
  }
}

function loadSavedTrackId(filename: string): string | null {
  if (!filename) return null;
  const map = loadSavedTrackMap();
  const val = map[filename];
  return typeof val === 'string' && val.length > 0 ? val : null;
}

function saveTrackId(filename: string, trackId: string | null) {
  if (!filename) return;
  try {
    if (typeof localStorage === 'undefined' || typeof localStorage?.setItem !== 'function') {
      return;
    }
    const map = loadSavedTrackMap();
    if (trackId) {
      map[filename] = trackId;
    } else {
      delete map[filename];
    }
    localStorage.setItem(SUB_TRACK_MAP_KEY, JSON.stringify(map));
  } catch {
    // Ignore storage quota / privacy mode errors
  }
}

const FORCED_TOKEN_RE = /(?:^|[^a-z0-9])(forced|signs|songs)(?:$|[^a-z0-9])/i;

export function isForcedTrack(track: SubtitleTrack): boolean {
  if (track.is_forced) return true;
  const basename = typeof track.src === 'string' ? (track.src.split('/').pop() ?? '') : '';
  const fields = [track.label, track.name, track.id, basename];
  return fields.some((f) => typeof f === 'string' && FORCED_TOKEN_RE.test(f));
}

export function applySubStyles(prefs: SubtitlePrefs) {
  let sEl = document.getElementById('cue-styles') as HTMLStyleElement | null;
  if (!sEl) {
    sEl = document.createElement('style');
    sEl.id = 'cue-styles';
    document.head.appendChild(sEl);
  }
  const bg = `rgba(0, 0, 0, ${prefs.bgOpacity})`;
  const align = prefs.align || 'center';
  const newCss = `video::cue {
  color: ${prefs.color} !important;
  background-color: ${bg} !important;
  font-size: ${prefs.size} !important;
  font-family: system-ui, -apple-system, sans-serif !important;
  text-shadow: 0 1px 2px #000, 0 0 3px #000 !important;
  line-height: 1.3 !important;
  text-align: ${align} !important;
}`;
  if (sEl.textContent !== newCss) {
    sEl.textContent = newCss;
  }
}

export function applyCueLayout(
  c: VTTCue,
  snap: boolean,
  targetLine: number,
  targetAlign: AlignSetting,
  targetPos: number
) {
  if (c.snapToLines !== snap) {
    try {
      c.line = 'auto';
    } catch {
      // Ignore read-only / mock errors
    }
    try {
      c.snapToLines = snap;
    } catch {
      // Ignore read-only / mock errors
    }
  }
  if (c.line !== targetLine) {
    try {
      c.line = targetLine;
    } catch {
      // Ignore out-of-range browser clamping errors
    }
  }
  if (c.align !== targetAlign) {
    try {
      c.align = targetAlign;
    } catch {
      // Ignore browser enum differences
    }
  }
  if (c.position !== targetPos) {
    try {
      c.position = targetPos;
    } catch {
      // Ignore browser position errors
    }
  }
  const targetPosAlign: PositionAlignSetting =
    targetAlign === 'left' ? 'line-left' : targetAlign === 'right' ? 'line-right' : 'center';
  if ('positionAlign' in c && c.positionAlign !== targetPosAlign) {
    try {
      c.positionAlign = targetPosAlign;
    } catch {
      // Ignore browsers that reject positionAlign mutations
    }
  }
}

export function applyCueTiming(c: VTTCue, offset: number) {
  const cue = c as CueWithOrigTiming;
  if (cue._origStartTime === undefined) {
    cue._origStartTime = cue.startTime;
    cue._origEndTime = cue.endTime;
  }
  const origStart = cue._origStartTime;
  const origEnd = cue._origEndTime ?? cue.endTime;
  const dur = Math.max(0.1, origEnd - origStart);
  const newStart = Math.max(0, origStart + offset);
  const newEnd = newStart + dur;
  if (Math.abs(cue.startTime - newStart) > 0.001) {
    cue.startTime = newStart;
  }
  if (Math.abs(cue.endTime - newEnd) > 0.001) {
    cue.endTime = newEnd;
  }
}

function resolveNativeCueLayout(prefs: SubtitlePrefs, controlsVisible: boolean) {
  const vPos = prefs.verticalPos || 'lowered';
  const snap = false;
  let targetLine = controlsVisible ? 78 : 92;

  if (vPos === 'top') {
    targetLine = 6;
  } else if (vPos === 'middle') {
    targetLine = 50;
  } else if (vPos === 'raised') {
    targetLine = controlsVisible ? 66 : 74;
  } else if (vPos === 'bottom') {
    targetLine = controlsVisible ? 74 : 83;
  }

  const targetAlign = (prefs.align || 'center') as AlignSetting;
  const targetPos =
    prefs.pos ?? (targetAlign === 'left' ? 20 : targetAlign === 'right' ? 80 : 50);
  const offset = prefs.offset || 0;

  return { snap, targetLine, targetAlign, targetPos, offset };
}

function applyConfigToCue(c: VTTCue, config: LiveCueConfig) {
  const { snap, targetLine, targetAlign, targetPos, offset } = resolveNativeCueLayout(
    config.prefs,
    config.controlsVisible
  );
  applyCueLayout(c, snap, targetLine, targetAlign, targetPos);
  applyCueTiming(c, offset);
}

export function elevateCues(
  video: HTMLVideoElement | null,
  prefs: SubtitlePrefs,
  controlsVisible = false
) {
  if (!video || !video.textTracks) return;
  const config: LiveCueConfig = { prefs: { ...prefs }, controlsVisible };
  liveCueConfigByVideo.set(video, config);

  const trks = Array.from(video.textTracks);
  trks.forEach((t) => {
    const track = t as TrackWithElevationFlag;
    if (track.cues) {
      for (let i = 0; i < track.cues.length; i++) {
        applyConfigToCue(track.cues[i] as VTTCue, config);
      }
    }
    if (track.activeCues) {
      for (let i = 0; i < track.activeCues.length; i++) {
        applyConfigToCue(track.activeCues[i] as VTTCue, config);
      }
    }

    // Force Chromium/Safari to repaint an already-active native cue (e.g. during PiP)
    if (track.mode === 'showing' && track.activeCues && track.activeCues.length > 0) {
      track.mode = 'hidden';
      track.mode = 'showing';
    }

    if (!track._cueElevated) {
      track._cueElevated = true;
      track.addEventListener('cuechange', () => {
        const latest = liveCueConfigByVideo.get(video) ?? config;
        if (track.activeCues) {
          for (let i = 0; i < track.activeCues.length; i++) {
            applyConfigToCue(track.activeCues[i] as VTTCue, latest);
          }
        }
      });
    }
  });
}

export function extractActiveCueTexts(
  video: HTMLVideoElement | null,
  activeTrackIndex: number
): string[] {
  if (!video || !video.textTracks || activeTrackIndex < 0) return [];
  const track = video.textTracks[activeTrackIndex];
  if (!track || track.mode === 'disabled') return [];

  const texts: string[] = [];
  const currentTime = video.currentTime;

  if (track.cues && track.cues.length > 0 && Number.isFinite(currentTime)) {
    for (let i = 0; i < track.cues.length; i++) {
      const cue = track.cues[i] as VTTCue;
      if (cue.startTime <= currentTime && currentTime < cue.endTime) {
        if (typeof cue.text === 'string' && cue.text.trim()) {
          texts.push(cue.text);
        }
      }
    }
    return texts;
  }

  if (track.activeCues && track.activeCues.length > 0) {
    for (let i = 0; i < track.activeCues.length; i++) {
      const cue = track.activeCues[i] as VTTCue;
      if (typeof cue.text === 'string' && cue.text.trim()) {
        texts.push(cue.text);
      }
    }
  }
  return texts;
}

function sameStringList(a: string[], b: string[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function findEnglishTrack(trks: SubtitleTrack[]): number {
  if (!trks || !trks.length) return -1;
  const isEn = (lang?: string, lbl?: string) => {
    const l = (lang || '').toLowerCase().trim();
    const b = (lbl || '').toLowerCase().trim();
    return (
      l === 'en' ||
      l === 'eng' ||
      l.startsWith('en-') ||
      l.startsWith('en_') ||
      b.includes('english') ||
      b.includes('(eng)') ||
      b.includes('[eng]') ||
      b.includes(' - eng') ||
      b.startsWith('eng ')
    );
  };
  const idx = trks.findIndex((t) => !isForcedTrack(t) && isEn(t.lang, t.label));
  if (idx >= 0) return idx;
  const defIdx = trks.findIndex((t) => !isForcedTrack(t) && Boolean(t.default));
  return defIdx >= 0 ? defIdx : -1;
}

export function useSubtitles(
  videoRef: RefObject<HTMLVideoElement | null>,
  filename: string,
  onShowHud?: (msg: string) => void,
  options?: UseSubtitlesOptions
) {
  const videoEl = options?.videoEl ?? null;
  const controlsVisible = options?.controlsVisible ?? false;
  const isPipActive = options?.isPipActive ?? false;

  const [tracks, setTracks] = useState<SubtitleTrack[]>([]);
  const [activeTrackIndex, setActiveTrackIndex] = useState<number>(-1);
  const [resolvedSrcs, setResolvedSrcs] = useState<Record<string, string>>({});
  const [prefs, setPrefs] = useState<SubtitlePrefs>(loadSavedPrefs);
  const [activeCueTexts, setActiveCueTexts] = useState<string[]>([]);
  const [isSettingsOpen, setIsSettingsOpen] = useState(false);
  const [isUploading, setIsUploading] = useState(false);
  const [extractingTrackSrc, setExtractingTrackSrc] = useState<string | null>(null);
  const initializedRef = useRef(false);

  const saveTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const latestPrefsRef = useRef(prefs);
  const filenameRef = useRef(filename);
  const tracksRef = useRef(tracks);
  const resolvedSrcsRef = useRef(resolvedSrcs);
  const activeTrackIndexRef = useRef(activeTrackIndex);
  const controlsVisibleRef = useRef(controlsVisible);
  const isPipActiveRef = useRef(isPipActive);
  const createdBlobUrlsRef = useRef<Set<string>>(new Set());
  const onShowHudRef = useRef(onShowHud);

  useEffect(() => {
    latestPrefsRef.current = prefs;
    filenameRef.current = filename;
    tracksRef.current = tracks;
    resolvedSrcsRef.current = resolvedSrcs;
    activeTrackIndexRef.current = activeTrackIndex;
    controlsVisibleRef.current = controlsVisible;
    isPipActiveRef.current = isPipActive;
    onShowHudRef.current = onShowHud;
  }, [prefs, filename, tracks, resolvedSrcs, activeTrackIndex, controlsVisible, isPipActive, onShowHud]);

  const getVideo = useCallback(
    () => videoEl ?? videoRef.current,
    [videoEl, videoRef]
  );

  const refreshActiveCueTexts = useCallback(() => {
    const video = getVideo();
    const next = extractActiveCueTexts(video, activeTrackIndexRef.current);
    setActiveCueTexts((prev) => (sameStringList(prev, next) ? prev : next));
  }, [getVideo]);

  const revokeAllBlobUrls = useCallback(() => {
    if (typeof URL !== 'undefined' && typeof URL.revokeObjectURL === 'function') {
      createdBlobUrlsRef.current.forEach((blobUrl) => {
        try {
          URL.revokeObjectURL(blobUrl);
        } catch {
          // Ignore revoke errors
        }
      });
    }
    createdBlobUrlsRef.current.clear();
  }, []);

  const debouncedSavePrefs = useCallback((nextPrefs: SubtitlePrefs) => {
    if (saveTimerRef.current) clearTimeout(saveTimerRef.current);
    saveTimerRef.current = setTimeout(() => {
      savePrefs(nextPrefs);
    }, 300);
  }, []);

  // Flush pending preferences and revoke subtitle Blob URLs on unmount
  useEffect(() => {
    return () => {
      if (saveTimerRef.current) {
        clearTimeout(saveTimerRef.current);
        savePrefs(latestPrefsRef.current);
      }
      revokeAllBlobUrls();
    };
  }, [revokeAllBlobUrls]);

  // Sync visual cue styles (used for PiP native rendering) when visual prefs change
  const { color, bgOpacity, size, align, verticalPos, pos } = prefs;
  useEffect(() => {
    applySubStyles({ ...latestPrefsRef.current, color, bgOpacity, size, align });
  }, [color, bgOpacity, size, align]);

  // Sync native cue positioning & controls elevation whenever layout prefs, controls visibility, or video element change
  useEffect(() => {
    const video = getVideo();
    elevateCues(
      video,
      { ...latestPrefsRef.current, verticalPos, pos, align, size },
      controlsVisible
    );
  }, [verticalPos, pos, align, size, controlsVisible, getVideo]);

  // Shift cue timestamps dynamically on offset changes and immediately recompute active cues (works while paused too)
  useEffect(() => {
    const video = getVideo();
    if (!video || !video.textTracks) return;
    const offset = prefs.offset || 0;
    Array.from(video.textTracks).forEach((t) => {
      if (t.cues) {
        for (let i = 0; i < t.cues.length; i++) {
          applyCueTiming(t.cues[i] as VTTCue, offset);
        }
      }
    });
    elevateCues(video, { ...latestPrefsRef.current, offset }, controlsVisibleRef.current);
    refreshActiveCueTexts();
  }, [prefs.offset, getVideo, refreshActiveCueTexts]);

  // Debounced persistence on any preference change
  useEffect(() => {
    debouncedSavePrefs(prefs);
  }, [prefs, debouncedSavePrefs]);

  // Synchronize textTracks modes whenever tracks, activeTrackIndex, resolvedSrcs, videoEl, or PiP changes.
  // In normal windowed & fullscreen playback, keep the active resolved track 'hidden' so WebVTT cues parse
  // and fire cuechange without letting the browser paint native ::cue captions over SubtitleOverlay.
  // During Picture-in-Picture, switch to 'showing' so captions appear inside the native PiP window.
  const syncTrackModes = useCallback(
    (index: number) => {
      const video = getVideo();
      if (!video || !video.textTracks) return;
      const currentTracks = tracksRef.current;
      const resolved = resolvedSrcsRef.current;
      const activeMode: TextTrackMode = isPipActiveRef.current ? 'showing' : 'hidden';
      Array.from(video.textTracks).forEach((t, i) => {
        const trackMeta = currentTracks[i];
        const isResolved = Boolean(trackMeta && resolved[trackMeta.src]);
        t.mode = i === index && isResolved ? activeMode : 'disabled';
      });
      elevateCues(video, latestPrefsRef.current, controlsVisibleRef.current);
      refreshActiveCueTexts();
    },
    [getVideo, refreshActiveCueTexts]
  );

  const syncTrackModesRef = useRef(syncTrackModes);
  useEffect(() => {
    syncTrackModesRef.current = syncTrackModes;
  }, [syncTrackModes]);

  // Keep activeCueTexts synchronized with video playback, seeking, and TextTrack cuechange events
  useEffect(() => {
    const video = getVideo();
    if (!video) return;

    const handleSync = () => {
      refreshActiveCueTexts();
    };

    video.addEventListener('timeupdate', handleSync);
    video.addEventListener('seeked', handleSync);
    video.addEventListener('loadedmetadata', handleSync);

    const activeTrack =
      activeTrackIndex >= 0 && video.textTracks ? video.textTracks[activeTrackIndex] : undefined;
    if (activeTrack && typeof activeTrack.addEventListener === 'function') {
      activeTrack.addEventListener('cuechange', handleSync);
    }

    handleSync();

    return () => {
      video.removeEventListener('timeupdate', handleSync);
      video.removeEventListener('seeked', handleSync);
      video.removeEventListener('loadedmetadata', handleSync);
      if (activeTrack && typeof activeTrack.removeEventListener === 'function') {
        activeTrack.removeEventListener('cuechange', handleSync);
      }
    };
  }, [getVideo, activeTrackIndex, resolvedSrcs, tracks, refreshActiveCueTexts]);

  // Asynchronously fetch the active subtitle track into an in-memory Blob URL so
  // <video> does not block readyState waiting on slow 26 GB embedded MKV extractions.
  // Retries gracefully on HTTP 202 / 503 while background extraction completes.
  useEffect(() => {
    if (activeTrackIndex < 0) return;
    const targetTrack = tracks[activeTrackIndex];
    if (!targetTrack?.src || resolvedSrcsRef.current[targetTrack.src]) {
      syncTrackModesRef.current(activeTrackIndex);
      return;
    }

    const controller = new AbortController();
    let retryTimer: ReturnType<typeof setTimeout> | null = null;
    let announcedExtraction = false;
    const maxAttempts = 120;

    const attemptFetch = (attempt: number) => {
      if (controller.signal.aborted) return;
      void fetch(targetTrack.src, { signal: controller.signal })
        .then(async (res) => {
          if (controller.signal.aborted) return;
          if (res.status === 202 || res.status === 503) {
            if (attempt >= maxAttempts) {
              setExtractingTrackSrc((cur) => (cur === targetTrack.src ? null : cur));
              return;
            }
            setExtractingTrackSrc(targetTrack.src);
            if (!announcedExtraction) {
              announcedExtraction = true;
              onShowHudRef.current?.('Extracting embedded subtitles...');
            }
            const rawRetry = res.headers?.get?.('Retry-After');
            const parsedSec = rawRetry ? Number.parseInt(rawRetry, 10) : NaN;
            const delayMs =
              Number.isFinite(parsedSec) && parsedSec > 0
                ? Math.min(Math.max(parsedSec * 1000, 1000), 15000)
                : 5000;
            retryTimer = setTimeout(() => {
              attemptFetch(attempt + 1);
            }, delayMs);
            return;
          }

          if (!res.ok) {
            throw new Error(`HTTP ${res.status}`);
          }

          const vttText = await res.text();
          if (controller.signal.aborted) return;
          let localUrl: string;
          if (
            typeof URL !== 'undefined' &&
            typeof URL.createObjectURL === 'function' &&
            typeof Blob !== 'undefined'
          ) {
            const blob = new Blob([vttText], { type: 'text/vtt; charset=utf-8' });
            localUrl = URL.createObjectURL(blob);
            createdBlobUrlsRef.current.add(localUrl);
          } else {
            localUrl = `data:text/vtt;charset=utf-8,${encodeURIComponent(vttText)}`;
          }
          resolvedSrcsRef.current = { ...resolvedSrcsRef.current, [targetTrack.src]: localUrl };
          setExtractingTrackSrc((cur) => (cur === targetTrack.src ? null : cur));
          setResolvedSrcs((prev) => ({ ...prev, [targetTrack.src]: localUrl }));
        })
        .catch(() => {
          if (!controller.signal.aborted) {
            setExtractingTrackSrc((cur) => (cur === targetTrack.src ? null : cur));
          }
        });
    };

    attemptFetch(0);

    return () => {
      controller.abort();
      if (retryTimer) clearTimeout(retryTimer);
    };
  }, [activeTrackIndex, tracks]);

  const activeTrackSrc = activeTrackIndex >= 0 ? tracks[activeTrackIndex]?.src : undefined;
  const isExtracting = Boolean(
    activeTrackSrc && extractingTrackSrc === activeTrackSrc && !resolvedSrcs[activeTrackSrc]
  );

  useEffect(() => {
    syncTrackModes(activeTrackIndex);
  }, [activeTrackIndex, resolvedSrcs, isPipActive, videoEl, syncTrackModes]);

  const selectTrack = useCallback((idx: number, showFeedback = true, persist = showFeedback) => {
    const index = Number(idx);
    activeTrackIndexRef.current = index;
    setActiveTrackIndex(index);
    const currentTracks = tracksRef.current;

    if (persist) {
      if (index >= 0 && currentTracks[index]) {
        const track = currentTracks[index];
        saveTrackId(filenameRef.current, track.id || track.src);
      }
      setPrefs((prev) => {
        const next = { ...prev, trackIndex: index, enabled: index >= 0 };
        latestPrefsRef.current = next;
        savePrefs(next);
        return next;
      });
    }

    syncTrackModesRef.current(index);

    if (showFeedback && onShowHudRef.current) {
      if (index < 0) {
        onShowHudRef.current('Subtitles Off');
      } else if (currentTracks[index]) {
        onShowHudRef.current(`💬 ${currentTracks[index].label}`);
      } else {
        onShowHudRef.current('CC On');
      }
    }
  }, []);

  const toggleCC = useCallback(() => {
    if (!tracks.length) return;
    if (activeTrackIndex >= 0) {
      selectTrack(-1);
    } else {
      const savedId = loadSavedTrackId(filenameRef.current);
      let target = savedId
        ? tracks.findIndex((t) => (t.id && t.id === savedId) || t.src === savedId)
        : -1;
      if (target < 0) {
        target = findEnglishTrack(tracks);
      }
      if (target < 0) {
        if (
          prefs.trackIndex >= 0 &&
          prefs.trackIndex < tracks.length &&
          !isForcedTrack(tracks[prefs.trackIndex])
        ) {
          target = prefs.trackIndex;
        } else {
          target = 0;
        }
      }
      selectTrack(target);
    }
  }, [tracks, activeTrackIndex, prefs.trackIndex, selectTrack]);

  const updatePref = useCallback(
    <K extends keyof SubtitlePrefs>(key: K, value: SubtitlePrefs[K]) => {
      setPrefs((prev) => {
        const next = { ...prev, [key]: value };
        latestPrefsRef.current = next;
        debouncedSavePrefs(next);
        return next;
      });
    },
    [debouncedSavePrefs]
  );

  // Fetch track list
  const refreshTracks = useCallback(
    async (preferTrackName?: string, signal?: AbortSignal) => {
      if (!filename) return;
      const encoded = filename.split('/').map(encodeURIComponent).join('/');
      try {
        const res = await fetch(`/api/subtitles/${encoded}`, { signal });
        if (!res.ok) return;
        const data = await res.json();
        const trks: SubtitleTrack[] = Array.isArray(data.tracks) ? data.tracks : [];
        tracksRef.current = trks;
        setTracks(trks);

        if (trks.length > 0) {
          if (preferTrackName) {
            const idx = trks.findIndex(
              (t) =>
                t.name === preferTrackName ||
                (t.id && t.id.includes(preferTrackName))
            );
            if (idx >= 0) {
              selectTrack(idx);
              return;
            }
          }

          if (!initializedRef.current) {
            initializedRef.current = true;
            const currentPrefs = latestPrefsRef.current;
            const savedTrackId = loadSavedTrackId(filename);
            const savedIdx = savedTrackId
              ? trks.findIndex((t) => (t.id && t.id === savedTrackId) || t.src === savedTrackId)
              : -1;
            const engIdx = findEnglishTrack(trks);
            let initIdx = -1;
            if (!currentPrefs.enabled) {
              initIdx = -1;
            } else if (savedIdx >= 0) {
              initIdx = savedIdx;
            } else if (engIdx >= 0) {
              initIdx = engIdx;
            }
            selectTrack(initIdx, false, false);
          }
        }
      } catch (err: unknown) {
        if (err instanceof Error && err.name === 'AbortError') return;
        // Silent in test or non-critical environments
      }
    },
    [filename, selectTrack]
  );

  useEffect(() => {
    const controller = new AbortController();
    initializedRef.current = false;
    revokeAllBlobUrls();
    resolvedSrcsRef.current = {};
    queueMicrotask(() => {
      if (controller.signal.aborted) return;
      setResolvedSrcs({});
      setActiveCueTexts([]);
      void refreshTracks(undefined, controller.signal);
    });
    return () => controller.abort();
  }, [filename, refreshTracks, revokeAllBlobUrls]);

  // Handle subtitle upload
  const uploadSubtitle = useCallback(
    async (file: File): Promise<{ success: boolean; message: string; filename?: string }> => {
      setIsUploading(true);
      const fd = new FormData();
      fd.append('subtitle', file);
      const encoded = filename.split('/').map(encodeURIComponent).join('/');
      try {
        const res = await fetch(`/api/upload-subtitle/${encoded}`, {
          method: 'POST',
          body: fd,
        });
        const data = await res.json();
        if (data.success) {
          const langMap: Record<string, string> = {
            en: 'English',
            hi: 'Hindi',
            es: 'Spanish',
            fr: 'French',
            de: 'German',
            it: 'Italian',
            pt: 'Portuguese',
            ru: 'Russian',
            ja: 'Japanese',
            zh: 'Chinese',
            ko: 'Korean',
            ar: 'Arabic',
            bn: 'Bengali',
          };
          const langLabel =
            langMap[data.language] ||
            (data.language === 'und' ? 'Unknown' : data.language.toUpperCase());
          await refreshTracks(data.filename);
          return {
            success: true,
            message: `Uploaded: ${data.filename} (${langLabel})`,
            filename: data.filename,
          };
        } else {
          return {
            success: false,
            message: data.error || 'Upload failed.',
          };
        }
      } catch {
        return {
          success: false,
          message: 'Network error. Please try again.',
        };
      } finally {
        setIsUploading(false);
      }
    },
    [filename, refreshTracks]
  );

  const adjustOffset = useCallback(
    (delta = 0.05) => {
      const currentOffset = latestPrefsRef.current.offset || 0;
      const nextOffset = Math.round((currentOffset + delta) * 100) / 100;
      const clamped = Math.max(-5, Math.min(5, nextOffset));

      setPrefs((prev) => {
        const next = { ...prev, offset: clamped };
        latestPrefsRef.current = next;
        debouncedSavePrefs(next);
        return next;
      });

      latestPrefsRef.current = { ...latestPrefsRef.current, offset: clamped };

      if (onShowHud) {
        const ms = Math.round(clamped * 1000);
        const sign = clamped > 0 ? `+${clamped.toFixed(2)}s` : `${clamped.toFixed(2)}s`;
        const msStr = ms > 0 ? `+${ms}ms` : `${ms}ms`;
        const status = clamped > 0 ? ' (Delayed)' : clamped < 0 ? ' (Advanced)' : ' (In Sync)';
        onShowHud(`💬 Subtitle Sync: ${sign} (${msStr})${status}`);
      }

      return clamped;
    },
    [onShowHud, debouncedSavePrefs]
  );

  const elevateCuesCb = useCallback(() => {
    const video = getVideo();
    elevateCues(video, latestPrefsRef.current, controlsVisibleRef.current);
    refreshActiveCueTexts();
  }, [getVideo, refreshActiveCueTexts]);

  return {
    tracks,
    resolvedSrcs,
    activeTrackIndex,
    activeCueTexts,
    prefs,
    isSettingsOpen,
    isUploading,
    isExtracting,
    setIsSettingsOpen,
    selectTrack,
    toggleCC,
    updatePref,
    adjustOffset,
    uploadSubtitle,
    elevateCues: elevateCuesCb,
  };
}
