import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { PlayerSettingsMenu, type PlayerSettingsMenuProps } from './PlayerSettingsMenu';

function createProps(overrides: Partial<PlayerSettingsMenuProps> = {}): PlayerSettingsMenuProps {
  return {
    isOpen: false,
    onOpenChange: vi.fn(),
    disabled: false,
    aspectMode: 'fit',
    onSelectAspectMode: vi.fn(),
    hlsAudioTracks: [],
    activeHlsAudioTrack: -1,
    onSelectHlsAudioTrack: vi.fn(),
    audioChannelMode: 'auto',
    onSelectAudioChannelMode: vi.fn(),
    subtitles: [
      { id: 'en', label: 'English', lang: 'en', src: '/subtitles/test_en.vtt' },
      { id: 'es', label: 'Spanish', lang: 'es', src: '/subtitles/test_es.vtt' },
    ],
    activeSubtitleIndex: 0,
    onSelectSubtitleTrack: vi.fn(),
    onOpenSubtitleSettings: vi.fn(),
    isPipActive: false,
    onTogglePip: vi.fn(),
    isNerdStatsOpen: false,
    onToggleNerdStats: vi.fn(),
    onOpenShortcuts: vi.fn(),
    ...overrides,
  };
}

describe('PlayerSettingsMenu', () => {
  it('renders trigger button with menu ARIA attributes and toggles open state', () => {
    const onOpenChange = vi.fn();
    const { rerender } = render(<PlayerSettingsMenu {...createProps({ onOpenChange })} />);

    const trigger = document.getElementById('settingsBtn') as HTMLButtonElement;
    expect(trigger).toBeInTheDocument();
    expect(trigger).toHaveAttribute('aria-haspopup', 'menu');
    expect(trigger).toHaveAttribute('aria-expanded', 'false');
    expect(trigger).toHaveAttribute('aria-controls', 'playerSettingsMenu');

    const menu = screen.getByTestId('player-settings-menu');
    expect(menu).toHaveAttribute('popover', 'auto');
    expect(menu).toHaveAttribute('data-open', 'false');

    fireEvent.click(trigger);
    expect(onOpenChange).toHaveBeenCalledWith(true);

    rerender(<PlayerSettingsMenu {...createProps({ isOpen: true, onOpenChange })} />);
    expect(trigger).toHaveAttribute('aria-expanded', 'true');
    expect(menu).toHaveAttribute('data-open', 'true');
    expect(screen.getByTestId('settings-root-aspect')).toBeInTheDocument();
    expect(screen.getByTestId('settings-root-audio')).toBeInTheDocument();
    expect(screen.getByTestId('settings-root-subtitles')).toBeInTheDocument();
    expect(screen.getByTestId('settings-root-tools')).toBeInTheDocument();
  });

  it('drills into Aspect Ratio submenu and selects modes', () => {
    const onSelectAspectMode = vi.fn();
    const onOpenChange = vi.fn();
    render(
      <PlayerSettingsMenu
        {...createProps({ isOpen: true, aspectMode: 'fit', onSelectAspectMode, onOpenChange })}
      />,
    );

    fireEvent.click(screen.getByTestId('settings-root-aspect'));
    expect(screen.getByTestId('settings-back-btn')).toHaveTextContent('Aspect Ratio');

    const fitOpt = screen.getByTestId('settings-aspect-fit');
    expect(fitOpt).toHaveAttribute('aria-checked', 'true');

    const opt169 = screen.getByTestId('settings-aspect-16:9');
    fireEvent.click(opt169);
    expect(onSelectAspectMode).toHaveBeenCalledWith('16:9');
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  it('lists HLS audio tracks when multiple exist and switches Web Audio channel modes', () => {
    const onSelectHlsAudioTrack = vi.fn();
    const onSelectAudioChannelMode = vi.fn();
    const onOpenChange = vi.fn();
    render(
      <PlayerSettingsMenu
        {...createProps({
          isOpen: true,
          onOpenChange,
          hlsAudioTracks: [
            { id: 0, name: 'English 5.1', lang: 'en' },
            { id: 1, name: 'Japanese Stereo', lang: 'ja' },
          ],
          activeHlsAudioTrack: 0,
          onSelectHlsAudioTrack,
          audioChannelMode: 'auto',
          onSelectAudioChannelMode,
        })}
      />,
    );

    fireEvent.click(screen.getByTestId('settings-root-audio'));
    expect(screen.getByTestId('settings-audio-track-0')).toHaveAttribute('aria-checked', 'true');
    expect(screen.getByTestId('settings-audio-track-1')).toHaveTextContent('Japanese Stereo');

    fireEvent.click(screen.getByTestId('settings-audio-track-1'));
    expect(onSelectHlsAudioTrack).toHaveBeenCalledWith(1);
    expect(onOpenChange).toHaveBeenCalledWith(false);

    fireEvent.click(screen.getByTestId('settings-root-audio'));
    fireEvent.click(screen.getByTestId('settings-audio-channel-mono'));
    expect(onSelectAudioChannelMode).toHaveBeenCalledWith('mono');
  });

  it('supports Subtitles track selection and opening full Subtitle Settings modal', () => {
    const onSelectSubtitleTrack = vi.fn();
    const onOpenSubtitleSettings = vi.fn();
    const onOpenChange = vi.fn();
    render(
      <PlayerSettingsMenu
        {...createProps({
          isOpen: true,
          onOpenChange,
          onSelectSubtitleTrack,
          onOpenSubtitleSettings,
        })}
      />,
    );

    fireEvent.click(screen.getByTestId('settings-root-subtitles'));
    expect(screen.getByTestId('settings-sub-track-0')).toHaveAttribute('aria-checked', 'true');
    fireEvent.click(screen.getByTestId('settings-sub-off'));
    expect(onSelectSubtitleTrack).toHaveBeenCalledWith(-1);

    fireEvent.click(screen.getByTestId('settings-root-subtitles'));
    fireEvent.click(screen.getByTestId('settings-sub-customize'));
    expect(onOpenSubtitleSettings).toHaveBeenCalledOnce();
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  it('supports Playback Tools (PiP, Stats for Nerds, Shortcuts)', () => {
    const onTogglePip = vi.fn();
    const onToggleNerdStats = vi.fn();
    const onOpenShortcuts = vi.fn();
    render(
      <PlayerSettingsMenu
        {...createProps({
          isOpen: true,
          isPipActive: true,
          isNerdStatsOpen: false,
          onTogglePip,
          onToggleNerdStats,
          onOpenShortcuts,
        })}
      />,
    );

    fireEvent.click(screen.getByTestId('settings-root-tools'));
    expect(screen.getByTestId('settings-tool-pip')).toHaveAttribute('aria-checked', 'true');
    expect(screen.getByTestId('settings-tool-nerd-stats')).toHaveAttribute('aria-checked', 'false');

    fireEvent.click(screen.getByTestId('settings-tool-pip'));
    expect(onTogglePip).toHaveBeenCalledOnce();

    fireEvent.click(screen.getByTestId('settings-root-tools'));
    fireEvent.click(screen.getByTestId('settings-tool-nerd-stats'));
    expect(onToggleNerdStats).toHaveBeenCalledOnce();

    fireEvent.click(screen.getByTestId('settings-root-tools'));
    fireEvent.click(screen.getByTestId('settings-tool-shortcuts'));
    expect(onOpenShortcuts).toHaveBeenCalledOnce();
  });

  it('supports full keyboard navigation: Arrow keys, Home/End, Esc back-up/close, and Tab exit', () => {
    const onOpenChange = vi.fn();
    render(<PlayerSettingsMenu {...createProps({ isOpen: true, onOpenChange })} />);

    const menu = screen.getByTestId('player-settings-menu');
    const trigger = document.getElementById('settingsBtn') as HTMLButtonElement;
    const aspectBtn = screen.getByTestId('settings-root-aspect');
    const audioBtn = screen.getByTestId('settings-root-audio');
    const toolsBtn = screen.getByTestId('settings-root-tools');

    aspectBtn.focus();
    expect(document.activeElement).toBe(aspectBtn);

    fireEvent.keyDown(menu, { key: 'ArrowDown' });
    expect(document.activeElement).toBe(audioBtn);

    fireEvent.keyDown(menu, { key: 'End' });
    expect(document.activeElement).toBe(toolsBtn);

    fireEvent.keyDown(menu, { key: 'Home' });
    expect(document.activeElement).toBe(aspectBtn);

    // ArrowRight drills into submenu
    fireEvent.keyDown(menu, { key: 'ArrowRight' });
    expect(screen.getByTestId('settings-back-btn')).toHaveTextContent('Aspect Ratio');

    // Escape in submenu backs up one level to Root without closing menu
    fireEvent.keyDown(menu, { key: 'Escape' });
    expect(screen.getByTestId('settings-root-aspect')).toBeInTheDocument();
    expect(onOpenChange).not.toHaveBeenCalledWith(false);

    // Escape at Root closes menu and restores focus to trigger
    fireEvent.keyDown(menu, { key: 'Escape' });
    expect(onOpenChange).toHaveBeenCalledWith(false);
    expect(document.activeElement).toBe(trigger);
  });

  it('closes cleanly on Tab and computes viewport-clamped fallback position when anchor positioning is unsupported', () => {
    const onOpenChange = vi.fn();
    render(<PlayerSettingsMenu {...createProps({ isOpen: true, onOpenChange })} />);

    const trigger = document.getElementById('settingsBtn') as HTMLButtonElement;
    const menu = screen.getByTestId('player-settings-menu');
    vi.spyOn(trigger, 'getBoundingClientRect').mockReturnValue({
      left: 260,
      top: 520,
      right: 300,
      bottom: 556,
      width: 40,
      height: 36,
      x: 260,
      y: 520,
      toJSON: () => {},
    });
    vi.spyOn(menu, 'getBoundingClientRect').mockReturnValue({
      left: 0,
      top: 0,
      right: 280,
      bottom: 220,
      width: 280,
      height: 220,
      x: 0,
      y: 0,
      toJSON: () => {},
    });

    fireEvent(window, new Event('resize'));
    expect(parseFloat(menu.style.left)).toBeGreaterThanOrEqual(8);
    expect(parseFloat(menu.style.top)).toBeGreaterThanOrEqual(8);

    fireEvent.keyDown(menu, { key: 'Tab' });
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  it('invokes native Popover API showPopover({ source }) and hidePopover() when supported', () => {
    const onOpenChange = vi.fn();
    const { rerender } = render(<PlayerSettingsMenu {...createProps({ onOpenChange })} />);

    const trigger = document.getElementById('settingsBtn') as HTMLButtonElement;
    const menu = screen.getByTestId('player-settings-menu') as HTMLDivElement & {
      showPopover?: (opts?: { source?: Element }) => void;
      hidePopover?: () => void;
    };

    let popoverOpen = false;
    const showSpy = vi.fn(() => {
      popoverOpen = true;
    });
    const hideSpy = vi.fn(() => {
      popoverOpen = false;
    });
    menu.showPopover = showSpy;
    menu.hidePopover = hideSpy;
    const origMatches = menu.matches.bind(menu);
    vi.spyOn(menu, 'matches').mockImplementation((sel: string) =>
      sel === ':popover-open' ? popoverOpen : origMatches(sel),
    );

    fireEvent.click(trigger);
    expect(showSpy).toHaveBeenCalledWith({ source: trigger });

    rerender(<PlayerSettingsMenu {...createProps({ isOpen: true, onOpenChange })} />);
    fireEvent.click(trigger);
    expect(hideSpy).toHaveBeenCalled();
  });
});
