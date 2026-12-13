import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { SubtitleTrack } from './useSubtitles';
import {
  ASPECT_OPTIONS,
  AUDIO_CHANNEL_OPTIONS,
  formatAspectLabel,
  formatAudioChannelLabel,
  type AspectMode,
  type AudioChannelMode,
  type HlsAudioTrackOption,
} from './playbackLabels';

type SettingsView = 'root' | 'aspect' | 'audio' | 'subtitles' | 'tools';

export interface PlayerSettingsMenuProps {
  isOpen: boolean;
  onOpenChange: (open: boolean) => void;
  disabled?: boolean;
  aspectMode: AspectMode;
  onSelectAspectMode: (mode: AspectMode) => void;
  hlsAudioTracks: HlsAudioTrackOption[];
  activeHlsAudioTrack: number;
  onSelectHlsAudioTrack: (trackId: number) => void;
  audioChannelMode: AudioChannelMode;
  onSelectAudioChannelMode: (mode: AudioChannelMode) => void;
  subtitles: SubtitleTrack[];
  activeSubtitleIndex: number;
  onSelectSubtitleTrack: (index: number) => void;
  onOpenSubtitleSettings: () => void;
  isPipActive: boolean;
  onTogglePip: () => void;
  isNerdStatsOpen: boolean;
  onToggleNerdStats: () => void;
  onOpenShortcuts: () => void;
}

const SUBMENU_LABELS: Record<Exclude<SettingsView, 'root'>, string> = {
  aspect: 'Aspect Ratio',
  audio: 'Audio Channel / Track',
  subtitles: 'Subtitles',
  tools: 'Playback Tools',
};

export function PlayerSettingsMenu({
  isOpen,
  onOpenChange,
  disabled = false,
  aspectMode,
  onSelectAspectMode,
  hlsAudioTracks,
  activeHlsAudioTrack,
  onSelectHlsAudioTrack,
  audioChannelMode,
  onSelectAudioChannelMode,
  subtitles,
  activeSubtitleIndex,
  onSelectSubtitleTrack,
  onOpenSubtitleSettings,
  isPipActive,
  onTogglePip,
  isNerdStatsOpen,
  onToggleNerdStats,
  onOpenShortcuts,
}: PlayerSettingsMenuProps) {
  const triggerRef = useRef<HTMLButtonElement | null>(null);
  const popoverRef = useRef<HTMLDivElement | null>(null);
  const menuGroupRef = useRef<HTMLDivElement | null>(null);

  const [view, setView] = useState<SettingsView>('root');
  const lastSubmenuRef = useRef<Exclude<SettingsView, 'root'> | null>(null);
  const openedViaKeyboardRef = useRef(false);
  const supportsAnchorPositioning =
    typeof CSS !== 'undefined' &&
    typeof CSS.supports === 'function' &&
    CSS.supports('position-area', 'block-end');

  const getEnabledItems = useCallback((): HTMLButtonElement[] => {
    const group = menuGroupRef.current;
    if (!group) return [];
    return Array.from(group.querySelectorAll<HTMLButtonElement>('button')).filter(
      (btn) => !btn.disabled && btn.getAttribute('aria-disabled') !== 'true',
    );
  }, []);

  const focusFirstItem = useCallback(() => {
    const items = getEnabledItems();
    items[0]?.focus({ preventScroll: true });
  }, [getEnabledItems]);

  const applyFallbackPosition = useCallback(() => {
    const popover = popoverRef.current;
    const trigger = triggerRef.current;
    if (!popover || !trigger) return;

    if (supportsAnchorPositioning) {
      popover.style.left = '';
      popover.style.top = '';
      popover.style.right = '';
      popover.style.bottom = '';
      return;
    }

    const triggerRect = trigger.getBoundingClientRect();
    if (triggerRect.width === 0 && triggerRect.height === 0) {
      popover.style.left = '';
      popover.style.top = '';
      popover.style.right = '0.75rem';
      popover.style.bottom = '4.5rem';
      return;
    }

    const menuRect = popover.getBoundingClientRect();
    const menuWidth = menuRect.width || 288;
    const menuHeight = menuRect.height || 240;
    const vw = window.innerWidth || 1024;
    const vh = window.innerHeight || 768;
    const pad = 8;

    let top = triggerRect.top - menuHeight - 10;
    if (top < pad) {
      top = triggerRect.bottom + 10;
    }
    top = Math.max(pad, Math.min(vh - menuHeight - pad, top));

    let left = triggerRect.right - menuWidth;
    left = Math.max(pad, Math.min(vw - menuWidth - pad, left));

    popover.style.left = `${Math.round(left)}px`;
    popover.style.top = `${Math.round(top)}px`;
    popover.style.right = 'auto';
    popover.style.bottom = 'auto';
  }, [supportsAnchorPositioning]);

  const showNativePopover = useCallback(() => {
    const popover = popoverRef.current as
      | (HTMLDivElement & { showPopover?: (options?: { source?: Element }) => void })
      | null;
    if (!popover || typeof popover.showPopover !== 'function') return false;
    try {
      const isAlreadyOpen = popover.matches(':popover-open');
      if (!isAlreadyOpen) {
        popover.showPopover({ source: triggerRef.current ?? undefined });
      }
      return true;
    } catch {
      try {
        popover.showPopover();
        return true;
      } catch {
        return false;
      }
    }
  }, []);

  const hideNativePopover = useCallback(() => {
    const popover = popoverRef.current as
      | (HTMLDivElement & { hidePopover?: () => void })
      | null;
    if (!popover || typeof popover.hidePopover !== 'function') return false;
    try {
      if (popover.matches(':popover-open')) {
        popover.hidePopover();
      }
      return true;
    } catch {
      return false;
    }
  }, []);

  const openMenu = useCallback(
    (viaKeyboard: boolean) => {
      openedViaKeyboardRef.current = viaKeyboard;
      lastSubmenuRef.current = null;
      setView('root');
      onOpenChange(true);
      showNativePopover();
    },
    [onOpenChange, showNativePopover],
  );

  const closeMenu = useCallback(
    (restoreFocus = false) => {
      onOpenChange(false);
      hideNativePopover();
      setView('root');
      lastSubmenuRef.current = null;
      if (restoreFocus) {
        triggerRef.current?.focus({ preventScroll: true });
      }
    },
    [hideNativePopover, onOpenChange],
  );

  // Sync programmatic `isOpen` changes from parent (e.g. Escape or outside dismissal)
  useEffect(() => {
    if (isOpen) {
      showNativePopover();
    } else {
      hideNativePopover();
      lastSubmenuRef.current = null;
    }
  }, [isOpen, showNativePopover, hideNativePopover]);

  const activeView: SettingsView = isOpen ? view : 'root';

  // Listen to native Popover `toggle` events for light-dismiss synchronization
  useEffect(() => {
    const popover = popoverRef.current;
    if (!popover) return;
    const onToggle = (e: Event) => {
      const toggleEvent = e as Event & { newState?: string };
      const nextOpen = toggleEvent.newState === 'open';
      onOpenChange(nextOpen);
      if (nextOpen) {
        applyFallbackPosition();
        if (openedViaKeyboardRef.current) {
          requestAnimationFrame(() => focusFirstItem());
        }
      } else {
        setView('root');
        lastSubmenuRef.current = null;
      }
    };
    popover.addEventListener('toggle', onToggle);
    return () => popover.removeEventListener('toggle', onToggle);
  }, [applyFallbackPosition, focusFirstItem, onOpenChange]);

  // Reposition fallback on open, view change, or resize; handle non-native light-dismiss
  useLayoutEffect(() => {
    if (!isOpen) return;
    applyFallbackPosition();

    if (openedViaKeyboardRef.current) {
      openedViaKeyboardRef.current = false;
      requestAnimationFrame(() => focusFirstItem());
    }

    const onResize = () => applyFallbackPosition();
    window.addEventListener('resize', onResize);

    // Fallback outside click dismissal when native Popover API is unavailable
    const popover = popoverRef.current as
      | (HTMLDivElement & { showPopover?: unknown })
      | null;
    const hasNativePopover = Boolean(popover && typeof popover.showPopover === 'function');
    if (hasNativePopover) {
      return () => window.removeEventListener('resize', onResize);
    }

    const onDocPointerDown = (e: PointerEvent) => {
      const target = e.target as Node | null;
      if (!target) return;
      if (popover?.contains(target) || triggerRef.current?.contains(target)) {
        return;
      }
      closeMenu(false);
    };
    document.addEventListener('pointerdown', onDocPointerDown);
    return () => {
      window.removeEventListener('resize', onResize);
      document.removeEventListener('pointerdown', onDocPointerDown);
    };
  }, [isOpen, view, applyFallbackPosition, closeMenu, focusFirstItem]);

  // Restore focus appropriately when drilling into or backing out of a submenu
  useEffect(() => {
    if (!isOpen) return;
    if (view !== 'root') {
      lastSubmenuRef.current = view;
      requestAnimationFrame(() => {
        const items = getEnabledItems();
        // Focus first actual option below the Back button if present, else Back button
        (items[1] ?? items[0])?.focus({ preventScroll: true });
      });
    } else if (lastSubmenuRef.current) {
      const prevSubmenu = lastSubmenuRef.current;
      lastSubmenuRef.current = null;
      requestAnimationFrame(() => {
        const group = menuGroupRef.current;
        const triggerItem = group?.querySelector<HTMLButtonElement>(
          `[data-submenu="${prevSubmenu}"]`,
        );
        triggerItem?.focus({ preventScroll: true });
      });
    }
  }, [isOpen, view, getEnabledItems]);

  // Fallback ARIA roles when native `focusgroup` is unsupported
  useEffect(() => {
    const group = menuGroupRef.current;
    if (!group) return;
    if (!('focusGroup' in HTMLElement.prototype)) {
      group.setAttribute('role', 'menu');
      group.querySelectorAll<HTMLButtonElement>('button:not([role])').forEach((btn) => {
        btn.setAttribute('role', 'menuitem');
      });
    }
  }, [isOpen, view, subtitles, hlsAudioTracks]);

  const handleTriggerKeyDown = (e: React.KeyboardEvent<HTMLButtonElement>) => {
    if (e.key === 'ArrowDown' || e.key === 'Enter' || e.key === ' ') {
      e.preventDefault();
      e.stopPropagation();
      if (!isOpen) {
        openMenu(true);
      } else {
        focusFirstItem();
      }
    }
  };

  const handleMenuKeyDown = (e: React.KeyboardEvent<HTMLDivElement>) => {
    if (e.key === 'Tab') {
      closeMenu(false);
      return;
    }

    if (e.key === 'Escape') {
      e.preventDefault();
      e.stopPropagation();
      if (view !== 'root') {
        setView('root');
      } else {
        closeMenu(true);
      }
      return;
    }

    if (e.key === 'ArrowLeft' && view !== 'root') {
      e.preventDefault();
      e.stopPropagation();
      setView('root');
      return;
    }

    const active = document.activeElement as HTMLButtonElement | null;
    if (e.key === 'ArrowRight' && view === 'root' && active?.dataset.submenu) {
      e.preventDefault();
      e.stopPropagation();
      setView(active.dataset.submenu as Exclude<SettingsView, 'root'>);
      return;
    }

    if (e.key === 'ArrowDown' || e.key === 'ArrowUp' || e.key === 'Home' || e.key === 'End') {
      const items = getEnabledItems();
      if (items.length === 0) return;
      e.preventDefault();
      e.stopPropagation();
      const currentIdx = active ? items.indexOf(active) : -1;
      let nextIdx = 0;
      if (e.key === 'Home') {
        nextIdx = 0;
      } else if (e.key === 'End') {
        nextIdx = items.length - 1;
      } else if (e.key === 'ArrowDown') {
        nextIdx = currentIdx < 0 ? 0 : (currentIdx + 1) % items.length;
      } else {
        nextIdx = currentIdx <= 0 ? items.length - 1 : currentIdx - 1;
      }
      items[nextIdx]?.focus({ preventScroll: true });
    }
  };

  const activeAudioLabel = (() => {
    if (hlsAudioTracks.length > 1) {
      const track = hlsAudioTracks.find((t) => t.id === activeHlsAudioTrack);
      if (track) return `${track.name} · ${formatAudioChannelLabel(audioChannelMode)}`;
    }
    return formatAudioChannelLabel(audioChannelMode);
  })();

  const activeSubtitleLabel =
    activeSubtitleIndex >= 0 && subtitles[activeSubtitleIndex]
      ? subtitles[activeSubtitleIndex].label
      : 'Off';

  return (
    <div
      className="relative inline-flex items-center shrink-0"
      onClick={(e) => e.stopPropagation()}
      onPointerDown={(e) => e.stopPropagation()}
    >
      <button
        ref={triggerRef}
        id="settingsBtn"
        type="button"
        disabled={disabled}
        aria-haspopup="menu"
        aria-expanded={isOpen}
        aria-controls="playerSettingsMenu"
        aria-label="Playback settings"
        title="Settings"
        onClick={(e) => {
          e.stopPropagation();
          if (isOpen) {
            closeMenu(false);
          } else {
            openMenu(false);
          }
        }}
        onKeyDown={handleTriggerKeyDown}
        className={`player-bar-btn player-settings-trigger flex h-9 w-9 lg:h-10 lg:w-10 shrink-0 items-center justify-center rounded-full border transition-all duration-200 shadow-md backdrop-blur-md active:scale-95 disabled:opacity-40 ${
          isOpen
            ? 'border-brand-500/80 bg-brand-500/30 text-white'
            : 'border-white/20 bg-black/60 text-white/90 hover:scale-105 hover:border-white/40 hover:bg-black/80 hover:text-white'
        }`}
      >
        <svg
          viewBox="0 0 24 24"
          width="18"
          height="18"
          fill="currentColor"
          aria-hidden="true"
          className={`transition-transform duration-200 ${isOpen ? 'rotate-45' : ''}`}
        >
          <path d="M19.14 12.94c.04-.3.06-.61.06-.94 0-.32-.02-.64-.07-.94l2.03-1.58a.49.49 0 00.12-.61l-1.92-3.32a.49.49 0 00-.59-.22l-2.39.96a7.02 7.02 0 00-1.62-.94l-.36-2.54a.48.48 0 00-.48-.41h-3.84a.48.48 0 00-.48.41l-.36 2.54a7.07 7.07 0 00-1.62.94l-2.39-.96a.48.48 0 00-.59.22L2.74 8.87a.48.48 0 00.12.61l2.03 1.58c-.05.3-.09.63-.09.94s.02.64.07.94l-2.03 1.58a.49.49 0 00-.12.61l1.92 3.32c.12.22.37.29.59.22l2.39-.96c.5.38 1.03.7 1.62.94l.36 2.54c.05.24.26.41.48.41h3.84c.24 0 .44-.17.48-.41l.36-2.54a7.07 7.07 0 001.62-.94l2.39.96c.22.08.47 0 .59-.22l1.92-3.32a.49.49 0 00-.12-.61l-2.01-1.58zM12 15.6A3.6 3.6 0 1115.6 12 3.6 3.6 0 0112 15.6z" />
        </svg>
      </button>

      {/* Immediately after trigger so browsers add no implicit aria-details */}
      <div
        ref={popoverRef}
        id="playerSettingsMenu"
        data-testid="player-settings-menu"
        data-open={isOpen ? 'true' : 'false'}
        data-view={activeView}
        {...({ popover: 'auto' } as Record<string, string>)}
        className={`player-settings-popover ${isOpen ? 'is-open' : ''}`}
        onClick={(e) => e.stopPropagation()}
        onPointerDown={(e) => e.stopPropagation()}
        onKeyDown={handleMenuKeyDown}
      >
        <div
          ref={menuGroupRef}
          {...({ focusgroup: 'menu nomemory' } as Record<string, string>)}
          aria-labelledby="settingsBtn"
          className="flex flex-col gap-0.5 text-sm text-slate-100"
        >
          {activeView === 'root' && (
            <>
              <button
                type="button"
                data-submenu="aspect"
                data-testid="settings-root-aspect"
                aria-haspopup="menu"
                aria-expanded="false"
                onClick={() => setView('aspect')}
                className="player-settings-item flex w-full items-center justify-between gap-3 rounded-lg px-3 py-2 text-left transition hover:bg-white/10 focus-visible:bg-white/15"
              >
                <span className="font-medium text-white">Aspect Ratio</span>
                <span className="ml-auto flex items-center gap-1.5 text-xs text-slate-300 truncate max-w-[130px]">
                  <span className="truncate">{formatAspectLabel(aspectMode)}</span>
                  <span aria-hidden="true" className="text-slate-400">›</span>
                </span>
              </button>

              <button
                type="button"
                data-submenu="audio"
                data-testid="settings-root-audio"
                aria-haspopup="menu"
                aria-expanded="false"
                onClick={() => setView('audio')}
                className="player-settings-item flex w-full items-center justify-between gap-3 rounded-lg px-3 py-2 text-left transition hover:bg-white/10 focus-visible:bg-white/15"
              >
                <span className="font-medium text-white">Audio Channel / Track</span>
                <span className="ml-auto flex items-center gap-1.5 text-xs text-slate-300 truncate max-w-[130px]">
                  <span className="truncate">{activeAudioLabel}</span>
                  <span aria-hidden="true" className="text-slate-400">›</span>
                </span>
              </button>

              <button
                type="button"
                data-submenu="subtitles"
                data-testid="settings-root-subtitles"
                aria-haspopup="menu"
                aria-expanded="false"
                onClick={() => setView('subtitles')}
                className="player-settings-item flex w-full items-center justify-between gap-3 rounded-lg px-3 py-2 text-left transition hover:bg-white/10 focus-visible:bg-white/15"
              >
                <span className="font-medium text-white">Subtitles</span>
                <span className="ml-auto flex items-center gap-1.5 text-xs text-slate-300 truncate max-w-[130px]">
                  <span className="truncate">{activeSubtitleLabel}</span>
                  <span aria-hidden="true" className="text-slate-400">›</span>
                </span>
              </button>

              <button
                type="button"
                data-submenu="tools"
                data-testid="settings-root-tools"
                aria-haspopup="menu"
                aria-expanded="false"
                onClick={() => setView('tools')}
                className="player-settings-item flex w-full items-center justify-between gap-3 rounded-lg px-3 py-2 text-left transition hover:bg-white/10 focus-visible:bg-white/15"
              >
                <span className="font-medium text-white">Playback Tools</span>
                <span className="ml-auto flex items-center gap-1.5 text-xs text-slate-300">
                  <span>PiP · Stats · Keys</span>
                  <span aria-hidden="true" className="text-slate-400">›</span>
                </span>
              </button>
            </>
          )}

          {activeView !== 'root' && (
            <>
              <button
                type="button"
                data-testid="settings-back-btn"
                onClick={() => setView('root')}
                className="player-settings-item flex w-full items-center gap-2 rounded-lg px-2.5 py-2 text-left text-xs font-bold uppercase tracking-wider text-slate-300 transition hover:bg-white/10 hover:text-white focus-visible:bg-white/15"
              >
                <span aria-hidden="true" className="text-base leading-none">‹</span>
                <span>{SUBMENU_LABELS[activeView]}</span>
              </button>
              <hr aria-hidden="true" className="my-1 border-white/10" />
            </>
          )}

          {activeView === 'aspect' && (
            <div role="group" aria-label="Aspect Ratio" className="flex flex-col gap-0.5">
              {ASPECT_OPTIONS.map((opt) => {
                const checked = aspectMode === opt.value;
                return (
                  <button
                    key={opt.value}
                    type="button"
                    role="menuitemradio"
                    aria-checked={checked}
                    data-testid={`settings-aspect-${opt.value}`}
                    onClick={() => {
                      onSelectAspectMode(opt.value);
                      closeMenu(false);
                    }}
                    className={`player-settings-item player-settings-checkable flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm transition hover:bg-white/10 focus-visible:bg-white/15 ${
                      checked ? 'text-white font-semibold bg-white/10' : 'text-slate-300'
                    }`}
                  >
                    <span>{opt.label}</span>
                    {opt.hint && (
                      <span className="ml-auto text-[11px] text-slate-400">{opt.hint}</span>
                    )}
                  </button>
                );
              })}
            </div>
          )}

          {activeView === 'audio' && (
            <div className="flex flex-col gap-0.5">
              {hlsAudioTracks.length > 1 && (
                <>
                  <div className="px-3 py-1 text-[11px] font-semibold uppercase tracking-wider text-slate-400">
                    Audio Track
                  </div>
                  <div role="group" aria-label="Audio Track" className="flex flex-col gap-0.5">
                    {hlsAudioTracks.map((track) => {
                      const checked = activeHlsAudioTrack === track.id;
                      return (
                        <button
                          key={track.id}
                          type="button"
                          role="menuitemradio"
                          aria-checked={checked}
                          data-testid={`settings-audio-track-${track.id}`}
                          onClick={() => {
                            onSelectHlsAudioTrack(track.id);
                            closeMenu(false);
                          }}
                          className={`player-settings-item player-settings-checkable flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm transition hover:bg-white/10 focus-visible:bg-white/15 ${
                            checked ? 'text-white font-semibold bg-white/10' : 'text-slate-300'
                          }`}
                        >
                          <span className="truncate">{track.name}</span>
                          {track.lang && (
                            <span className="ml-auto text-[11px] uppercase text-slate-400">
                              {track.lang}
                            </span>
                          )}
                        </button>
                      );
                    })}
                  </div>
                  <hr aria-hidden="true" className="my-1 border-white/10" />
                </>
              )}

              <div className="px-3 py-1 text-[11px] font-semibold uppercase tracking-wider text-slate-400">
                Channel Mode
              </div>
              <div role="group" aria-label="Channel Mode" className="flex flex-col gap-0.5">
                {AUDIO_CHANNEL_OPTIONS.map((opt) => {
                  const checked = audioChannelMode === opt.value;
                  return (
                    <button
                      key={opt.value}
                      type="button"
                      role="menuitemradio"
                      aria-checked={checked}
                      data-testid={`settings-audio-channel-${opt.value}`}
                      onClick={() => {
                        onSelectAudioChannelMode(opt.value);
                        closeMenu(false);
                      }}
                      className={`player-settings-item player-settings-checkable flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm transition hover:bg-white/10 focus-visible:bg-white/15 ${
                        checked ? 'text-white font-semibold bg-white/10' : 'text-slate-300'
                      }`}
                    >
                      <span>{opt.label}</span>
                    </button>
                  );
                })}
              </div>
            </div>
          )}

          {activeView === 'subtitles' && (
            <div className="flex flex-col gap-0.5">
              <div role="group" aria-label="Subtitle Track" className="flex flex-col gap-0.5">
                <button
                  type="button"
                  role="menuitemradio"
                  aria-checked={activeSubtitleIndex === -1}
                  data-testid="settings-sub-off"
                  onClick={() => {
                    onSelectSubtitleTrack(-1);
                    closeMenu(false);
                  }}
                  className={`player-settings-item player-settings-checkable flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm transition hover:bg-white/10 focus-visible:bg-white/15 ${
                    activeSubtitleIndex === -1
                      ? 'text-white font-semibold bg-white/10'
                      : 'text-slate-300'
                  }`}
                >
                  <span>Off</span>
                </button>
                {subtitles.map((t, idx) => {
                  const checked = activeSubtitleIndex === idx;
                  return (
                    <button
                      key={t.id || t.src || idx}
                      type="button"
                      role="menuitemradio"
                      aria-checked={checked}
                      data-testid={`settings-sub-track-${idx}`}
                      onClick={() => {
                        onSelectSubtitleTrack(idx);
                        closeMenu(false);
                      }}
                      className={`player-settings-item player-settings-checkable flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm transition hover:bg-white/10 focus-visible:bg-white/15 ${
                        checked ? 'text-white font-semibold bg-white/10' : 'text-slate-300'
                      }`}
                    >
                      <span className="truncate">{t.label}</span>
                    </button>
                  );
                })}
              </div>
              <hr aria-hidden="true" className="my-1 border-white/10" />
              <button
                type="button"
                data-testid="settings-sub-customize"
                onClick={() => {
                  closeMenu(false);
                  onOpenSubtitleSettings();
                }}
                className="player-settings-item flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm font-medium text-brand-400 transition hover:bg-white/10 focus-visible:bg-white/15"
              >
                <span>Subtitle Appearance &amp; Upload…</span>
                <span aria-hidden="true">›</span>
              </button>
            </div>
          )}

          {activeView === 'tools' && (
            <div className="flex flex-col gap-0.5">
              <button
                type="button"
                role="menuitemcheckbox"
                aria-checked={isPipActive}
                data-testid="settings-tool-pip"
                onClick={() => {
                  closeMenu(false);
                  onTogglePip();
                }}
                className={`player-settings-item player-settings-checkable flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm transition hover:bg-white/10 focus-visible:bg-white/15 ${
                  isPipActive ? 'text-white font-semibold bg-white/10' : 'text-slate-300'
                }`}
              >
                <span>Picture-in-Picture</span>
                <span aria-hidden="true" className="ml-auto text-xs font-mono text-slate-400">
                  p
                </span>
              </button>

              <button
                type="button"
                role="menuitemcheckbox"
                aria-checked={isNerdStatsOpen}
                data-testid="settings-tool-nerd-stats"
                onClick={() => {
                  closeMenu(false);
                  onToggleNerdStats();
                }}
                className={`player-settings-item player-settings-checkable flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm transition hover:bg-white/10 focus-visible:bg-white/15 ${
                  isNerdStatsOpen ? 'text-white font-semibold bg-white/10' : 'text-slate-300'
                }`}
              >
                <span>Stats for Nerds</span>
                <span aria-hidden="true" className="ml-auto text-xs font-mono text-slate-400">
                  n
                </span>
              </button>

              <button
                type="button"
                data-testid="settings-tool-shortcuts"
                onClick={() => {
                  closeMenu(false);
                  onOpenShortcuts();
                }}
                className="player-settings-item flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm text-slate-300 transition hover:bg-white/10 hover:text-white focus-visible:bg-white/15"
              >
                <span>Shortcuts &amp; Gestures</span>
                <span aria-hidden="true" className="ml-auto text-xs font-mono text-slate-400">
                  ?
                </span>
              </button>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
