import { renderHook, act } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import {
  applyCueLayout,
  applyCueTiming,
  applySubStyles,
  elevateCues,
  extractActiveCueTexts,
  isForcedTrack,
  loadSavedPrefs,
  useSubtitles,
  DEFAULT_SUB_SIZE,
  type SubtitlePrefs,
} from './useSubtitles';

// Mock VTTCue for jsdom environment if not defined
class MockVTTCue {
  startTime: number;
  endTime: number;
  text: string;
  snapToLines = true;
  line: number | 'auto' = 'auto';
  align: 'start' | 'center' | 'end' | 'left' | 'right' = 'center';
  position: number | 'auto' = 'auto';

  constructor(startTime: number, endTime: number, text: string) {
    this.startTime = startTime;
    this.endTime = endTime;
    this.text = text;
  }
}

if (typeof (globalThis as any).VTTCue === 'undefined') {
  (globalThis as any).VTTCue = MockVTTCue;
}

describe('useSubtitles helpers & flicker-free offset logic', () => {
  beforeEach(() => {
    const sEl = document.getElementById('cue-styles');
    if (sEl) sEl.remove();
    vi.clearAllMocks();
  });

  it('applySubStyles creates cue-styles in document.head and is idempotent', () => {
    const prefs: SubtitlePrefs = {
      enabled: true,
      trackIndex: 0,
      color: '#00ff66',
      bgOpacity: '0.5',
      size: DEFAULT_SUB_SIZE,
      align: 'center',
      pos: 50,
      verticalPos: 'lowered',
      offset: 0,
    };

    applySubStyles(prefs);
    const styleEl = document.getElementById('cue-styles') as HTMLStyleElement;
    expect(styleEl).toBeInTheDocument();
    expect(styleEl.textContent).toContain('color: #00ff66 !important;');
    expect(styleEl.textContent).toContain('background-color: rgba(0, 0, 0, 0.5) !important;');

    // Spy on setter to verify idempotency
    let setterCalled = false;
    const originalDesc = Object.getOwnPropertyDescriptor(Node.prototype, 'textContent');
    if (originalDesc?.set) {
      const origSet = originalDesc.set;
      vi.spyOn(styleEl, 'textContent', 'set').mockImplementation(function (this: HTMLStyleElement, val: string) {
        setterCalled = true;
        origSet.call(this, val);
      });
    }

    // Call again with same styles: should NOT touch textContent
    applySubStyles({ ...prefs, offset: 0.5 });
    expect(setterCalled).toBe(false);
  });

  it('applyCueTiming preserves duration and applies timing offset without changing cue identity', () => {
    const cue = new MockVTTCue(10.0, 14.0, 'Hello World') as unknown as VTTCue;

    // Shift +250ms
    applyCueTiming(cue, 0.25);
    expect(cue.startTime).toBeCloseTo(10.25, 3);
    expect(cue.endTime).toBeCloseTo(14.25, 3);
    expect(cue.endTime - cue.startTime).toBeCloseTo(4.0, 3);

    // Shift -500ms from original
    applyCueTiming(cue, -0.5);
    expect(cue.startTime).toBeCloseTo(9.5, 3);
    expect(cue.endTime).toBeCloseTo(13.5, 3);

    // Clamps start at 0
    applyCueTiming(cue, -15.0);
    expect(cue.startTime).toBe(0);
    expect(cue.endTime).toBeCloseTo(4.0, 3);
  });

  it('applyCueLayout applies positioning and guards against redundant writes', () => {
    const cue = new MockVTTCue(0, 5, 'Subtitle Text') as unknown as VTTCue;
    applyCueLayout(cue, true, -3.2, 'center', 50);

    expect(cue.snapToLines).toBe(true);
    expect(cue.line).toBe(-3.2);
    expect(cue.align).toBe('center');
    expect(cue.position).toBe(50);
  });

  it('elevateCues iterates cues and applies both layout and timing', () => {
    const cue1 = new MockVTTCue(1.0, 3.0, 'One') as unknown as VTTCue;
    const cue2 = new MockVTTCue(4.0, 6.0, 'Two') as unknown as VTTCue;

    const mockTrack = {
      cues: [cue1, cue2],
      activeCues: [],
      addEventListener: vi.fn(),
    };

    const mockVideo = {
      textTracks: [mockTrack],
    } as unknown as HTMLVideoElement;

    const prefs: SubtitlePrefs = {
      enabled: true,
      trackIndex: 0,
      color: '#ffffff',
      bgOpacity: '0.75',
      size: DEFAULT_SUB_SIZE,
      align: 'center',
      pos: 50,
      verticalPos: 'lowered',
      offset: 0.1,
    };

    elevateCues(mockVideo, prefs);

    expect(cue1.startTime).toBeCloseTo(1.1, 3);
    expect(cue1.endTime).toBeCloseTo(3.1, 3);
    expect(cue2.startTime).toBeCloseTo(4.1, 3);
    expect(cue2.endTime).toBeCloseTo(6.1, 3);
    expect(mockTrack.addEventListener).toHaveBeenCalledWith('cuechange', expect.any(Function));
  });

  it('useSubtitles adjustOffset modifies offset, clamps bounds, and triggers HUD message', async () => {
    const mockVideoRef = { current: null };
    const hudMessages: string[] = [];
    const showHud = (msg: string) => hudMessages.push(msg);

    const { result } = renderHook(() =>
      useSubtitles(mockVideoRef, 'sample_movie.mp4', showHud)
    );

    // Initial offset should be 0
    expect(result.current.prefs.offset).toBe(0);

    // Adjust by +0.05
    act(() => {
      const next = result.current.adjustOffset(0.05);
      expect(next).toBe(0.05);
    });
    expect(result.current.prefs.offset).toBe(0.05);
    expect(hudMessages[hudMessages.length - 1]).toContain('+0.05s (+50ms) (Delayed)');

    // Adjust by -0.10
    act(() => {
      const next = result.current.adjustOffset(-0.1);
      expect(next).toBe(-0.05);
    });
    expect(result.current.prefs.offset).toBe(-0.05);
    expect(hudMessages[hudMessages.length - 1]).toContain('-0.05s (-50ms) (Advanced)');

    // Bounds clamping test (+10s -> clamped to +5s)
    act(() => {
      const next = result.current.adjustOffset(10);
      expect(next).toBe(5);
    });
    expect(result.current.prefs.offset).toBe(5);

    // Bounds clamping test (-10s -> clamped to -5s)
    act(() => {
      const next = result.current.adjustOffset(-15);
      expect(next).toBe(-5);
    });
    expect(result.current.prefs.offset).toBe(-5);
    await act(async () => {
      await Promise.resolve();
    });
  });

  it('fetches /api/subtitles once per filename and resolves active track asynchronously without looping', async () => {
    const fetchSpy = vi.fn().mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/subtitles/')) {
        return {
          ok: true,
          json: async () => ({
            tracks: [
              { id: 'eng-1', label: 'English (Embedded)', lang: 'en', src: '/subtitles/embedded/odyssey.mkv/3.vtt', default: true },
              { id: 'spa-1', label: 'Spanish (Embedded)', lang: 'es', src: '/subtitles/embedded/odyssey.mkv/4.vtt' },
            ],
          }),
        };
      }
      if (url === '/subtitles/embedded/odyssey.mkv/3.vtt') {
        return {
          ok: true,
          text: async () => 'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello\n',
        };
      }
      throw new Error(`unexpected fetch: ${url}`);
    });
    vi.stubGlobal('fetch', fetchSpy);

    try {
      const mockVideoRef = { current: null };
      const showHud = vi.fn();
      let hookResult!: ReturnType<typeof renderHook<ReturnType<typeof useSubtitles>, unknown>>;
      await act(async () => {
        hookResult = renderHook(() => useSubtitles(mockVideoRef, 'odyssey.mkv', showHud));
        await Promise.resolve();
        await Promise.resolve();
      });
      const { result } = hookResult;

      await vi.waitFor(() => {
        expect(result.current.tracks).toHaveLength(2);
        expect(result.current.resolvedSrcs['/subtitles/embedded/odyssey.mkv/3.vtt']).toBeTruthy();
      });
      // Allow any microtasks/effects to settle and assert no re-fetch loop occurred
      await act(async () => {
        await new Promise((r) => setTimeout(r, 50));
      });
      const listCalls = fetchSpy.mock.calls.filter((c) => String(c[0]).startsWith('/api/subtitles/'));
      const vttCalls = fetchSpy.mock.calls.filter((c) => String(c[0]).endsWith('/3.vtt'));
      expect(listCalls).toHaveLength(1);
      expect(vttCalls).toHaveLength(1);
      expect(result.current.activeTrackIndex).toBe(0);
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it('preserves saved "bottom" verticalPos across reloads instead of resetting to "lowered"', () => {
    const store = new Map<string, string>();
    vi.stubGlobal('localStorage', {
      getItem: (key: string) => store.get(key) ?? null,
      setItem: (key: string, val: string) => {
        store.set(key, val);
      },
      removeItem: (key: string) => {
        store.delete(key);
      },
    });
    try {
      localStorage.setItem(
        'media_sub_settings',
        JSON.stringify({
          verticalPos: 'bottom',
          align: 'right',
          pos: 80,
          offset: -0.25,
        })
      );
      const loaded = loadSavedPrefs();
      expect(loaded.verticalPos).toBe('bottom');
      expect(loaded.align).toBe('right');
      expect(loaded.pos).toBe(80);
      expect(loaded.offset).toBe(-0.25);
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it('elevateCues cuechange listener reads latest prefs instead of stale initial closure', () => {
    const cue1 = new MockVTTCue(1.0, 4.0, 'First') as unknown as VTTCue;
    const cue2 = new MockVTTCue(5.0, 8.0, 'Second') as unknown as VTTCue;
    const listeners: Record<string, () => void> = {};

    const mockTrack = {
      mode: 'showing',
      cues: [cue1, cue2],
      activeCues: [cue1],
      addEventListener: vi.fn((ev: string, cb: () => void) => {
        listeners[ev] = cb;
      }),
    };

    const mockVideo = {
      textTracks: [mockTrack],
    } as unknown as HTMLVideoElement;

    const initialPrefs: SubtitlePrefs = {
      enabled: true,
      trackIndex: 0,
      color: '#ffffff',
      bgOpacity: '0.75',
      size: DEFAULT_SUB_SIZE,
      align: 'center',
      pos: 50,
      verticalPos: 'lowered',
      offset: 0,
    };

    elevateCues(mockVideo, initialPrefs, false);
    expect(cue1.line).toBe(92);

    // User changes verticalPos to top, align to left, offset to +0.5s
    elevateCues(
      mockVideo,
      { ...initialPrefs, verticalPos: 'top', align: 'left', pos: 20, offset: 0.5 },
      false
    );
    expect(cue1.line).toBe(6);
    expect(cue1.align).toBe('left');
    expect(cue1.position).toBe(20);
    expect(cue1.startTime).toBeCloseTo(1.5, 3);

    // Simulate next cue becoming active and firing cuechange — must NOT revert to initial lowered/center/0
    mockTrack.activeCues = [cue2];
    listeners.cuechange();
    expect(cue2.line).toBe(6);
    expect(cue2.align).toBe('left');
    expect(cue2.position).toBe(20);
    expect(cue2.startTime).toBeCloseTo(5.5, 3);
  });

  it('extractActiveCueTexts updates immediately on offset change while paused', () => {
    const cue = new MockVTTCue(10.0, 12.0, 'Synced line') as unknown as VTTCue;
    const mockTrack = {
      mode: 'hidden',
      cues: [cue],
      activeCues: [],
    };
    const mockVideo = {
      currentTime: 10.5,
      textTracks: [mockTrack],
    } as unknown as HTMLVideoElement;

    expect(extractActiveCueTexts(mockVideo, 0)).toEqual(['Synced line']);

    // Delay by +1.0s -> cue shifts to 11.0..13.0, so at paused currentTime=10.5 it disappears immediately
    applyCueTiming(cue, 1.0);
    expect(extractActiveCueTexts(mockVideo, 0)).toEqual([]);

    // Delay by +0.2s -> cue shifts to 10.2..12.2, visible again at 10.5
    applyCueTiming(cue, 0.2);
    expect(extractActiveCueTexts(mockVideo, 0)).toEqual(['Synced line']);
  });

  it('isForcedTrack matches forced/signs/songs tokens without false positives', () => {
    expect(isForcedTrack({ label: 'English', lang: 'en', src: '/subtitles/movie_forced_en.srt' })).toBe(true);
    expect(isForcedTrack({ label: 'English (Signs & Songs)', lang: 'en', src: '/subtitles/a.vtt' })).toBe(true);
    expect(isForcedTrack({ label: 'English', lang: 'en', src: '/subtitles/a.vtt', is_forced: true })).toBe(true);
    expect(isForcedTrack({ label: 'English', lang: 'en', src: '/subtitles/enforced.srt' })).toBe(false);
    expect(isForcedTrack({ label: 'English', lang: 'en', src: '/subtitles/designs.srt' })).toBe(false);
  });

  it('skips forced English tracks on auto-select and keeps global enabled pref when none qualify', async () => {
    const store = new Map<string, string>();
    vi.stubGlobal('localStorage', {
      getItem: (key: string) => store.get(key) ?? null,
      setItem: (key: string, val: string) => {
        store.set(key, val);
      },
      removeItem: (key: string) => {
        store.delete(key);
      },
    });
    const fetchSpy = vi.fn().mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url === '/api/subtitles/mixed.mkv') {
        return {
          ok: true,
          json: async () => ({
            tracks: [
              { id: 'eng-forced', label: 'English - Forced', lang: 'en', src: '/subtitles/mixed/1.vtt', is_forced: true, default: true },
              { id: 'eng-fn', label: 'English', lang: 'en', src: '/subtitles/movie_forced_en.srt' },
              { id: 'eng-full', label: 'English (Full)', lang: 'en', src: '/subtitles/mixed/2.vtt' },
            ],
          }),
        };
      }
      if (url === '/api/subtitles/forced-only.mkv') {
        return {
          ok: true,
          json: async () => ({
            tracks: [
              { id: 'eng-forced', label: 'English - Forced', lang: 'en', src: '/subtitles/forced-only/1.vtt', is_forced: true },
              { id: 'und-1', label: 'Subtitles', lang: 'und', src: '/subtitles/forced-only/2.vtt' },
            ],
          }),
        };
      }
      return { ok: true, text: async () => 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHi\n' };
    });
    vi.stubGlobal('fetch', fetchSpy);

    try {
      const mockVideoRef = { current: null };
      let mixed!: ReturnType<typeof renderHook<ReturnType<typeof useSubtitles>, unknown>>;
      await act(async () => {
        mixed = renderHook(() => useSubtitles(mockVideoRef, 'mixed.mkv', vi.fn()));
        await Promise.resolve();
        await Promise.resolve();
      });
      await vi.waitFor(() => {
        expect(mixed.result.current.tracks).toHaveLength(3);
        expect(mixed.result.current.activeTrackIndex).toBe(2);
      });
      await act(async () => {
        await new Promise((r) => setTimeout(r, 10));
      });
      mixed.unmount();

      store.clear();
      let forcedOnly!: ReturnType<typeof renderHook<ReturnType<typeof useSubtitles>, unknown>>;
      await act(async () => {
        forcedOnly = renderHook(() => useSubtitles(mockVideoRef, 'forced-only.mkv', vi.fn()));
        await Promise.resolve();
        await Promise.resolve();
      });
      await vi.waitFor(() => {
        expect(forcedOnly.result.current.tracks).toHaveLength(2);
        expect(forcedOnly.result.current.activeTrackIndex).toBe(-1);
      });
      expect(forcedOnly.result.current.prefs.enabled).toBe(true);
      forcedOnly.unmount();
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it('respects saved Off preference on reload and restores per-movie trackId when enabled or toggled', async () => {
    const store = new Map<string, string>();
    vi.stubGlobal('localStorage', {
      getItem: (key: string) => store.get(key) ?? null,
      setItem: (key: string, val: string) => {
        store.set(key, val);
      },
      removeItem: (key: string) => {
        store.delete(key);
      },
    });
    const fetchSpy = vi.fn().mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/subtitles/')) {
        return {
          ok: true,
          json: async () => ({
            tracks: [
              { id: 'eng-1', label: 'English', lang: 'en', src: '/subtitles/movie/1.vtt', default: true },
              { id: 'spa-1', label: 'Spanish', lang: 'es', src: '/subtitles/movie/2.vtt' },
            ],
          }),
        };
      }
      return { ok: true, text: async () => 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHola\n' };
    });
    vi.stubGlobal('fetch', fetchSpy);

    try {
      // 1. Saved Off preference must stay Off on reload, and toggleCC restores per-movie trackId.
      store.set('media_sub_settings', JSON.stringify({ enabled: false, trackIndex: -1 }));
      store.set('media_sub_track_by_file', JSON.stringify({ 'movie.mkv': 'spa-1' }));

      const mockVideoRef = { current: null };
      let offHook!: ReturnType<typeof renderHook<ReturnType<typeof useSubtitles>, unknown>>;
      await act(async () => {
        offHook = renderHook(() => useSubtitles(mockVideoRef, 'movie.mkv', vi.fn()));
        await Promise.resolve();
        await Promise.resolve();
      });
      await vi.waitFor(() => {
        expect(offHook.result.current.tracks).toHaveLength(2);
      });
      expect(offHook.result.current.activeTrackIndex).toBe(-1);
      expect(offHook.result.current.prefs.enabled).toBe(false);

      await act(async () => {
        offHook.result.current.toggleCC();
        await Promise.resolve();
        await Promise.resolve();
      });
      expect(offHook.result.current.activeTrackIndex).toBe(1);
      expect(offHook.result.current.prefs.enabled).toBe(true);
      await act(async () => {
        await new Promise((r) => setTimeout(r, 10));
      });
      offHook.unmount();

      // 2. Saved per-movie trackId overrides English default when enabled.
      store.set('media_sub_settings', JSON.stringify({ enabled: true, trackIndex: 0 }));
      store.set('media_sub_track_by_file', JSON.stringify({ 'movie.mkv': 'spa-1' }));

      let restoreHook!: ReturnType<typeof renderHook<ReturnType<typeof useSubtitles>, unknown>>;
      await act(async () => {
        restoreHook = renderHook(() => useSubtitles(mockVideoRef, 'movie.mkv', vi.fn()));
        await Promise.resolve();
        await Promise.resolve();
      });
      await vi.waitFor(() => {
        expect(restoreHook.result.current.tracks).toHaveLength(2);
        expect(restoreHook.result.current.activeTrackIndex).toBe(1);
      });

      await act(async () => {
        restoreHook.result.current.selectTrack(0);
        await Promise.resolve();
        await Promise.resolve();
      });
      expect(JSON.parse(store.get('media_sub_track_by_file') || '{}')['movie.mkv']).toBe('eng-1');
      await act(async () => {
        await new Promise((r) => setTimeout(r, 10));
      });
      restoreHook.unmount();
    } finally {
      vi.unstubAllGlobals();
    }
  });
});
