import { Fragment, type CSSProperties, type ReactNode } from 'react';
import type { SubtitlePrefs } from './useSubtitles';

const HTML_ENTITIES: Record<string, string> = {
  '&amp;': '&',
  '&lt;': '<',
  '&gt;': '>',
  '&quot;': '"',
  '&#39;': "'",
  '&apos;': "'",
  '&nbsp;': '\u00a0',
  '&lrm;': '\u200e',
  '&rlm;': '\u200f',
};

function decodeEntities(text: string): string {
  return text.replace(
    /&(?:amp|lt|gt|quot|#39|apos|nbsp|lrm|rlm);/gi,
    (entity) => HTML_ENTITIES[entity.toLowerCase()] ?? entity
  );
}

/**
 * Safely converts raw WebVTT cue text into React nodes.
 * Preserves <i>, <b>, and <u> inline formatting while stripping all other tags
 * (such as <v Speaker>, <c.color>, WebVTT timestamps, or untrusted HTML).
 */
export function parseCueTextToNodes(raw: string): ReactNode[] {
  if (!raw) return [];

  const normalized = raw.replace(/\r\n?/g, '\n');
  const tokenRe = /<(\/?)([a-zA-Z0-9:._-]+)(?:\s[^>]*)?>/g;
  const tagStack: Array<'i' | 'b' | 'u'> = [];
  const root: ReactNode[] = [];
  const nodeStack: ReactNode[][] = [root];
  let lastIndex = 0;
  let keyCounter = 0;

  const pushText = (segment: string) => {
    if (!segment) return;
    const decoded = decodeEntities(segment);
    const lines = decoded.split('\n');
    const target = nodeStack[nodeStack.length - 1];
    lines.forEach((line, idx) => {
      if (line) {
        target.push(line);
      }
      if (idx < lines.length - 1) {
        target.push(<br key={`br-${keyCounter++}`} />);
      }
    });
  };

  let match: RegExpExecArray | null;
  while ((match = tokenRe.exec(normalized)) !== null) {
    if (match.index > lastIndex) {
      pushText(normalized.slice(lastIndex, match.index));
    }
    lastIndex = tokenRe.lastIndex;

    const isClosing = match[1] === '/';
    const tag = match[2].toLowerCase();

    if (tag === 'br' && !isClosing) {
      nodeStack[nodeStack.length - 1].push(<br key={`br-${keyCounter++}`} />);
      continue;
    }

    if (tag === 'i' || tag === 'b' || tag === 'u') {
      if (!isClosing) {
        tagStack.push(tag);
        nodeStack.push([]);
      } else {
        const openIdx = tagStack.lastIndexOf(tag);
        if (openIdx >= 0) {
          while (tagStack.length > openIdx) {
            const closedTag = tagStack.pop()!;
            const children = nodeStack.pop()!;
            const parent = nodeStack[nodeStack.length - 1];
            const key = `${closedTag}-${keyCounter++}`;
            if (closedTag === 'i') {
              parent.push(<em key={key}>{children}</em>);
            } else if (closedTag === 'b') {
              parent.push(<strong key={key}>{children}</strong>);
            } else {
              parent.push(<u key={key}>{children}</u>);
            }
          }
        }
      }
    }
  }

  if (lastIndex < normalized.length) {
    pushText(normalized.slice(lastIndex));
  }

  // Close any unclosed formatting tags gracefully
  while (tagStack.length > 0) {
    const closedTag = tagStack.pop()!;
    const children = nodeStack.pop()!;
    const parent = nodeStack[nodeStack.length - 1];
    const key = `${closedTag}-${keyCounter++}`;
    if (closedTag === 'i') {
      parent.push(<em key={key}>{children}</em>);
    } else if (closedTag === 'b') {
      parent.push(<strong key={key}>{children}</strong>);
    } else {
      parent.push(<u key={key}>{children}</u>);
    }
  }

  return root;
}

export function getSubtitleOverlayStyles(
  prefs: SubtitlePrefs,
  controlsVisible: boolean
): {
  containerStyle: CSSProperties;
  lineStyle: CSSProperties;
} {
  const verticalPos = prefs.verticalPos || 'lowered';
  const align = prefs.align || 'center';

  const verticalStyle: CSSProperties = (() => {
    switch (verticalPos) {
      case 'top':
        return { top: '6%', bottom: 'auto', transform: 'none' };
      case 'middle':
        return { top: '50%', bottom: 'auto', transform: 'translateY(-50%)' };
      case 'raised':
        return {
          top: 'auto',
          bottom: controlsVisible ? 'max(28%, 152px)' : '18%',
          transform: 'none',
        };
      case 'bottom':
        return {
          top: 'auto',
          bottom: controlsVisible ? 'max(21%, 120px)' : '10%',
          transform: 'none',
        };
      case 'lowered':
      default:
        return {
          top: 'auto',
          bottom: controlsVisible ? 'max(14%, 92px)' : '3.5%',
          transform: 'none',
        };
    }
  })();

  const horizontalStyle: CSSProperties =
    align === 'left'
      ? { alignItems: 'flex-start', textAlign: 'left', paddingLeft: '6%', paddingRight: '18%' }
      : align === 'right'
        ? { alignItems: 'flex-end', textAlign: 'right', paddingLeft: '18%', paddingRight: '6%' }
        : { alignItems: 'center', textAlign: 'center', paddingLeft: '5%', paddingRight: '5%' };

  const containerStyle: CSSProperties = {
    ...verticalStyle,
    ...horizontalStyle,
  };

  const lineStyle: CSSProperties = {
    color: prefs.color || '#ffffff',
    backgroundColor: `rgba(0, 0, 0, ${prefs.bgOpacity ?? '0.75'})`,
    fontSize: prefs.size,
    fontFamily: 'system-ui, -apple-system, sans-serif',
    textShadow: '0 1px 2px #000, 0 0 3px #000',
    lineHeight: 1.3,
    textAlign: align,
  };

  return { containerStyle, lineStyle };
}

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
