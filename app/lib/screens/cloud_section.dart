import 'package:flutter/material.dart';

import '../app_session.dart';
import '../cloud/cloud_sync.dart';
import '../theme.dart';

/// The iCloud part of More: the switch, when it last synced, and why it
/// can't sync when it can't.
class CloudSection extends StatelessWidget {
  const CloudSection({super.key, required this.session});

  final AppSession session;

  @override
  Widget build(BuildContext context) {
    final outcome = session.cloudOutcome;
    final blocked = outcome == CloudOutcome.noAccount || outcome == CloudOutcome.restricted;
    final last = session.cloudLastSynced;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.cloud_outlined),
          title: const Text('Sync with iCloud'),
          subtitle: Text(
            blocked
                ? 'Sign in to iCloud in the Settings app to keep your iPhone and iPad in step.'
                : 'Keeps your iPhone and iPad in step: projects, PDFs, notes, counters and the ruler.',
          ),
          value: session.cloudEnabled && !blocked,
          onChanged: blocked ? null : session.setCloudEnabled,
        ),
        if (blocked)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(color: PurlnoteColors.blush, borderRadius: BorderRadius.circular(14)),
            child: Text(
              outcome == CloudOutcome.restricted
                  ? 'iCloud is turned off for this device. Everything stays on this device for now.'
                  : 'This device isn\'t signed in to iCloud. Everything stays on this device for now.',
            ),
          )
        else if (session.cloudEnabled) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: session.cloudSyncing
                ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                : Icon(outcome == CloudOutcome.unavailable ? Icons.cloud_off_outlined : Icons.check),
            title: const Text('Last synced'),
            subtitle: outcome == CloudOutcome.unavailable && !session.cloudSyncing
                ? const Text('iCloud can\'t be reached right now. It tries again by itself.')
                : session.cloudReport == null
                    ? null
                    : Text(session.cloudReport!, style: const TextStyle(fontSize: 12)),
            trailing: Text(
              session.cloudSyncing ? 'Syncing…' : _when(context, last),
              style: const TextStyle(color: PurlnoteColors.plumMuted),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: session.cloudSyncing ? null : () => session.syncCloud(),
              child: const Text('Sync now'),
            ),
          ),
        ],
      ],
    );
  }

  static String _when(BuildContext context, DateTime? time) {
    if (time == null) return 'Not yet';
    final age = DateTime.now().difference(time);
    if (age.inMinutes < 1) return 'Just now';
    if (age.inHours < 1) return '${age.inMinutes} min ago';
    final day = DateUtils.dateOnly(time);
    if (day == DateUtils.dateOnly(DateTime.now())) return TimeOfDay.fromDateTime(time).format(context);
    return MaterialLocalizations.of(context).formatShortMonthDay(time);
  }
}

/// Asks, the first time, whether to put this device's notebook together
/// with the one already in iCloud from another device.
Future<void> askToCombine(BuildContext context, AppSession session, CloudPreview preview) async {
  final combine = await showModalBottomSheet<bool>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    useSafeArea: true,
    builder: (context) => _CombineSheet(preview: preview),
  );
  if (combine == true) {
    await session.syncCloud(approved: true);
  } else {
    await session.declineCloudMerge();
  }
}

class _CombineSheet extends StatelessWidget {
  const _CombineSheet({required this.preview});

  final CloudPreview preview;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    String count(int n, String one, String many) => '$n ${n == 1 ? one : many}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 56,
            height: 56,
            alignment: Alignment.center,
            decoration: BoxDecoration(gradient: plumGlowBand, borderRadius: BorderRadius.circular(16)),
            child: const Icon(Icons.cloud, color: PurlnoteColors.marigold, size: 30),
          ),
          const SizedBox(height: 14),
          Text('Your other device is here too', style: text.headlineSmall),
          const SizedBox(height: 8),
          const Text(
            'iCloud already has a notebook from another device. Purlnote will put the two together. '
            'Nothing is deleted.',
            style: TextStyle(color: PurlnoteColors.plumMuted, height: 1.4),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: PurlnoteColors.lilacMist, borderRadius: BorderRadius.circular(14)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (preview.projects > 0)
                  Text(count(preview.projects, 'project made in Purlnote', 'projects made in Purlnote')),
                if (preview.patterns > 0) Text(count(preview.patterns, 'imported pattern', 'imported patterns')),
                if (preview.markedPatterns > 0)
                  Text('Notes and highlights on ${count(preview.markedPatterns, 'pattern', 'patterns')}'),
                if (preview.projects + preview.patterns + preview.markedPatterns == 0)
                  const Text('Counters, reading places and settings'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'If both have a row count for the same project, the higher one is kept. '
            'Notes written on both are kept side by side.',
            style: TextStyle(fontSize: 13, color: PurlnoteColors.plumMuted),
          ),
          const SizedBox(height: 20),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Put them together')),
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
        ],
      ),
    );
  }
}
