import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { PlayerSeekbar } from './PlayerSeekbar';

describe('PlayerSeekbar component', () => {
  let fetchMock: ReturnType<typeof vi.fn>;

  beforeEach(() => {
    fetchMock = vi.fn().mockResolvedValue({
      ok: false,
      json: async () => null,
    });
    vi.stubGlobal('fetch', fetchMock);
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it('renders seek rail, played progress bar, and range input', () => {
    const handleSeek = vi.fn();
    render(
      <PlayerSeekbar
        filename="TestMovie.mp4"
        duration={100}
        currentTime={25}
        onSeek={handleSeek}
      />
    );

    const seekInput = screen.getByRole('slider', { name: /seek/i });
    expect(seekInput).toBeInTheDocument();
    expect(seekInput).toHaveValue('25');

    const played = document.getElementById('seekPlayed');
    expect(played).toHaveStyle({ width: '25%' });
  });

  it('loads seek-preview-meta and displays hover preview thumbnail when canPreview is true', async () => {
    fetchMock.mockResolvedValueOnce({
      ok: true,
      json: async () => ({
        duration: 100,
        interval: 10,
        count: 10,
        base_url: '/seek-preview/TestMovie.mp4',
      }),
    });

    const handleSeek = vi.fn();
    render(
      <PlayerSeekbar
        filename="TestMovie.mp4"
        duration={100}
        currentTime={0}
        onSeek={handleSeek}
        canPreview={true}
      />
    );

    await waitFor(() => {
      expect(fetchMock).toHaveBeenCalledWith(
        expect.stringContaining('/api/seek-preview-meta/TestMovie.mp4'),
        expect.anything()
      );
    });

    const track = document.getElementById('seekTrack');
    expect(track).toBeInTheDocument();

    // Trigger mouse move to 30% of width
    vi.spyOn(track!, 'getBoundingClientRect').mockReturnValue({
      left: 0,
      top: 0,
      width: 1000,
      height: 28,
      right: 1000,
      bottom: 28,
      x: 0,
      y: 0,
      toJSON: () => {},
    });

    fireEvent.mouseMove(track!, { clientX: 300 });

    const preview = document.getElementById('seekPreview');
    expect(preview).toBeInTheDocument();
    expect(preview).not.toHaveAttribute('hidden');
    expect(preview).toHaveTextContent('0:30');
  });

  it('does NOT fetch preview metadata or show preview when canPreview is false', async () => {
    const handleSeek = vi.fn();
    render(
      <PlayerSeekbar
        filename="Transcoding.mkv"
        duration={100}
        currentTime={0}
        onSeek={handleSeek}
        canPreview={false}
      />
    );

    // Give any stray fetch a chance to run
    await new Promise((r) => setTimeout(r, 30));
    expect(fetchMock).not.toHaveBeenCalled();

    const preview = document.getElementById('seekPreview');
    expect(preview).not.toBeInTheDocument();
  });

  it('displays frame preview during scrub drag even when video is paused', async () => {
    fetchMock.mockResolvedValueOnce({
      ok: true,
      json: async () => ({
        duration: 100,
        interval: 5,
        count: 20,
        base_url: '/seek-preview/Movie.mp4',
      }),
    });

    const handleSeek = vi.fn();
    const handleScrub = vi.fn();
    render(
      <PlayerSeekbar
        filename="Movie.mp4"
        duration={100}
        currentTime={10}
        onSeek={handleSeek}
        onScrubbingChange={handleScrub}
        canPreview={true}
      />
    );

    await waitFor(() => {
      expect(fetchMock).toHaveBeenCalled();
    });

    const track = document.getElementById('seekTrack');
    vi.spyOn(track!, 'getBoundingClientRect').mockReturnValue({
      left: 0,
      top: 0,
      width: 1000,
      height: 28,
      right: 1000,
      bottom: 28,
      x: 0,
      y: 0,
      toJSON: () => {},
    });

    const seekInput = screen.getByRole('slider', { name: /seek/i });

    // Pointer down on slider (drag start)
    fireEvent.pointerDown(seekInput, { clientX: 600 });
    expect(handleScrub).toHaveBeenCalledWith(true);

    const preview = document.getElementById('seekPreview');
    expect(preview).toBeInTheDocument();
    expect(preview).toHaveTextContent('1:00');

    // Pointer up commits seek
    fireEvent.pointerUp(seekInput, { target: { value: '60' } });
    expect(handleSeek).toHaveBeenCalledWith(60);
    expect(handleScrub).toHaveBeenCalledWith(false);
  });

  it('debounces rapid seekbar hover sweeps and aborts superseded in-flight thumbnail fetches', async () => {
    const abortedUrls: string[] = [];
    const requestedUrls: string[] = [];
    let pendingReject: ((reason?: unknown) => void) | null = null;

    fetchMock.mockImplementation((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.startsWith('/api/seek-preview-meta/')) {
        return Promise.resolve({
          ok: true,
          json: async () => ({
            duration: 100,
            interval: 10,
            count: 10,
            base_url: '/seek-preview/SweepMovie.mkv',
          }),
        });
      }
      requestedUrls.push(url);
      if (url.endsWith('thumb_00005.jpg')) {
        return new Promise((_resolve, reject) => {
          pendingReject = reject;
          init?.signal?.addEventListener('abort', () => {
            abortedUrls.push(url);
            reject(new DOMException('Aborted', 'AbortError'));
          });
        });
      }
      return Promise.resolve({
        ok: true,
        blob: async () => new Blob(['fake-jpeg'], { type: 'image/jpeg' }),
      });
    });

    vi.stubGlobal('URL', {
      createObjectURL: vi.fn(() => 'blob:mock-preview'),
      revokeObjectURL: vi.fn(),
    });

    render(
      <PlayerSeekbar
        filename="SweepMovie.mkv"
        duration={100}
        currentTime={0}
        onSeek={vi.fn()}
        canPreview={true}
      />
    );

    await waitFor(() => {
      expect(fetchMock).toHaveBeenCalledWith(
        expect.stringContaining('/api/seek-preview-meta/SweepMovie.mkv'),
        expect.anything()
      );
    });

    const track = document.getElementById('seekTrack')!;
    vi.spyOn(track, 'getBoundingClientRect').mockReturnValue({
      left: 0,
      top: 0,
      width: 1000,
      height: 28,
      right: 1000,
      bottom: 28,
      x: 0,
      y: 0,
      toJSON: () => {},
    });

    // Rapid hover sweep across multiple positions within <80ms should fire only the settled thumb_00005
    fireEvent.mouseMove(track, { clientX: 100 });
    fireEvent.mouseMove(track, { clientX: 200 });
    fireEvent.mouseMove(track, { clientX: 300 });
    fireEvent.mouseMove(track, { clientX: 550 });

    expect(requestedUrls).toEqual([]);

    await waitFor(() => {
      expect(requestedUrls).toEqual(['/seek-preview/SweepMovie.mkv/thumb_00005.jpg']);
    }, { timeout: 500 });

    // Moving to a new position aborts the pending thumb_00005 fetch and fetches thumb_00008
    fireEvent.mouseMove(track, { clientX: 850 });
    await waitFor(() => {
      expect(abortedUrls).toContain('/seek-preview/SweepMovie.mkv/thumb_00005.jpg');
      expect(requestedUrls).toContain('/seek-preview/SweepMovie.mkv/thumb_00008.jpg');
    }, { timeout: 500 });

    expect(pendingReject).toBeTruthy();
    const img = document.querySelector('#seekPreview img.seek-preview-image');
    expect(img?.getAttribute('src')).toBe('blob:mock-preview');
  });
});
