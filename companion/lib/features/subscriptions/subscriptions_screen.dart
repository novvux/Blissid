// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/db/app_database.dart';
import '../../core/subscriptions/subscription_service.dart';
import '../common/widgets.dart';

class SubscriptionsScreen extends ConsumerStatefulWidget {
  const SubscriptionsScreen({super.key});

  @override
  ConsumerState<SubscriptionsScreen> createState() =>
      _SubscriptionsScreenState();
}

class _SubscriptionsScreenState extends ConsumerState<SubscriptionsScreen> {
  final _url = TextEditingController();
  bool _adding = false;
  bool _checking = false;
  double? _progress;
  String? _status;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final input = _url.text.trim();
    if (input.isEmpty || _adding) return;
    setState(() {
      _adding = true;
      _error = null;
    });
    try {
      await ref.read(subscriptionServiceProvider).add(input);
      if (mounted) {
        _url.clear();
        FocusScope.of(context).unfocus();
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = friendlyError(error));
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _checkNow() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _progress = 0;
      _status = 'Checking subscriptions…';
      _error = null;
    });
    try {
      final reports = await ref
          .read(subscriptionServiceProvider)
          .checkAll(
            onEvent: (event) {
              if (!mounted) return;
              setState(() {
                switch (event.type) {
                  case SubscriptionEventType.subscriptionStarted:
                    _status = 'Checking ${event.title ?? event.subscriptionId}…';
                  case SubscriptionEventType.fetched:
                    _status = 'Fetched ${event.message ?? ''}';
                  case SubscriptionEventType.skipped:
                    _status = 'Skipped ${event.title ?? event.itemKey}: '
                        '${event.message ?? ''}';
                  case SubscriptionEventType.queued:
                    _status = 'Queued ${event.title ?? event.itemKey}';
                  case SubscriptionEventType.progress:
                    _progress = event.fraction ?? _progress;
                  case SubscriptionEventType.itemDone:
                    _status = 'Done ${event.title ?? event.itemKey}';
                  case SubscriptionEventType.itemFailed:
                    _status = 'Failed ${event.title ?? event.itemKey}: '
                        '${event.message ?? ''}';
                  case SubscriptionEventType.subscriptionError:
                    _status = 'Error: ${event.message ?? ''}';
                  case SubscriptionEventType.subscriptionFinished:
                    _status = event.message ?? _status;
                }
              });
            },
          );
      if (!mounted) return;
      final done = reports.fold<int>(0, (sum, r) => sum + r.done);
      final failed = reports.fold<int>(0, (sum, r) => sum + r.failed);
      final errors = reports.where((r) => r.error != null).length;
      final enqueued = reports.fold<int>(0, (sum, r) => sum + r.newTracks.length);
      setState(() {
        _progress = 1;
        _status =
            'Checked ${reports.length}: $enqueued new, $done done, '
            '$failed failed, $errors errors';
      });
      if (done + failed + errors > 0 || reports.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Subscriptions checked: $enqueued new, $done done, $failed failed'
              '${errors > 0 ? ', $errors errors' : ''}',
            ),
          ),
        );
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _error = friendlyError(error);
          _status = null;
          _progress = null;
        });
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final subscriptions =
        ref.watch(subscriptionsProvider).asData?.value ?? const <Subscription>[];
    return Scaffold(
      appBar: AppBar(title: const Text('Subscriptions')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _url,
                  decoration: const InputDecoration(
                    labelText: 'YouTube channel or Yandex artist URL',
                    hintText: 'https://www.youtube.com/@handle (Yandex: Linux)',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _add(),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _adding ? null : _add,
                icon: _adding
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.add),
                label: const Text('Add'),
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            ErrorText(_error!),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _checking || subscriptions.isEmpty ? null : _checkNow,
                icon: _checking
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                label: Text(_checking ? 'Checking…' : 'Check now'),
              ),
              const SizedBox(width: 12),
              if (_checking || _progress != null)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LinearProgressIndicator(
                        value: _progress?.clamp(0.0, 1.0),
                        minHeight: 6,
                        borderRadius: BorderRadius.circular(3),
                      ),
                      if (_status != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            _status!,
                            style: Theme.of(context).textTheme.bodySmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          if (subscriptions.isEmpty)
            const EmptyState(
              icon: Icons.subscriptions_outlined,
              title: 'No subscriptions yet',
              message:
                  'Add a YouTube channel URL (or a Yandex artist URL on Linux) '
                  'above. New uploads are pulled into the library on "Check now" '
                  'or from the systemd timer.',
            )
          else
            for (final subscription in subscriptions)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _SubscriptionCard(subscription: subscription),
              ),
        ],
      ),
    );
  }
}

class _SubscriptionCard extends ConsumerWidget {
  const _SubscriptionCard({required this.subscription});

  final Subscription subscription;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items =
        ref.watch(subscriptionItemsProvider(subscription.id)).asData?.value ??
        const <SubscriptionItem>[];
    final counts = <String, int>{};
    for (final item in items) {
      counts[item.state] = (counts[item.state] ?? 0) + 1;
    }
    final service = ref.read(subscriptionServiceProvider);
    final lastChecked = subscription.lastCheckedAt;
    final countsText = items.isEmpty
        ? 'no items yet'
        : [
            if ((counts['new'] ?? 0) > 0) '${counts['new']} new',
            if ((counts['queued'] ?? 0) > 0) '${counts['queued']} queued',
            if ((counts['done'] ?? 0) > 0) '${counts['done']} done',
            if ((counts['failed'] ?? 0) > 0) '${counts['failed']} failed',
            if ((counts['skipped'] ?? 0) > 0) '${counts['skipped']} skipped',
          ].join(' · ');
    return Card(
      child: ListTile(
        title: Text(
          subscription.displayName.isEmpty
              ? subscription.ref
              : subscription.displayName,
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(subscription.ref, maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 2),
            Text(
              [
                subscription.enabled ? 'enabled' : 'paused',
                countsText,
                lastChecked == null
                    ? 'never checked'
                    : 'checked ${lastChecked.toLocal().toIso8601String().substring(0, 16).replaceFirst('T', ' ')}',
              ].join(' · '),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Switch(
              value: subscription.enabled,
              onChanged: (value) => service.toggle(
                subscription.id,
                enabled: value,
              ),
            ),
            IconButton(
              tooltip: 'Remove subscription',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => service.remove(subscription.id),
            ),
          ],
        ),
      ),
    );
  }
}
