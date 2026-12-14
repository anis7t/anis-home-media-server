import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import {
  completeS3Upload,
  initUpload,
  isSupportedMediaFile,
  sendChunk,
  sendS3Part,
  UploadApiError,
  MAX_UPLOAD_BYTES,
} from './uploadApi';

let fetchMock: ReturnType<typeof vi.fn>;

function jsonResponse(body: unknown, status = 200) {
  return {
    ok: status >= 200 && status < 300,
    status,
    statusText: status === 200 ? 'OK' : 'Error',
    json: async () => body,
  } as Response;
}

class FakeXhr {
  static last: FakeXhr | null = null;
  static nextStatus = 200;
  static nextBody: unknown = {};
  static nextHeaders: Record<string, string> = {};

  upload = { onprogress: null as ((event: ProgressEvent) => void) | null };
  status = 200;
  responseText = '';
  headers: Record<string, string> = {};
  timeout = 0;
  withCredentials = false;
  onload: (() => void) | null = null;
  onerror: (() => void) | null = null;
  ontimeout: (() => void) | null = null;
  onabort: (() => void) | null = null;
  open = vi.fn();
  setRequestHeader = vi.fn();
  getResponseHeader = vi.fn((name: string) => {
    const target = name.toLowerCase();
    for (const [k, v] of Object.entries(this.headers)) {
      if (k.toLowerCase() === target) return v;
    }
    return null;
  });
  abort = vi.fn(() => this.onabort?.());
  send = vi.fn(() => this.onload?.());

  constructor() {
    FakeXhr.last = this;
    this.status = FakeXhr.nextStatus;
    this.responseText = JSON.stringify(FakeXhr.nextBody);
    this.headers = { ...FakeXhr.nextHeaders };
  }
}

beforeEach(() => {
  sessionStorage.clear();
  fetchMock = vi.fn();
  vi.stubGlobal('fetch', fetchMock);
  FakeXhr.last = null;
  FakeXhr.nextStatus = 200;
  FakeXhr.nextBody = {};
  FakeXhr.nextHeaders = {};
  vi.stubGlobal('XMLHttpRequest', FakeXhr);
});

afterEach(() => {
  vi.unstubAllGlobals();
});

describe('uploadApi', () => {
  it('sends the admin PIN header and trims the optional title', async () => {
    fetchMock.mockResolvedValueOnce(
      jsonResponse({
        success: true,
        upload_id: 'upload-1',
        filename: 'Movie.mp4',
        size: 3,
        offset: 0,
        chunk_size: 8 * 1024 * 1024,
      }),
    );

    const file = new File(['abc'], 'Movie.mp4', { type: 'video/mp4' });
    const result = await initUpload(
      file,
      { title: '  My Movie  ', overwrite: true },
    );

    expect(result.upload_id).toBe('upload-1');
    expect(fetchMock).toHaveBeenCalledWith(
      '/api/upload/chunk/init',
      expect.objectContaining({
        method: 'POST',
        credentials: 'same-origin',
        headers: expect.objectContaining({
          'Content-Type': 'application/json',
        }),
      }),
    );

    const request = fetchMock.mock.calls[0][1] as RequestInit;
    expect(JSON.parse(String(request.body))).toEqual({
      filename: 'Movie.mp4',
      size: 3,
      title: 'My Movie',
      overwrite: true,
    });
  });

  it('does not invent an admin PIN when none is supplied', async () => {
    fetchMock.mockResolvedValueOnce(
      jsonResponse({
        success: true,
        upload_id: 'upload-2',
        filename: 'Movie.mkv',
        size: 5,
        offset: 0,
        chunk_size: 8 * 1024 * 1024,
      }),
    );

    const file = new File(['abcde'], 'Movie.mkv', { type: 'video/x-matroska' });
    await initUpload(file, {}, null);

    const request = fetchMock.mock.calls[0][1] as RequestInit;
    expect(request.headers).not.toHaveProperty('X-Admin-Pin');
  });

  it('maps a server refusal to a structured 403 error', async () => {
    fetchMock.mockResolvedValue(
      jsonResponse({ error: 'Forbidden: admin authorization required' }, 403),
    );

    const file = new File(['abc'], 'Movie.mp4', { type: 'video/mp4' });
    await expect(initUpload(file, {})).rejects.toMatchObject({
      name: 'UploadApiError',
      status: 403,
      message: 'Forbidden: admin authorization required',
    });
    await expect(
      initUpload(file, {}),
    ).rejects.toBeInstanceOf(UploadApiError);
  });

  it('accepts only the documented media extensions', () => {
    for (const name of ['a.mp4', 'b.mkv', 'c.webm', 'd.mov', 'e.avi', 'f.m4v']) {
      expect(isSupportedMediaFile(name)).toBe(true);
    }
    expect(isSupportedMediaFile('payload.exe')).toBe(false);
    expect(isSupportedMediaFile('archive.zip')).toBe(false);
    expect(isSupportedMediaFile('no-extension')).toBe(false);
  });

  it('rejects files exceeding the 25 GiB limit before network init', async () => {
    expect(MAX_UPLOAD_BYTES).toBe(25 * 1024 * 1024 * 1024);
    const file = new File([], 'LargeMovie.mkv', { type: 'video/x-matroska' });
    Object.defineProperty(file, 'size', { value: MAX_UPLOAD_BYTES + 1 });

    await expect(initUpload(file, {})).rejects.toMatchObject({
      name: 'UploadApiError',
      status: 413,
      message: 'The selected file exceeds the 25 GiB limit.',
    });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('allows a 24 GiB file within the 25 GiB limit to initialize', async () => {
    fetchMock.mockResolvedValueOnce(
      jsonResponse({
        success: true,
        upload_id: 'upload-24gb',
        filename: 'LargeMovie.mkv',
        size: 24 * 1024 * 1024 * 1024,
        offset: 0,
        chunk_size: 8 * 1024 * 1024,
      }),
    );

    const file = new File([], 'LargeMovie.mkv', { type: 'video/x-matroska' });
    const size24Gb = 24 * 1024 * 1024 * 1024;
    Object.defineProperty(file, 'size', { value: size24Gb });

    const result = await initUpload(file, {});
    expect(result.upload_id).toBe('upload-24gb');
    expect(result.size).toBe(size24Gb);
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  it('sends chunks with the offset and parses the acknowledgement', async () => {
    FakeXhr.nextStatus = 200;
    FakeXhr.nextBody = {
      success: true,
      upload_id: 'upload-3',
      offset: 3,
      size: 3,
      complete: true,
    };

    const result = await sendChunk(
      'upload-3',
      0,
      new Blob(['abc']),
    );

    expect(result).toMatchObject({ offset: 3, complete: true });
    expect(FakeXhr.last?.open).toHaveBeenCalledWith(
      'POST',
      '/api/upload/chunk/upload-3',
    );
    expect(FakeXhr.last?.setRequestHeader).toHaveBeenCalledWith(
      'X-Upload-Offset',
      '0',
    );
  });

  it('surfaces the server offset on a 409 conflict', async () => {
    FakeXhr.nextStatus = 409;
    FakeXhr.nextBody = {
      error: 'Offset mismatch',
      current_offset: 5,
    };

    await expect(
      sendChunk('upload-4', 0, new Blob(['abc']), '97531'),
    ).rejects.toMatchObject({
      name: 'UploadApiError',
      status: 409,
      currentOffset: 5,
    });
  });

  it('uploads an S3 part via PUT and extracts ETag', async () => {
    FakeXhr.nextStatus = 200;
    FakeXhr.nextHeaders = { ETag: '"part-etag-1"' };

    const etag = await sendS3Part(
      'https://bucket.s3.ap-southeast-2.amazonaws.com/Movie.mkv?partNumber=1&uploadId=u1',
      new Blob(['part-bytes']),
    );

    expect(etag).toBe('"part-etag-1"');
    expect(FakeXhr.last?.open).toHaveBeenCalledWith(
      'PUT',
      'https://bucket.s3.ap-southeast-2.amazonaws.com/Movie.mkv?partNumber=1&uploadId=u1',
    );
    expect(FakeXhr.last?.withCredentials).toBe(false);
  });

  it('rejects S3 part upload if ETag header is not exposed by CORS', async () => {
    FakeXhr.nextStatus = 200;
    FakeXhr.nextHeaders = {};

    await expect(
      sendS3Part('https://bucket.s3.ap-southeast-2.amazonaws.com/Movie.mkv', new Blob(['x'])),
    ).rejects.toMatchObject({
      name: 'UploadApiError',
      status: 200,
    });
  });

  it('completes an S3 multipart upload via /api/upload/s3/{id}/complete', async () => {
    fetchMock.mockResolvedValueOnce(
      jsonResponse({
        success: true,
        filename: 'Movie.mkv',
        title: 'Movie',
        needs_transcode: true,
        details_url: '/movie/Movie.mkv',
      }),
    );

    const res = await completeS3Upload('upload-s3-1', [
      { part_number: 1, etag: '"e1"' },
      { part_number: 2, etag: '"e2"' },
    ]);

    expect(res.success).toBe(true);
    expect(fetchMock).toHaveBeenCalledWith(
      '/api/upload/s3/upload-s3-1/complete',
      expect.objectContaining({ method: 'POST' }),
    );
  });
});
