import { render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { SubtitleOverlay } from './SubtitleOverlay';
import { getSubtitleOverlayStyles, parseCueTextToNodes } from './subtitleOverlayUtils';
import { DEFAULT_SUB_SIZE, type SubtitlePrefs } from './useSubtitles';

const BASE_PREFS: SubtitlePrefs = {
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

describe('SubtitleOverlay', () => {
  it('renders nothing when hidden or when no active cues exist', () => {
    const { container, rerender } = render(
      <SubtitleOverlay cues={['Hello']} prefs={BASE_PREFS} controlsVisible={false} visible={false} />
    );
    expect(container.querySelector('#subtitleOverlay')).toBeNull();

    rerender(
      <SubtitleOverlay cues={[]} prefs={BASE_PREFS} controlsVisible={false} visible={true} />
    );
    expect(container.querySelector('#subtitleOverlay')).toBeNull();
  });

  it('produces distinct vertical placement for all 5 presets and elevates bottom presets when controls are visible', () => {
    const presets = ['lowered', 'bottom', 'raised', 'middle', 'top'] as const;
    const hiddenStyles = Object.fromEntries(
      presets.map((verticalPos) => [
        verticalPos,
        getSubtitleOverlayStyles({ ...BASE_PREFS, verticalPos }, false).containerStyle,
      ])
    );
    const visibleStyles = Object.fromEntries(
      presets.map((verticalPos) => [
        verticalPos,
        getSubtitleOverlayStyles({ ...BASE_PREFS, verticalPos }, true).containerStyle,
      ])
    );

    expect(hiddenStyles.top.top).toBe('6%');
    expect(hiddenStyles.middle.top).toBe('50%');
    expect(hiddenStyles.middle.transform).toBe('translateY(-50%)');

    // Bottom-anchored presets must all be distinct both when controls are hidden and when visible
    expect(new Set([hiddenStyles.lowered.bottom, hiddenStyles.bottom.bottom, hiddenStyles.raised.bottom]).size).toBe(3);
    expect(new Set([visibleStyles.lowered.bottom, visibleStyles.bottom.bottom, visibleStyles.raised.bottom]).size).toBe(3);

    // Controls visible must elevate bottom-anchored presets without moving top/middle
    expect(visibleStyles.lowered.bottom).not.toBe(hiddenStyles.lowered.bottom);
    expect(visibleStyles.bottom.bottom).not.toBe(hiddenStyles.bottom.bottom);
    expect(visibleStyles.raised.bottom).not.toBe(hiddenStyles.raised.bottom);
    expect(visibleStyles.top.top).toBe(hiddenStyles.top.top);
    expect(visibleStyles.middle.top).toBe(hiddenStyles.middle.top);
  });

  it('applies horizontal alignment, text color, background opacity, and font size live', () => {
    const { rerender } = render(
      <SubtitleOverlay
        cues={['Line one']}
        prefs={{
          ...BASE_PREFS,
          align: 'left',
          verticalPos: 'top',
          color: '#ffff00',
          bgOpacity: '0.5',
          size: 'clamp(33px, 4.2vw, 54px)',
        }}
        controlsVisible={false}
        visible={true}
      />
    );

    const overlay = screen.getByTestId('subtitle-overlay');
    expect(overlay).toHaveAttribute('data-vertical-pos', 'top');
    expect(overlay).toHaveAttribute('data-align', 'left');
    expect(overlay.style.alignItems).toBe('flex-start');
    expect(overlay.style.top).toBe('6%');

    const textEl = screen.getByText('Line one');
    expect(textEl.style.color).toBe('rgb(255, 255, 0)');
    expect(textEl.style.backgroundColor).toBe('rgba(0, 0, 0, 0.5)');
    expect(textEl.style.textAlign).toBe('left');
    // jsdom strips CSS clamp() values from HTMLElement.style, so assert fontSize via style builder
    expect(
      getSubtitleOverlayStyles(
        { ...BASE_PREFS, size: 'clamp(33px, 4.2vw, 54px)' },
        false
      ).lineStyle.fontSize
    ).toBe('clamp(33px, 4.2vw, 54px)');

    rerender(
      <SubtitleOverlay
        cues={['Line one']}
        prefs={{ ...BASE_PREFS, align: 'right', verticalPos: 'middle' }}
        controlsVisible={false}
        visible={true}
      />
    );
    expect(overlay.style.alignItems).toBe('flex-end');
    expect(overlay.style.top).toBe('50%');
  });

  it('parses WebVTT formatting safely while stripping untrusted tags', () => {
    const { container } = render(
      <SubtitleOverlay
        cues={['<v Alice><i>Hello</i> &amp; <b>world</b>\n<u>Line 2</u><script>alert(1)</script>']}
        prefs={BASE_PREFS}
        controlsVisible={false}
        visible={true}
      />
    );

    expect(container.querySelector('em')).toHaveTextContent('Hello');
    expect(container.querySelector('strong')).toHaveTextContent('world');
    expect(container.querySelector('u')).toHaveTextContent('Line 2');
    expect(container.querySelector('br')).toBeInTheDocument();
    expect(container.querySelector('script')).toBeNull();
    expect(container.textContent).toContain('Hello & world');
    expect(parseCueTextToNodes('')).toEqual([]);
  });
});
