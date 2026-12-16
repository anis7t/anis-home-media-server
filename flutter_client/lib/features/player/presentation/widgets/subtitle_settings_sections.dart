import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/widgets/tv_focusable.dart';
import '../../domain/subtitle_settings.dart';

/// Shared TV- and touch-friendly subtitle configuration sections used by both
/// [PlayerSettingsSheet] (Gear -> Subtitles) and [SubtitleTrackSheet] (CC button).
class SubtitleStyleSection extends ConsumerWidget {
  const SubtitleStyleSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final subSettings = ref.watch(subtitleSettingsProvider);
    final notifier = ref.read(subtitleSettingsProvider.notifier);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionLabel('Font Size'),
        for (final size in SubtitleFontSize.values)
          _ChoiceTile(
            label: size.label,
            icon: Icons.format_size_rounded,
            isSelected: subSettings.fontSize == size,
            autofocus: subSettings.fontSize == size,
            onPressed: () => notifier.setFontSize(size),
          ),
        const SizedBox(height: 10),
        const _SectionLabel('Text Color'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: SubtitleTextColor.values.map((colorPreset) {
              final isSelected = subSettings.textColor == colorPreset;
              return TvFocusable(
                borderRadius: BorderRadius.circular(10),
                onPressed: () => notifier.setTextColor(colorPreset),
                builder: (context, isFocused, child) {
                  return Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: isFocused
                          ? const Color(0x33FF334B)
                          : (isSelected
                                ? Colors.white.withValues(alpha: 0.12)
                                : Colors.white.withValues(alpha: 0.04)),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isFocused
                            ? const Color(0xFFFF334B)
                            : (isSelected
                                  ? const Color(0x88FF334B)
                                  : Colors.white.withValues(alpha: 0.08)),
                        width: isFocused ? 2.0 : 1.0,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            color: colorPreset.color,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white38, width: 1),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          colorPreset.label,
                          style: TextStyle(
                            color: isSelected
                                ? const Color(0xFFFF334B)
                                : Colors.white,
                            fontSize: 12.5,
                            fontWeight: isSelected || isFocused
                                ? FontWeight.bold
                                : FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 12),
        const _SectionLabel('Background Opacity'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: SubtitleBackgroundOpacity.values.map((opacity) {
              final isSelected = subSettings.backgroundOpacity == opacity;
              return TvFocusable(
                borderRadius: BorderRadius.circular(10),
                onPressed: () => notifier.setBackgroundOpacity(opacity),
                builder: (context, isFocused, child) {
                  return Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: isFocused
                          ? const Color(0x33FF334B)
                          : (isSelected
                                ? Colors.white.withValues(alpha: 0.12)
                                : Colors.white.withValues(alpha: 0.04)),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isFocused
                            ? const Color(0xFFFF334B)
                            : (isSelected
                                  ? const Color(0x88FF334B)
                                  : Colors.white.withValues(alpha: 0.08)),
                        width: isFocused ? 2.0 : 1.0,
                      ),
                    ),
                    child: Text(
                      opacity.label,
                      style: TextStyle(
                        color: isSelected
                            ? const Color(0xFFFF334B)
                            : Colors.white,
                        fontSize: 12.5,
                        fontWeight: isSelected || isFocused
                            ? FontWeight.bold
                            : FontWeight.w500,
                      ),
                    ),
                  );
                },
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 6),
      ],
    );
  }
}

class SubtitlePositionSection extends ConsumerWidget {
  const SubtitlePositionSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final subSettings = ref.watch(subtitleSettingsProvider);
    final notifier = ref.read(subtitleSettingsProvider.notifier);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionLabel('Vertical Position'),
        for (final pos in SubtitleVerticalPosition.values)
          _ChoiceTile(
            label: pos.label,
            icon: pos == SubtitleVerticalPosition.top
                ? Icons.vertical_align_top_rounded
                : (pos == SubtitleVerticalPosition.middle
                      ? Icons.vertical_align_center_rounded
                      : Icons.vertical_align_bottom_rounded),
            isSelected: subSettings.verticalPosition == pos,
            autofocus: subSettings.verticalPosition == pos,
            onPressed: () => notifier.setVerticalPosition(pos),
          ),
        const SizedBox(height: 10),
        const _SectionLabel('Horizontal Align'),
        for (final align in SubtitleHorizontalAlign.values)
          _ChoiceTile(
            label: align.label,
            icon: align == SubtitleHorizontalAlign.left
                ? Icons.format_align_left_rounded
                : (align == SubtitleHorizontalAlign.right
                      ? Icons.format_align_right_rounded
                      : Icons.format_align_center_rounded),
            isSelected: subSettings.horizontalAlign == align,
            onPressed: () => notifier.setHorizontalAlign(align),
          ),
      ],
    );
  }
}

class SubtitleSyncSection extends ConsumerWidget {
  const SubtitleSyncSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final subSettings = ref.watch(subtitleSettingsProvider);
    final notifier = ref.read(subtitleSettingsProvider.notifier);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Subtitle Sync / Delay',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.65),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subSettings.formatDelayLabel(),
                  key: const Key('subtitle_delay_readout'),
                  style: const TextStyle(
                    color: Color(0xFFFF334B),
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Negative advances earlier • Positive delays later (-5.0s to +5.0s)',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.45),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              _DelayStepButton(
                label: '-250ms',
                onPressed: () => notifier.adjustDelaySeconds(-0.25),
              ),
              _DelayStepButton(
                label: '-50ms',
                autofocus: true,
                onPressed: () => notifier.adjustDelaySeconds(-0.05),
              ),
              _DelayStepButton(
                label: 'Reset',
                isPrimary: subSettings.delaySeconds.abs() >= 0.001,
                onPressed: notifier.resetDelay,
              ),
              _DelayStepButton(
                label: '+50ms',
                onPressed: () => notifier.adjustDelaySeconds(0.05),
              ),
              _DelayStepButton(
                label: '+250ms',
                onPressed: () => notifier.adjustDelaySeconds(0.25),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          color: Colors.white.withValues(alpha: 0.5),
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}

class _ChoiceTile extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final bool autofocus;
  final VoidCallback onPressed;

  const _ChoiceTile({
    required this.label,
    required this.icon,
    required this.isSelected,
    this.autofocus = false,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      autofocus: autofocus,
      borderRadius: BorderRadius.circular(10),
      onPressed: onPressed,
      builder: (context, isFocused, child) {
        return Container(
          constraints: const BoxConstraints(minHeight: 46),
          margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: isFocused
                ? const Color(0x33FF334B)
                : (isSelected
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.white.withValues(alpha: 0.03)),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isFocused
                  ? const Color(0xFFFF334B)
                  : (isSelected
                        ? const Color(0x4DFF334B)
                        : Colors.white.withValues(alpha: 0.06)),
              width: isFocused ? 2.5 : 1.0,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                color: isSelected ? const Color(0xFFFF334B) : Colors.white70,
                size: 19,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: isSelected ? const Color(0xFFFF334B) : Colors.white,
                    fontSize: 14,
                    fontWeight: isSelected || isFocused
                        ? FontWeight.bold
                        : FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (isSelected)
                const Icon(
                  Icons.check_rounded,
                  color: Color(0xFFFF334B),
                  size: 19,
                ),
            ],
          ),
        );
      },
    );
  }
}

class _DelayStepButton extends StatelessWidget {
  final String label;
  final bool isPrimary;
  final bool autofocus;
  final VoidCallback onPressed;

  const _DelayStepButton({
    required this.label,
    this.isPrimary = false,
    this.autofocus = false,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      autofocus: autofocus,
      borderRadius: BorderRadius.circular(10),
      onPressed: onPressed,
      builder: (context, isFocused, child) {
        return Container(
          constraints: const BoxConstraints(minWidth: 64, minHeight: 40),
          decoration: BoxDecoration(
            color: isFocused
                ? const Color(0x44FF334B)
                : (isPrimary
                      ? const Color(0x28FF334B)
                      : Colors.white.withValues(alpha: 0.07)),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isFocused
                  ? const Color(0xFFFF334B)
                  : (isPrimary
                        ? const Color(0x88FF334B)
                        : Colors.white.withValues(alpha: 0.14)),
              width: isFocused ? 2.0 : 1.0,
            ),
          ),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                label,
                style: TextStyle(
                  color: isPrimary || isFocused
                      ? Colors.white
                      : Colors.white.withValues(alpha: 0.9),
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
