import type { QualityOption } from '../../lib/api/types';

export type AspectMode = 'fit' | 'fill' | '16:9' | '4:3' | 'stretch';
export type AudioChannelMode = 'auto' | 'stereo' | 'mono';

export interface HlsAudioTrackOption {
  id: number;
  name: string;
  lang?: string;
}

export const VALID_ASPECT_MODES: readonly AspectMode[] = ['fit', 'fill', '16:9', '4:3', 'stretch'];

export const ASPECT_OPTIONS: readonly { value: AspectMode; label: string; hint?: string }[] = [
  { value: 'fit', label: 'Fit', hint: 'Default' },
  { value: 'fill', label: 'Fill / Cover' },
  { value: '16:9', label: '16:9' },
  { value: '4:3', label: '4:3' },
  { value: 'stretch', label: 'Stretch' },
];

export const AUDIO_CHANNEL_OPTIONS: readonly { value: AudioChannelMode; label: string }[] = [
  { value: 'auto', label: 'Auto (Original)' },
  { value: 'stereo', label: 'Stereo' },
  { value: 'mono', label: 'Mono' },
];

export function formatAspectLabel(mode: AspectMode): string {
  return ASPECT_OPTIONS.find((opt) => opt.value === mode)?.label ?? 'Fit';
}

export function formatAudioChannelLabel(mode: AudioChannelMode): string {
  return AUDIO_CHANNEL_OPTIONS.find((opt) => opt.value === mode)?.label ?? 'Auto (Original)';
}

export function formatQualityLabel(opt: Pick<QualityOption, 'quality' | 'label'>): string {
  const q = opt.quality.toLowerCase();
  if (q === '2160p') return '2160p (4K UHD)';
  if (q === '1440p') return '1440p (2K QHD)';
  if (q === '1080p') return '1080p (FHD)';
  if (q === '720p') return '720p (HD)';
  return opt.label;
}

export function formatQualityBadge(selectedQuality: string): string {
  const q = selectedQuality.toLowerCase();
  if (q === 'auto') return 'AUTO';
  if (q === 'source') return 'SRC';
  if (q === '2160p') return '4K UHD';
  if (q === '1440p') return '2K QHD';
  if (q === '1080p') return 'FHD';
  if (q === '720p') return 'HD';
  return selectedQuality.toUpperCase();
}
