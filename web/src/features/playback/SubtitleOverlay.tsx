import { Fragment } from 'react';
import { getSubtitleOverlayStyles, parseCueTextToNodes } from './subtitleOverlayUtils';
import type { SubtitlePrefs } from './useSubtitles';

interface SubtitleOverlayProps {
  cues: string[];
  prefs: SubtitlePrefs;
  controlsVisible: boolean;
  visible: boolean;
}

export function SubtitleOverlay({
  cues,
  prefs,
  controlsVisible,
  visible,
}: SubtitleOverlayProps) {
  if (!visible || cues.length === 0) return null;

  const { containerStyle, lineStyle } = getSubtitleOverlayStyles(prefs, controlsVisible);

  return (
    <div
      id="subtitleOverlay"
      data-testid="subtitle-overlay"
      data-vertical-pos={prefs.verticalPos}
      data-align={prefs.align}
      className="subtitle-overlay"
      aria-live="off"
      style={containerStyle}
    >
      {cues.map((text, idx) => (
        <div key={idx} className="subtitle-overlay-cue">
          <span className="subtitle-overlay-text" style={lineStyle}>
            {parseCueTextToNodes(text).map((node, nIdx) => (
              <Fragment key={nIdx}>{node}</Fragment>
            ))}
          </span>
        </div>
      ))}
    </div>
  );
}
