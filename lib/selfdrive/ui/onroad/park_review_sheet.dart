// Park-only 1-tap Drive Review Sheet for silent auto-flagged 5090 LoRA clips.
//
// Strictly gated to Park / continuous standstill (or Demo Park toggle) and
// immediately auto-dismissed by HudUxOverlay if vEgo > 0.5 m/s.

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/flagged_moments.dart';

class ParkReviewSheet extends StatefulWidget {
  final FlaggedMomentStore store;
  final VoidCallback onClose;

  const ParkReviewSheet({
    super.key,
    required this.store,
    required this.onClose,
  });

  @override
  State<ParkReviewSheet> createState() => _ParkReviewSheetState();
}

class _ParkReviewSheetState extends State<ParkReviewSheet> {
  final Set<String> _collapsingIds = {};
  String _exportStatus = '';

  Future<void> _applyTag(FlaggedMoment m, String tag) async {
    if (_collapsingIds.contains(m.id)) return;
    setState(() => _collapsingIds.add(m.id));
    await Future<void>.delayed(const Duration(milliseconds: 180));
    await widget.store.reviewMoment(m.id, tag);
    if (mounted) {
      setState(() => _collapsingIds.remove(m.id));
    }
  }

  Future<void> _discard(FlaggedMoment m) async {
    if (_collapsingIds.contains(m.id)) return;
    setState(() => _collapsingIds.add(m.id));
    await Future<void>.delayed(const Duration(milliseconds: 180));
    await widget.store.discardMoment(m.id);
    if (mounted) {
      setState(() => _collapsingIds.remove(m.id));
    }
  }

  Future<void> _exportManifest() async {
    final path = await widget.store.exportLoraManifest();
    if (!mounted) return;
    setState(() {
      _exportStatus = path.isNotEmpty ? '5090 manifest exported' : 'Export failed';
    });
  }

  String _formatTime(String iso) {
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return iso;
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final items = widget.store.unreviewedMoments;
        return Align(
          alignment: Alignment.bottomCenter,
          child: Container(
            key: const Key('park-review-sheet'),
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            constraints: const BoxConstraints(
              maxWidth: 720,
              maxHeight: 360,
            ),
            decoration: BoxDecoration(
              color: const Color(0xE80B1220),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: const Color(0x1AFFFFFF),
                width: 1.0,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x99000000),
                  blurRadius: 24,
                  offset: Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 10, 10),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.local_parking_rounded,
                        color: Color(0xFF22D3EE),
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Park Review (${items.length})',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (_exportStatus.isNotEmpty)
                              Text(
                                _exportStatus,
                                style: const TextStyle(
                                  color: Color(0xFF10B981),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                          ],
                        ),
                      ),
                      TextButton.icon(
                        key: const Key('park-review-export'),
                        onPressed: _exportManifest,
                        style: TextButton.styleFrom(
                          foregroundColor: const Color(0xFF22D3EE),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                        ),
                        icon: const Icon(Icons.file_download_rounded, size: 16),
                        label: const Text(
                          'Export 5090 Manifest',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        key: const Key('park-review-close'),
                        onPressed: widget.onClose,
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white70,
                          size: 20,
                        ),
                        tooltip: 'Close',
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: Color(0x1AFFFFFF)),
                // Body
                if (items.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28, horizontal: 16),
                    child: Text(
                      'All flagged clips reviewed.',
                      style: TextStyle(
                        color: Colors.white60,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.all(12),
                      itemCount: items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final m = items[index];
                        final collapsing = _collapsingIds.contains(m.id);
                        return _ParkReviewRow(
                          key: Key('park-review-row-${m.id}'),
                          moment: m,
                          timeLabel: _formatTime(m.timestampIso),
                          collapsing: collapsing,
                          onTag: (tag) => _applyTag(m, tag),
                          onDiscard: () => _discard(m),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ParkReviewRow extends StatelessWidget {
  final FlaggedMoment moment;
  final String timeLabel;
  final bool collapsing;
  final ValueChanged<String> onTag;
  final VoidCallback onDiscard;

  const _ParkReviewRow({
    super.key,
    required this.moment,
    required this.timeLabel,
    required this.collapsing,
    required this.onTag,
    required this.onDiscard,
  });

  Color _reasonColor(String eventSource) => switch (eventSource) {
        kFlagEventAutoOverride => const Color(0xFFF59E0B),
        kFlagEventAutoDecel => const Color(0xFFFF5A36),
        kFlagEventAutoFallback => const Color(0xFF60A5FA),
        _ => const Color(0xFF22D3EE),
      };

  @override
  Widget build(BuildContext context) {
    final reasonLabel = flagEventReasonLabel(moment.eventSource);
    final reasonColor = _reasonColor(moment.eventSource);
    final routeLabel = routeSourceLabel(parseRouteSource(moment.routeSource));
    final modelText = moment.planSha.isNotEmpty
        ? '${moment.activeModel.isNotEmpty ? moment.activeModel : moment.modelRunner} · ${moment.planSha}'
        : (moment.activeModel.isNotEmpty ? moment.activeModel : moment.modelRunner);

    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 180),
        opacity: collapsing ? 0.0 : 1.0,
        child: collapsing
            ? const SizedBox.shrink()
            : Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                decoration: BoxDecoration(
                  color: const Color(0x66131D2E),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0x1AFFFFFF)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Metadata line
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          timeLabel,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: reasonColor.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: reasonColor.withValues(alpha: 0.65),
                            ),
                          ),
                          child: Text(
                            reasonLabel,
                            style: TextStyle(
                              color: reasonColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Text(
                          modelText,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (routeLabel.isNotEmpty)
                          Text(
                            routeLabel,
                            style: const TextStyle(
                              color: Color(0xFF94A3B8),
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        Text(
                          '${moment.speedMph.round()} mph',
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 11,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    // Single row of 48 dp touch-target 1-tap tag buttons + Discard icon
                    Row(
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                _TagButton(
                                  key: Key('park-tag-curb-cut-${moment.id}'),
                                  label: 'Curb Cut',
                                  accent: const Color(0xFFF59E0B),
                                  onTap: () => onTag('Curb Cut'),
                                ),
                                const SizedBox(width: 6),
                                _TagButton(
                                  key: Key('park-tag-wide-exit-${moment.id}'),
                                  label: 'Wide Exit',
                                  accent: const Color(0xFFF59E0B),
                                  onTap: () => onTag('Wide Exit'),
                                ),
                                const SizedBox(width: 6),
                                _TagButton(
                                  key: Key('park-tag-late-decel-${moment.id}'),
                                  label: 'Late Decel',
                                  accent: const Color(0xFFFF5A36),
                                  onTap: () => onTag('Late Decel'),
                                ),
                                const SizedBox(width: 6),
                                _TagButton(
                                  key: Key('park-tag-clean-turn-${moment.id}'),
                                  label: 'Clean Turn',
                                  accent: const Color(0xFF10B981),
                                  onTap: () => onTag('Clean Turn'),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        SizedBox(
                          width: 48,
                          height: 48,
                          child: IconButton(
                            key: Key('park-tag-discard-${moment.id}'),
                            onPressed: onDiscard,
                            tooltip: 'Discard',
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              color: Color(0xFF64748B),
                              size: 22,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _TagButton extends StatelessWidget {
  final String label;
  final Color accent;
  final VoidCallback onTap;

  const _TagButton({
    super.key,
    required this.label,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Material(
        color: accent.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: accent.withValues(alpha: 0.65)),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: accent,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
