export interface HlsLevelLike {
  videoCodec?: string;
  codecSet?: string;
  codecs?: string;
}

const AUDIO_CODEC_PREFIXES = ['mp4a', 'ac-3', 'ec-3', 'opus', 'flac'];

/**
 * Extract the normalized video codec family (e.g. 'avc1', 'hvc1', 'vp09', 'av01')
 * from an HLS variant level.
 */
export function hlsVideoCodecFamily(level: HlsLevelLike): string | null {
  const raw = (level.videoCodec || level.codecs || level.codecSet || '').toLowerCase();
  const videoPart = raw
    .split(',')
    .map((p) => p.trim())
    .find((p) => p && !AUDIO_CODEC_PREFIXES.some((audio) => p.startsWith(audio)));
  if (!videoPart) return null;
  const prefix = videoPart.split('.')[0];
  if (prefix === 'hev1' || prefix === 'hvc1') return 'hvc1';
  if (prefix === 'avc3' || prefix === 'avc1') return 'avc1';
  return prefix;
}

/**
 * Return descending indices of HLS levels to prune when a master playlist mixes
 * incompatible video codec families (such as 2160p hvc1 alongside 1440p/1080p/720p avc1).
 * Chromium MSE rejects mid-stream avc1 <-> hvc1 switches in the same SourceBuffer.
 */
export function findIncompatibleHlsLevelIndices(
  levels: readonly HlsLevelLike[],
  preferredFamily = 'avc1',
): number[] {
  if (levels.length <= 1) return [];
  const families = levels.map(hlsVideoCodecFamily);
  const distinct = new Set(families.filter((f): f is string => Boolean(f)));
  if (distinct.size <= 1) return [];

  const targetFamily = distinct.has(preferredFamily)
    ? preferredFamily
    : (families.find((f): f is string => Boolean(f)) ?? null);
  if (!targetFamily) return [];

  const toRemove: number[] = [];
  for (let i = levels.length - 1; i >= 0; i -= 1) {
    const fam = families[i];
    if (fam && fam !== targetFamily) {
      toRemove.push(i);
    }
  }
  return toRemove;
}
