import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { MemoryRouter, Route, Routes } from 'react-router';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { PlayerPage } from './PlayerPage';
import { findIncompatibleHlsLevelIndices, hlsVideoCodecFamily } from './hlsCodecFilter';

/*
 * hls.js reports `isSupported() === false` under jsdom because jsdom
 * implements neither MediaSource nor the codecs HLS needs. Left unmocked, every
 * HLS test would take the "this browser cannot play HLS" branch and assert
 * nothing about playback. Mocking it also keeps the dynamic import from pulling
 * a 500 kB module into the test run.
 */
const mockLoadSource = vi.fn();
const mockAttachMedia = vi.fn();
const mockDestroy = vi.fn();
const mockRemoveLevel = vi.fn();
const mockRecoverMediaError = vi.fn();
const mockStartLoad = vi.fn();
const mockHlsHandlers = new Map<string, (...args: unknown[]) => void>();

vi.mock('hls.js', () => {
  class MockHls {
    static isSupported(): boolean {
      return true;
    }
    static Events = {
      ERROR: 'hlsError',
      MANIFEST_PARSED: 'hlsManifestParsed',
    };
    static ErrorTypes = { NETWORK_ERROR: 'networkError', MEDIA_ERROR: 'mediaError' };
    loadLevel = 0;
    nextLoadLevel = 0;
    loadSource = mockLoadSource;
    attachMedia = mockAttachMedia;
    on = vi.fn((event: string, cb: (...args: unknown[]) => void) => {
      mockHlsHandlers.set(event, cb);
    });
    startLoad = mockStartLoad;
    removeLevel = mockRemoveLevel;
    recoverMediaError = mockRecoverMediaError;
    destroy = mockDestroy;
  }
  return { default: MockHls };
});

/*
 * The capability probe is the second half of the page's two-phase probe: the
 * server's media-info arrives first, the browser verdict resolves after it. In a
 * real browser that gap spans several task turns, so React commits the
 * "info known, still loading" render first and mounts the <video> afterwards.
 * jsdom settles everything inside a single microtask, which is precisely what
 * hid Issue 14.3 — an effect that gated on `videoRef.current` ran once into a
 * null and never again. The gate below lets a test restore that ordering.
 */
const probeGate = vi.hoisted(() => {
  let release: (() => void) | null = null;
  let pending: Promise<void> = Promise.resolve();
  return {
    hold(): () => void {
      pending = new Promise<void>((resolve) => {
        release = () => resolve();
      });
      return () => {
        release?.();
      };
    },
    wait(): Promise<void> {
      return pending;
    },
    reset(): void {
      pending = Promise.resolve();
      release = null;
    },
  };
});

vi.mock('../../lib/capabilities/mediaCapabilities', () => ({
  probeClientMediaCapabilities: vi.fn(async () => {
    await probeGate.wait();
    return { canDirectPlay: true };
  }),
}));

const FILENAME = '2001 A Space Odyssey (1968) [BluRay]/2001.mkv';

function renderPlayer() {
  return render(
    <MemoryRouter initialEntries={[`/watch/${encodeURI(FILENAME)}`]}>
      <Routes>
        <Route path="/watch/*" element={<PlayerPage />} />
      </Routes>
    </MemoryRouter>,
  );
}

function jsonResponse(body: unknown, status = 200) {
  return {
    ok: status >= 200 && status < 300,
    status,
    statusText: status === 200 ? 'OK' : 'Error',
    json: async () => body,
  } as Response;
}

let fetchMock: ReturnType<typeof vi.fn>;

beforeEach(() => {
  fetchMock = vi.fn();
  vi.stubGlobal('fetch', fetchMock);
  probeGate.reset();
  mockLoadSource.mockClear();
  mockAttachMedia.mockClear();
  mockDestroy.mockClear();
});

afterEach(() => {
  vi.unstubAllGlobals();
});

describe('PlayerPage playback mode', () => {
  it('takes the direct path and never polls transcode status for a direct stream', async () => {
    /*
     * AGENTS.md, Player invariants: "Direct streams must remain isolated from
     * transcoding status/polling logic." A direct play has no transcode to wait
     * for. This is asserted rather than assumed, because the natural
     * implementation polls unconditionally and the failure is invisible until
     * someone reads the network tab.
     */
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) {
        return jsonResponse({
          container: 'mp4',
          duration: 900,
          direct_play: true,
          needs_transcode: false,
          is_transcode_ready: false,
        });
      }
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 0, duration: 900 });
      throw new Error(`unexpected request: ${url}`);
    });

    renderPlayer();

    await waitFor(() => {
      expect(screen.getByTestId('player')).toHaveAttribute('data-mode', 'direct');
    });

    // Give any stray poll a chance to fire before asserting its absence.
    await new Promise((resolve) => setTimeout(resolve, 50));

    const requested = fetchMock.mock.calls.map((call) => String(call[0]));
    expect(requested.some((url) => url.includes('/api/transcode-status/'))).toBe(false);
  });

  it('polls transcode status while an HLS cache is still building', async () => {
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) {
        return jsonResponse({
          container: 'matroska',
          duration: 900,
          direct_play: false,
          needs_transcode: true,
          is_transcode_ready: false,
        });
      }
      if (url.startsWith('/api/transcode-status/')) {
        return jsonResponse({
          status: 'building',
          percent: 42,
          remaining: 90,
          encoded: 0,
          duration: 900,
          speed: 2.4,
        });
      }
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 0, duration: 900 });
      throw new Error(`unexpected request: ${url}`);
    });

    renderPlayer();

    await waitFor(() => {
      expect(screen.getByTestId('player')).toHaveAttribute('data-mode', 'hls');
    });

    await waitFor(() => {
      const requested = fetchMock.mock.calls.map((call) => String(call[0]));
      expect(requested.some((url) => url.includes('/api/transcode-status/'))).toBe(true);
    });

    // The waiting state must be visible, not a silent blank player.
    expect(await screen.findByText(/building a transcode/i)).toBeInTheDocument();
  });

  it('surfaces a probe failure instead of rendering an empty player', async () => {
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) return jsonResponse({}, 404);
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 0, duration: 0 });
      throw new Error(`unexpected request: ${url}`);
    });

    renderPlayer();

    expect(await screen.findByRole('alert')).toHaveTextContent(/playback unavailable/i);
  });
});

/*
 * Resume and progress persistence. jsdom gives a <video> no duration and no
 * seekable media, so the element's properties are stubbed per test.
 */
function stubVideo({ duration, currentTime = 0 }: { duration: number; currentTime?: number }) {
  let time = currentTime;
  Object.defineProperty(HTMLMediaElement.prototype, 'duration', {
    configurable: true,
    get: () => duration,
  });
  Object.defineProperty(HTMLMediaElement.prototype, 'currentTime', {
    configurable: true,
    get: () => time,
    set: (value: number) => {
      time = value;
    },
  });
  return {
    get currentTime() {
      return time;
    },
  };
}

function directPlayPayload() {
  return {
    container: 'mp4',
    duration: 3600,
    direct_play: true,
    needs_transcode: false,
    is_transcode_ready: false,
  };
}

describe('PlayerPage resume', () => {
  beforeEach(() => {
    // Remove any property stubs left by a previous test.
    Reflect.deleteProperty(HTMLMediaElement.prototype, 'duration');
    Reflect.deleteProperty(HTMLMediaElement.prototype, 'currentTime');
  });

  it('resumes a meaningful saved position', async () => {
    const video = stubVideo({ duration: 3600, currentTime: 0 });
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) return jsonResponse(directPlayPayload());
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 1200, duration: 3600 });
      throw new Error(`unexpected request: ${url}`);
    });

    renderPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    // jsdom never fires this on its own once `src` is assigned.
    const element = document.querySelector('video') as HTMLVideoElement;
    fireEvent.loadedMetadata(element);

    await waitFor(() => expect(video.currentTime).toBe(1200));
  });

  it('does not resume a position under the 30s threshold', async () => {
    const video = stubVideo({ duration: 3600, currentTime: 0 });
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) return jsonResponse(directPlayPayload());
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      // 12s in - the viewer has barely started.
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 12, duration: 3600 });
      throw new Error(`unexpected request: ${url}`);
    });

    renderPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    fireEvent.loadedMetadata(document.querySelector('video') as HTMLVideoElement);
    await new Promise((resolve) => setTimeout(resolve, 30));
    expect(video.currentTime).toBe(0);
  });

  it('does not resume a position within the final 3% of the title', async () => {
    const video = stubVideo({ duration: 3600, currentTime: 0 });
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) return jsonResponse(directPlayPayload());
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      // 3580 / 3600 = 99.4% - effectively finished.
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 3580, duration: 3600 });
      throw new Error(`unexpected request: ${url}`);
    });

    renderPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    fireEvent.loadedMetadata(document.querySelector('video') as HTMLVideoElement);
    await new Promise((resolve) => setTimeout(resolve, 30));
    expect(video.currentTime).toBe(0);
  });

  it('starts at zero when there is no saved progress', async () => {
    const video = stubVideo({ duration: 3600, currentTime: 0 });
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) return jsonResponse(directPlayPayload());
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 0, duration: 3600 });
      throw new Error(`unexpected request: ${url}`);
    });

    renderPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    fireEvent.loadedMetadata(document.querySelector('video') as HTMLVideoElement);
    await new Promise((resolve) => setTimeout(resolve, 30));
    expect(video.currentTime).toBe(0);
  });

  it('persists the position when the player unmounts', async () => {
    stubVideo({ duration: 3600, currentTime: 600 });
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) return jsonResponse(directPlayPayload());
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 600, duration: 3600 });
      if (url === '/api/progress')
        return jsonResponse({ ok: true }, 200);
      throw new Error(`unexpected request: ${url}`);
    });

    const { unmount } = renderPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    // Mirror a real session: timeupdate fires during playback, which is what
    // keeps the persisted position current.
    fireEvent.loadedMetadata(document.querySelector('video') as HTMLVideoElement);
    fireEvent.timeUpdate(document.querySelector('video') as HTMLVideoElement);

    unmount();

    await waitFor(() => {
      const posts = fetchMock.mock.calls.filter(
        (call) => String(call[0]) === '/api/progress' && call[1]?.method === 'POST',
      );
      expect(posts).toHaveLength(1);
      expect(posts[0][1].body).toContain('"position":600');
    });
  });
});

describe('PlayerPage extended controls & telemetry', () => {
  beforeEach(() => {
    Reflect.deleteProperty(HTMLMediaElement.prototype, 'duration');
    Reflect.deleteProperty(HTMLMediaElement.prototype, 'currentTime');
  });

  function setupStandardPlayer() {
    stubVideo({ duration: 3600, currentTime: 100 });
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) return jsonResponse(directPlayPayload());
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 100, duration: 3600 });
      throw new Error(`unexpected request: ${url}`);
    });
    return renderPlayer();
  }

  it('renders consolidated non-wrapping bottom controls with zero top-right icons and Fullscreen rightmost', async () => {
    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    const controls = document.getElementById('controls')!;
    expect(controls).toBeInTheDocument();
    expect(controls.className).toContain('px-2.5');
    expect(controls.className).toContain('pb-1.5');

    // Zero top-right #full outside #controls; exactly one #full inside #controls
    const allFullBtns = document.querySelectorAll('#full');
    expect(allFullBtns).toHaveLength(1);
    expect(controls.contains(allFullBtns[0])).toBe(true);

    // Single non-wrapping row and mobile time row above seekbar
    const controlsRow = screen.getByTestId('controls-row');
    expect(controlsRow.className).toContain('flex-nowrap');
    expect(screen.getByTestId('mobile-time-row')).toBeInTheDocument();

    // Desktop-only buttons keep DOM IDs with hidden md:inline-flex
    expect(document.getElementById('restartBtn')?.className).toContain('md:inline-flex');
    expect(document.getElementById('skipBackBtn')?.className).toContain('md:inline-flex');
    expect(document.getElementById('skipForwardBtn')?.className).toContain('md:inline-flex');
    expect(document.getElementById('play')).toBeInTheDocument();
    expect(document.getElementById('mute')).toBeInTheDocument();
    expect(document.getElementById('volume')?.className).toContain('hidden');
    expect(document.getElementById('volumePercent')?.className).toContain('hidden');
    expect(document.getElementById('speed')).toBeInTheDocument();
    expect(document.getElementById('qualityBtn')).toBeInTheDocument();
    expect(document.getElementById('castBtn')).toBeInTheDocument();
    expect(document.getElementById('settingsBtn')).toBeInTheDocument();
    expect(document.getElementById('full')).toBeInTheDocument();

    // Removed standalone bottom-bar controls moved into Gear
    expect(document.getElementById('ccMergedPill')).toBeNull();
    expect(document.getElementById('pipBtn')).toBeNull();
    expect(document.getElementById('nerdStatsBtn')).toBeNull();
    expect(document.getElementById('shortcutsBtn')).toBeNull();
    expect(document.getElementById('aspectBtn')).toBeNull();
    expect(document.getElementById('rotateBtn')).toBeNull();

    // Fullscreen (#full) is strictly rightmost in the bottom control bar, after #settingsBtn, after #castBtn
    const rowButtons = Array.from(controlsRow.querySelectorAll('button')).filter(
      (btn) => !btn.closest('#playerSettingsMenu'),
    );
    expect(rowButtons[rowButtons.length - 1]?.id).toBe('full');
    expect(rowButtons[rowButtons.length - 2]?.id).toBe('settingsBtn');
    expect(rowButtons[rowButtons.length - 3]?.id).toBe('castBtn');
  });

  it('defaults Aspect Ratio to Fit, allows switching via Gear menu, and persists media_aspect_mode', async () => {
    const store = new Map<string, string>([['media_aspect_mode', '16:9']]);
    const setItem = vi.fn((k: string, v: string) => store.set(k, v));
    const removeItem = vi.fn();
    vi.stubGlobal('localStorage', {
      getItem: vi.fn((k: string) => store.get(k) ?? null),
      setItem,
      removeItem,
    });

    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    const video = document.getElementById('video')!;
    // Restores saved aspect mode on mount without clearing it
    expect(removeItem).not.toHaveBeenCalledWith('media_aspect_mode');
    expect(video.className).toContain('aspect-16-9');
    expect(video).toHaveAttribute('data-aspect-mode', '16:9');

    // Open Gear -> Aspect Ratio -> select Fit
    fireEvent.click(document.getElementById('settingsBtn')!);
    fireEvent.click(screen.getByTestId('settings-root-aspect'));
    fireEvent.click(screen.getByTestId('settings-aspect-fit'));

    expect(setItem).toHaveBeenCalledWith('media_aspect_mode', 'fit');
    expect(video.className).toContain('aspect-fit');
    expect(video).toHaveAttribute('data-aspect-mode', 'fit');
    expect(document.getElementById('playerHud')?.textContent).toBe('Aspect: Fit');
  });

  it('safely falls back if Web Audio Channel Mode fails on CORS or unsupported AudioContext', async () => {
    class ThrowingAudioContext {
      constructor() {
        throw new Error('CORS MediaElementAudioSource error');
      }
    }
    vi.stubGlobal('AudioContext', ThrowingAudioContext);

    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    fireEvent.click(document.getElementById('settingsBtn')!);
    fireEvent.click(screen.getByTestId('settings-root-audio'));
    fireEvent.click(screen.getByTestId('settings-audio-channel-mono'));

    expect(document.getElementById('playerHud')?.textContent).toBe(
      'Channel mode unavailable for this stream',
    );
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('lazily attaches Web Audio Channel Mode (Stereo/Mono) and exposes HLS multi-audio tracks', async () => {
    const connectSpy = vi.fn();
    const disconnectSpy = vi.fn();
    const createdNodes: Array<{ channelCount: number; channelCountMode: string }> = [];
    const ctxConstructed = vi.fn();

    class MockAudioContext {
      state = 'running';
      destination = {};
      constructor() {
        ctxConstructed();
      }
      resume = vi.fn().mockResolvedValue(undefined);
      close = vi.fn().mockResolvedValue(undefined);
      createMediaElementSource = vi.fn(() => ({
        connect: connectSpy,
        disconnect: disconnectSpy,
      }));
      createGain = vi.fn(() => {
        const node = {
          channelCount: 2,
          channelCountMode: 'max',
          channelInterpretation: 'speakers',
          connect: connectSpy,
          disconnect: disconnectSpy,
        };
        createdNodes.push(node);
        return node;
      });
    }
    vi.stubGlobal('AudioContext', MockAudioContext);

    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    // Lazy: AudioContext is NOT constructed on mount
    expect(ctxConstructed).not.toHaveBeenCalled();

    fireEvent.click(document.getElementById('settingsBtn')!);
    fireEvent.click(screen.getByTestId('settings-root-audio'));
    fireEvent.click(screen.getByTestId('settings-audio-channel-stereo'));

    expect(ctxConstructed).toHaveBeenCalledTimes(1);
    expect(createdNodes[0]?.channelCount).toBe(2);
    expect(createdNodes[0]?.channelCountMode).toBe('explicit');
    expect(document.getElementById('playerHud')?.textContent).toBe('Channel: Stereo');

    fireEvent.click(document.getElementById('settingsBtn')!);
    fireEvent.click(screen.getByTestId('settings-root-audio'));
    fireEvent.click(screen.getByTestId('settings-audio-channel-mono'));

    // Reuses single AudioContext + MediaElementAudioSourceNode
    expect(ctxConstructed).toHaveBeenCalledTimes(1);
    expect(createdNodes[0]?.channelCount).toBe(1);
    expect(document.getElementById('playerHud')?.textContent).toBe('Channel: Mono');
  });

  it('does not toggle video play/pause when clicking Gear or dismissing open settings menu via shell', async () => {
    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    vi.useFakeTimers();
    try {
      const video = document.getElementById('video') as HTMLVideoElement;
      const playSpy = vi.spyOn(video, 'play').mockResolvedValue(undefined);
      const pauseSpy = vi.spyOn(video, 'pause').mockImplementation(() => {});
      playSpy.mockClear();
      pauseSpy.mockClear();

      const settingsBtn = document.getElementById('settingsBtn')!;
      fireEvent.pointerDown(settingsBtn);
      fireEvent.click(settingsBtn);
      expect(screen.getByTestId('player-settings-menu')).toHaveAttribute('data-open', 'true');

      // Click shell backdrop to dismiss open settings menu
      const shell = document.getElementById('shell')!;
      fireEvent.pointerDown(shell);
      fireEvent.click(shell);

      vi.advanceTimersByTime(350);
      expect(playSpy).not.toHaveBeenCalled();
      expect(pauseSpy).not.toHaveBeenCalled();
    } finally {
      vi.useRealTimers();
    }
  });

  it('updates volume percentage indicator and progressive fill slider', async () => {
    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    const volumeSlider = document.getElementById('volume') as HTMLInputElement;
    const volumePercent = document.getElementById('volumePercent')!;

    expect(volumePercent.textContent).toBe('100%');
    expect(volumeSlider.style.background).toContain('100%');

    // Change volume to 0.5
    fireEvent.change(volumeSlider, { target: { value: '0.5' } });
    expect(volumePercent.textContent).toBe('50%');
    expect(volumeSlider.style.background).toContain('50%');
    expect(document.getElementById('playerHud')?.textContent).toBe('🔊 50%');
  });

  it('renders movie details section below player shell', async () => {
    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    const watchInfo = document.querySelector('main.watch-info');
    expect(watchInfo).toBeInTheDocument();

    // Ensure watchInfo is outside #shell
    const shell = document.getElementById('shell')!;
    expect(shell.contains(watchInfo)).toBe(false);

    expect(screen.getByRole('heading', { level: 1 })).toBeInTheDocument();
    expect(screen.getByText('← Back to Details')).toBeInTheDocument();
    expect(screen.getByText("← Anis' Home Media Server")).toBeInTheDocument();
  });

  it('toggles Nerd Stats HUD via Gear Playback Tools and keyboard shortcut', async () => {
    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    expect(document.getElementById('nerdStatsHud')).toBeNull();

    // Open via Gear -> Playback Tools -> Stats for Nerds
    fireEvent.click(document.getElementById('settingsBtn')!);
    fireEvent.click(screen.getByTestId('settings-root-tools'));
    fireEvent.click(screen.getByTestId('settings-tool-nerd-stats'));
    expect(document.getElementById('nerdStatsHud')).toBeInTheDocument();

    // Close via 'Escape'
    fireEvent.keyDown(window, { key: 'Escape' });
    expect(document.getElementById('nerdStatsHud')).toBeNull();

    // Toggle via 'n' key
    fireEvent.keyDown(window, { key: 'n' });
    expect(document.getElementById('nerdStatsHud')).toBeInTheDocument();

    // Close via close button
    const closeBtn = document.getElementById('closeNerdStats')!;
    fireEvent.click(closeBtn);
    expect(document.getElementById('nerdStatsHud')).toBeNull();
  });

  it('toggles Shortcuts modal via Gear Playback Tools and ? shortcut', async () => {
    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    expect(document.getElementById('shortcutsModal')).toBeNull();

    // Open via Gear -> Playback Tools -> Shortcuts & Gestures
    fireEvent.click(document.getElementById('settingsBtn')!);
    fireEvent.click(screen.getByTestId('settings-root-tools'));
    fireEvent.click(screen.getByTestId('settings-tool-shortcuts'));
    expect(document.getElementById('shortcutsModal')).toBeInTheDocument();

    // Close via 'Escape'
    fireEvent.keyDown(window, { key: 'Escape' });
    expect(document.getElementById('shortcutsModal')).toBeNull();

    // Open via '?' key
    fireEvent.keyDown(window, { key: '?' });
    expect(document.getElementById('shortcutsModal')).toBeInTheDocument();
  });

  it('renders preloader and seek ripples in player shell', async () => {
    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    const preloader = document.getElementById('playerPreloader');
    expect(preloader).not.toBeNull();

    const leftRipple = document.getElementById('seekRippleLeft');
    const rightRipple = document.getElementById('seekRippleRight');
    expect(leftRipple).not.toBeNull();
    expect(rightRipple).not.toBeNull();
    expect(leftRipple).toHaveAttribute('hidden');
    expect(rightRipple).toHaveAttribute('hidden');
  });

  it('triggers ripples on skip back and skip forward', async () => {
    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    const skipBackBtn = document.getElementById('skipBackBtn')!;
    const skipForwardBtn = document.getElementById('skipForwardBtn')!;

    // Skip back triggers left ripple
    fireEvent.click(skipBackBtn);
    expect(document.getElementById('seekRippleLeft')).not.toHaveAttribute('hidden');

    // Skip forward triggers right ripple
    fireEvent.click(skipForwardBtn);
    expect(document.getElementById('seekRippleRight')).not.toHaveAttribute('hidden');
  });

  it('triggers left and right ripples on double-tap zones', async () => {
    setupStandardPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    const shell = document.getElementById('shell')!;
    vi.spyOn(shell, 'getBoundingClientRect').mockReturnValue({
      left: 0,
      top: 0,
      width: 1000,
      height: 600,
      right: 1000,
      bottom: 600,
      x: 0,
      y: 0,
      toJSON: () => {},
    });

    // Double-tap left zone (clientX = 200 < 400)
    fireEvent.click(shell, { clientX: 200, clientY: 300 });
    fireEvent.click(shell, { clientX: 200, clientY: 300 });

    expect(document.getElementById('seekRippleLeft')).not.toHaveAttribute('hidden');

    // Double-tap right zone (clientX = 800 > 600)
    fireEvent.click(shell, { clientX: 800, clientY: 300 });
    fireEvent.click(shell, { clientX: 800, clientY: 300 });

    expect(document.getElementById('seekRippleRight')).not.toHaveAttribute('hidden');
  });

  it('locks playback behind TranscodeGate when media requires transcoding and is not 100% ready', async () => {
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) {
        return jsonResponse({
          container: 'matroska',
          duration: 900,
          direct_play: false,
          needs_transcode: true,
          is_transcode_ready: false,
        });
      }
      if (url.startsWith('/api/transcode-status/')) {
        return jsonResponse({
          status: 'transcoding',
          percent: 55,
          remaining: 60,
          encoded: 495,
          duration: 900,
          speed: 2.1,
        });
      }
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 0, duration: 900 });
      throw new Error(`unexpected request: ${url}`);
    });

    renderPlayer();

    expect(await screen.findByRole('region', { name: /transcode progress gate/i })).toBeInTheDocument();
    expect(await screen.findByText(/Dual AMD GPU Transcoder Active/i)).toBeInTheDocument();
    expect(await screen.findByText(/Transcoding 55%/i)).toBeInTheDocument();

    const shell = document.getElementById('shell');
    expect(shell).toHaveStyle({ display: 'none' });
  });

  it('opens CastModal on cast button click and switches to CastBar upon device selection', async () => {
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = typeof input === 'string' ? input : input.toString();
      if (url.startsWith('/api/media-info/')) {
        return jsonResponse({
          filename: 'test.mp4',
          container: 'mp4',
          duration: 3600,
          direct_play: true,
          needs_transcode: false,
          is_transcode_ready: true,
        });
      }
      if (url.startsWith('/api/seek-preview-meta/')) {
        return jsonResponse({ duration: 3600, interval: 10, count: 360, base_url: '/seek-preview/test.mp4' });
      }
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 0, duration: 3600 });
      if (url.startsWith('/api/cast/devices')) {
        return jsonResponse({
          ok: true,
          devices: [
            {
              id: 'dlna:samsung-tv-1',
              name: 'Living Room TV',
              kind: 'dlna',
              model: 'Samsung QLED',
              ip: '192.168.1.100',
            },
          ],
          scanning: false,
        });
      }
      if (url.startsWith('/api/cast/play')) {
        return jsonResponse({ ok: true, device: 'Living Room TV' });
      }
      if (url.startsWith('/api/cast/status')) {
        return jsonResponse({ ok: true, state: 'playing', position: 10, duration: 3600, volume: 80 });
      }
      if (url.startsWith('/api/cast/control')) {
        return jsonResponse({ ok: true });
      }
      throw new Error(`unexpected request: ${url}`);
    });

    renderPlayer();

    const castBtn = await screen.findByRole('button', { name: /cast to smart tv/i });
    expect(castBtn).toBeInTheDocument();
    fireEvent.click(castBtn);

    // CastModal is open
    expect(await screen.findByRole('dialog', { name: /cast to device/i })).toBeInTheDocument();
    const deviceItem = await screen.findByRole('button', { name: /living room tv/i });
    fireEvent.click(deviceItem);

    // CastBar is now active
    expect(await screen.findByRole('region', { name: /active cast remote controller/i })).toBeInTheDocument();
    expect(screen.getByText('Living Room TV')).toBeInTheDocument();

    const shell = document.getElementById('shell');
    expect(shell).toHaveStyle({ display: 'none' });
  });
});

describe('PlayerPage quality ladder & switching', () => {
  beforeEach(() => {
    Reflect.deleteProperty(HTMLMediaElement.prototype, 'duration');
    Reflect.deleteProperty(HTMLMediaElement.prototype, 'currentTime');
  });

  function qualityLadderPayload() {
    return {
      container: 'matroska',
      duration: 3600,
      direct_play: false,
      needs_transcode: true,
      is_transcode_ready: true,
      quality_ladder: [
        {
          label: '1080p',
          quality: '1080p',
          height: 1080,
          width: 1920,
          bitrate: 4500000,
          is_direct: false,
          is_ready: true,
          hls_url: '/hls/test/1080p/playlist.m3u8',
        },
        {
          label: '720p',
          quality: '720p',
          height: 720,
          width: 1280,
          bitrate: 2500000,
          is_direct: false,
          is_ready: false,
          hls_url: '/hls/test/720p/playlist.m3u8',
        },
      ],
    };
  }

  function setupLadderPlayer() {
    stubVideo({ duration: 3600, currentTime: 250 });
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) return jsonResponse(qualityLadderPayload());
      if (url.startsWith('/api/seek-preview-meta/')) {
        return jsonResponse({ duration: 3600, interval: 10, count: 360, base_url: '/seek-preview/test.mp4' });
      }
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 250, duration: 3600 });
      if (url.includes('/api/transcode/start/')) {
        return jsonResponse({ ok: true, status: 'started' });
      }
      throw new Error(`unexpected request: ${url}`);
    });
    return renderPlayer();
  }

  it('renders #qualityBtn in controls and opens QualitySelectorModal with ladder options', async () => {
    setupLadderPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    const qualityBtn = document.getElementById('qualityBtn');
    expect(qualityBtn).toBeInTheDocument();
    expect(qualityBtn?.textContent).toContain('AUTO');

    // Click qualityBtn to open modal
    fireEvent.click(qualityBtn!);
    expect(await screen.findByRole('dialog', { name: /playback quality/i })).toBeInTheDocument();

    // Verify ladder items are rendered with renamed labels
    expect(screen.getByTestId('quality-opt-auto')).toBeInTheDocument();
    expect(screen.getByTestId('quality-opt-1080p')).toHaveTextContent('1080p (FHD)');
    expect(screen.getByTestId('quality-opt-720p')).toHaveTextContent('720p (HD)');
  });

  it('switches to ready quality tier, updates stream source, and preserves currentTime', async () => {
    setupLadderPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    const qualityBtn = document.getElementById('qualityBtn')!;
    fireEvent.click(qualityBtn);

    const opt1080p = await screen.findByTestId('quality-opt-1080p');
    fireEvent.click(opt1080p);

    // Modal closes
    await waitFor(() => {
      expect(screen.queryByRole('dialog', { name: /playback quality/i })).not.toBeInTheDocument();
    });

    // Badge updates to FHD
    expect(qualityBtn.textContent).toContain('FHD');

    // Hls loads 1080p playlist
    await waitFor(() => {
      expect(mockLoadSource).toHaveBeenCalledWith(
        expect.stringContaining('/1080p/playlist.m3u8'),
      );
    });

    // Simulating metadata loaded restores seek position
    const video = document.querySelector('video') as HTMLVideoElement;
    fireEvent.loadedMetadata(video);
    expect(video.currentTime).toBe(250);
  });

  it('disables non-ready quality tier and disallows on-demand transcode', async () => {
    setupLadderPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    const qualityBtn = document.getElementById('qualityBtn')!;
    fireEvent.click(qualityBtn);

    const opt720p = await screen.findByTestId('quality-opt-720p');
    expect(opt720p).toBeDisabled();
    expect(within(opt720p).getByText('Requires Pre-Transcode')).toBeInTheDocument();

    fireEvent.click(opt720p);

    // Assert no on-demand transcode call was dispatched
    const transcodeCalls = fetchMock.mock.calls.filter((call) =>
      String(call[0]).includes('/api/transcode/start/'),
    );
    expect(transcodeCalls.length).toBe(0);
  });

  it('toggles Quality modal via keyboard shortcut q and dismisses with Escape', async () => {
    setupLadderPlayer();
    await waitFor(() => expect(screen.getByTestId('player')).toBeInTheDocument());

    expect(screen.queryByRole('dialog', { name: /playback quality/i })).not.toBeInTheDocument();

    // Open via 'q'
    fireEvent.keyDown(window, { key: 'q' });
    expect(await screen.findByRole('dialog', { name: /playback quality/i })).toBeInTheDocument();

    // Close via 'Escape'
    fireEvent.keyDown(window, { key: 'Escape' });
    await waitFor(() => {
      expect(screen.queryByRole('dialog', { name: /playback quality/i })).not.toBeInTheDocument();
    });
  });
});

/*
 * Issue 14.3 — the media source must be attached without user interaction.
 *
 * This is an *ordering* regression, and it is invisible to every assertion that
 * only looks at `data-mode`: the page renders the right mode, the right title
 * and a plausible duration from `/api/media-info`, while the <video> element has
 * no `src` at all. The probe resolves in two commits — media-info first, the
 * browser-capability verdict second — and the <video> only mounts on the second.
 * An effect that gates on `videoRef.current` therefore runs once into a `null`
 * and never runs again, because no dependency changed when the element arrived.
 * `play()` on a source-less element resolves and waits forever: the reported
 * "pressing play does nothing, stays at 0:00", with no console error and no
 * failed request.
 */
describe('PlayerPage source attachment (Issue 14.3)', () => {
  const expectedSrc = `/media/${FILENAME.split('/').map(encodeURIComponent).join('/')}`;

  function stashProbe() {
    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) return jsonResponse(directPlayPayload());
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 0, duration: 3600 });
      if (url.startsWith('/api/seek-preview-meta/')) {
        return jsonResponse({ duration: 3600, interval: 10, count: 360, base_url: '/seek-preview/test.mp4' });
      }
      throw new Error(`unexpected request: ${url}`);
    });
  }

  it('attaches the direct-play source when the <video> mounts after the probe resolves', async () => {
    const releaseProbe = probeGate.hold();
    stashProbe();

    const { container } = renderPlayer();

    // Commit A: media-info has landed, the capability verdict has not. The page
    // is still the "Probing media…" skeleton, so there is no <video> to attach
    // a source to — and the effect runs here, into a null ref.
    await waitFor(() => expect(fetchMock).toHaveBeenCalled());
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(container.querySelector('#video')).toBeNull();

    // Commit B: the verdict lands and the element mounts. Nothing the effect
    // depends on changed at this moment, so only an effect that can see the
    // element itself will run again.
    releaseProbe();
    const video = await waitFor(() => {
      const el = container.querySelector('#video');
      expect(el).not.toBeNull();
      return el!;
    });

    await waitFor(() => {
      expect(video).toHaveAttribute('src', expectedSrc);
    });
  });

  it('tracks Picture-in-Picture state in Gear Playback Tools, so the PiP listeners are still bound', async () => {
    stashProbe();

    const { container } = renderPlayer();
    await waitFor(() => {
      expect(screen.getByTestId('player')).toHaveAttribute('data-mode', 'direct');
    });

    const video = container.querySelector('#video');
    expect(video).not.toBeNull();

    fireEvent.click(document.getElementById('settingsBtn')!);
    fireEvent.click(screen.getByTestId('settings-root-tools'));
    expect(screen.getByTestId('settings-tool-pip')).toHaveAttribute('aria-checked', 'false');

    fireEvent(video!, new Event('enterpictureinpicture'));
    await waitFor(() => {
      expect(screen.getByTestId('settings-tool-pip')).toHaveAttribute('aria-checked', 'true');
    });

    fireEvent(video!, new Event('leavepictureinpicture'));
    await waitFor(() => {
      expect(screen.getByTestId('settings-tool-pip')).toHaveAttribute('aria-checked', 'false');
    });
  });
});

describe('PlayerPage mixed-codec HLS ABR isolation & error recovery', () => {
  it('identifies video codec families and prunes incompatible levels in descending order', () => {
    expect(hlsVideoCodecFamily({ videoCodec: 'hvc1.1.6.L153.B0' })).toBe('hvc1');
    expect(hlsVideoCodecFamily({ codecs: 'hev1.1.6.L150.B0,mp4a.40.2' })).toBe('hvc1');
    expect(hlsVideoCodecFamily({ codecs: 'avc1.640028,mp4a.40.2' })).toBe('avc1');
    expect(hlsVideoCodecFamily({ codecs: 'mp4a.40.2' })).toBeNull();

    const mixedLevels = [
      { codecs: 'hvc1.1.6.L153.B0,mp4a.40.2' }, // 0: 2160p HEVC
      { codecs: 'avc1.640032,mp4a.40.2' },      // 1: 1440p H.264
      { codecs: 'avc1.640028,mp4a.40.2' },      // 2: 1080p H.264
      { codecs: 'avc1.64001f,mp4a.40.2' },      // 3: 720p H.264
    ];
    expect(findIncompatibleHlsLevelIndices(mixedLevels, 'avc1')).toEqual([0]);

    // Single codec family leaves all levels untouched
    expect(findIncompatibleHlsLevelIndices(mixedLevels.slice(1), 'avc1')).toEqual([]);
  });

  it('prunes hvc1 levels on MANIFEST_PARSED in auto mode and surfaces unrecoverable media errors', async () => {
    mockHlsHandlers.clear();
    mockRemoveLevel.mockClear();
    mockRecoverMediaError.mockClear();
    mockStartLoad.mockClear();

    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) {
        return jsonResponse({
          direct_play: false,
          needs_transcode: true,
          is_transcode_ready: true,
          container: 'mkv',
          video_codec: 'hevc',
          audio_codec: 'dts',
          duration: 3600,
          quality_ladder: [
            { quality: '2160p', label: '2160p', width: 3840, height: 2160, bitrate: 14000000, is_direct: false, is_ready: true, hls_url: '/hls/test.mkv/2160p/playlist.m3u8' },
            { quality: '1440p', label: '1440p', width: 2560, height: 1440, bitrate: 8000000, is_direct: false, is_ready: true, hls_url: '/hls/test.mkv/1440p/playlist.m3u8' },
          ],
        });
      }
      if (url.startsWith('/api/movie/')) return jsonResponse({ movie: null });
      if (url.startsWith('/api/seek-preview-meta/')) return jsonResponse({ duration: 3600, interval: 10, count: 360, base_url: '/seek-preview/test.mkv' });
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 0, duration: 3600 });
      throw new Error(`unexpected request: ${url}`);
    });

    renderPlayer();
    await waitFor(() => expect(mockHlsHandlers.has('hlsManifestParsed')).toBe(true));

    const onManifestParsed = mockHlsHandlers.get('hlsManifestParsed')!;
    act(() => {
      onManifestParsed('hlsManifestParsed', {
        levels: [
          { videoCodec: 'hvc1.1.6.L153.B0' },
          { videoCodec: 'avc1.640032' },
          { videoCodec: 'avc1.64001f' },
        ],
      });
    });

    expect(mockRemoveLevel).toHaveBeenCalledTimes(1);
    expect(mockRemoveLevel).toHaveBeenCalledWith(0);
    expect(mockStartLoad).toHaveBeenCalledTimes(1);

    // First fatal MEDIA_ERROR tries recoverMediaError once; second surfaces playback error
    const onError = mockHlsHandlers.get('hlsError')!;
    act(() => {
      onError('hlsError', { fatal: true, type: 'mediaError', details: 'bufferAppendError' });
    });
    expect(mockRecoverMediaError).toHaveBeenCalledTimes(1);

    act(() => {
      onError('hlsError', { fatal: true, type: 'mediaError', details: 'bufferAppendError' });
    });
    expect(await screen.findByRole('alert')).toHaveTextContent('Adaptive playback failed: bufferAppendError');
  });

  it('prefers hls.js over native canPlayType when Hls.isSupported() is true (Chrome/Brave 158+)', async () => {
    mockLoadSource.mockClear();
    mockAttachMedia.mockClear();
    const canPlaySpy = vi
      .spyOn(HTMLMediaElement.prototype, 'canPlayType')
      .mockImplementation((type: string) =>
        type === 'application/vnd.apple.mpegurl' ? 'maybe' : '',
      );

    try {
      fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.startsWith('/api/media-info/')) {
          return jsonResponse({
            direct_play: false,
            needs_transcode: true,
            is_transcode_ready: true,
            container: 'mkv',
            video_codec: 'hevc',
            audio_codec: 'dts',
            duration: 3600,
          });
        }
        if (url.startsWith('/api/movie/')) return jsonResponse({ movie: null });
        if (url.startsWith('/api/seek-preview-meta/')) return jsonResponse({ duration: 3600, interval: 10, count: 360, base_url: '/seek-preview/test.mkv' });
        if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
        if (url.startsWith('/api/progress?')) return jsonResponse({ position: 0, duration: 3600 });
        throw new Error(`unexpected request: ${url}`);
      });

      renderPlayer();
      await waitFor(() => {
        expect(mockLoadSource).toHaveBeenCalledWith(expect.stringContaining('/master.m3u8'));
      });
      expect(mockAttachMedia).toHaveBeenCalled();
    } finally {
      canPlaySpy.mockRestore();
    }
  });

  it('passes active playback position to hls.js startLoad when switching to 1440p', async () => {
    mockHlsHandlers.clear();
    mockStartLoad.mockClear();
    mockLoadSource.mockClear();

    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) {
        return jsonResponse({
          direct_play: false,
          needs_transcode: true,
          is_transcode_ready: true,
          container: 'mkv',
          video_codec: 'hevc',
          audio_codec: 'dts',
          duration: 3600,
          quality_ladder: [
            { quality: '1440p', label: '1440p', width: 2560, height: 1440, bitrate: 8000000, is_direct: false, is_ready: true, hls_url: '/hls/test.mkv/1440p/playlist.m3u8' },
            { quality: '1080p', label: '1080p', width: 1920, height: 1080, bitrate: 4500000, is_direct: false, is_ready: true, hls_url: '/hls/test.mkv/1080p/playlist.m3u8' },
          ],
        });
      }
      if (url.startsWith('/api/movie/')) return jsonResponse({ movie: null });
      if (url.startsWith('/api/seek-preview-meta/')) return jsonResponse({ duration: 3600, interval: 10, count: 360, base_url: '/seek-preview/test.mkv' });
      if (url.startsWith('/api/subtitles/')) return jsonResponse({ tracks: [] });
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 0, duration: 3600 });
      throw new Error(`unexpected request: ${url}`);
    });

    const { container } = renderPlayer();
    await waitFor(() => expect(mockHlsHandlers.has('hlsManifestParsed')).toBe(true));

    // Initial load at 0 starts with -1
    mockHlsHandlers.get('hlsManifestParsed')!('hlsManifestParsed', { levels: [] });
    expect(mockStartLoad).toHaveBeenLastCalledWith(-1);

    // Advance video currentTime to 65s and switch to 1440p
    const video = container.querySelector('video')!;
    Object.defineProperty(video, 'currentTime', { value: 65, writable: true, configurable: true });

    mockStartLoad.mockClear();
    mockHlsHandlers.clear();
    fireEvent.click(container.querySelector('#qualityBtn')!);
    fireEvent.click(await screen.findByTestId('quality-opt-1440p'));

    await waitFor(() => expect(mockHlsHandlers.has('hlsManifestParsed')).toBe(true));
    expect(mockLoadSource).toHaveBeenLastCalledWith(expect.stringContaining('/1440p/playlist.m3u8'));
    mockHlsHandlers.get('hlsManifestParsed')!('hlsManifestParsed', { levels: [] });
    expect(mockStartLoad).toHaveBeenLastCalledWith(65);
  });

  it('retries embedded subtitle fetch on 202 Accepted with Retry-After and populates track src', async () => {
    let embeddedAttempts = 0;

    fetchMock.mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith('/api/media-info/')) {
        return jsonResponse({
          direct_play: true,
          needs_transcode: false,
          container: 'mp4',
          video_codec: 'h264',
          audio_codec: 'aac',
          duration: 120,
          quality_ladder: [],
        });
      }
      if (url.startsWith('/api/movie/')) return jsonResponse({ movie: null });
      if (url.startsWith('/api/seek-preview-meta/')) {
        return jsonResponse({ duration: 120, interval: 10, count: 12, base_url: '/seek-preview/test.mp4' });
      }
      if (url.startsWith('/api/subtitles/')) {
        return jsonResponse({
          tracks: [
            {
              id: 'embed:3',
              name: 'embedded_3.vtt',
              src: '/subtitles/embedded/odyssey.mkv/3.vtt',
              lang: 'en',
              label: 'English (Embedded)',
              default: true,
            },
          ],
        });
      }
      if (url === '/subtitles/embedded/odyssey.mkv/3.vtt') {
        embeddedAttempts += 1;
        if (embeddedAttempts === 1) {
          return new Response(JSON.stringify({ status: 'extracting', retry_after: 1 }), {
            status: 202,
            headers: { 'Content-Type': 'application/json', 'Retry-After': '1' },
          });
        }
        return new Response('WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nSing in me, Muse.\n', {
          status: 200,
          headers: { 'Content-Type': 'text/vtt' },
        });
      }
      if (url.startsWith('/api/progress?')) return jsonResponse({ position: 0, duration: 120 });
      throw new Error(`unexpected request: ${url}`);
    });

    const { container } = renderPlayer();

    await waitFor(() => expect(embeddedAttempts).toBe(1));
    await waitFor(
      () => {
        const track = container.querySelector('track');
        expect(track).toBeTruthy();
        expect(track?.getAttribute('src')).toBeTruthy();
      },
      { timeout: 3000 },
    );
    expect(embeddedAttempts).toBe(2);
  });
});
 
