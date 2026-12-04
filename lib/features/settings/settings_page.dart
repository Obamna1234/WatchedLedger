import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../core/build_info.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../data/data_page.dart';
import '../duplicates/duplicates_page.dart';
import '../import/import_page.dart';
import '../match/match_page.dart';
import '../update/update_page.dart';
import '../lock/lock_settings_page.dart';
import '../privacy/privacy_page.dart';
import '../sync/sync_page.dart';
import '../trash/trash_page.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final settings = scope.settings;
    final theme = Theme.of(context);

    Widget section(String title) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
          child: Text(
            title,
            style: theme.textTheme.titleSmall
                ?.copyWith(color: theme.colorScheme.primary),
          ),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: ListenableBuilder(
        listenable: Listenable.merge(
            [settings, scope.network, scope.lock, scope.updater]),
        builder: (context, _) => ListView(
          children: [
            section('Your lists'),
            ListTile(
              leading: const Icon(Icons.playlist_add),
              title: const Text('Import a list or file'),
              subtitle: const Text('Paste a list, or pick a text, CSV or '
                  'Samsung Notes file'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const ImportPage()),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.save_alt),
              title: const Text('Backup and export'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const DataPage()),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.travel_explore),
              title: const Text('Match uncategorised titles'),
              subtitle: const Text('Look up titles saved as typed, e.g. '
                  'after "Skip the rest" on an import'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const MatchPage()),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.content_copy_outlined),
              title: const Text('Find duplicates'),
              subtitle: const Text('Merge things added more than once'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const DuplicatesPage()),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.restore_from_trash_outlined),
              title: const Text('Recently deleted'),
              subtitle: const Text('Kept for 30 days'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const TrashPage()),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.sync),
              title: const Text('Sync with another phone'),
              subtitle: const Text('Over your home Wi-Fi, encrypted, no '
                  'account or server.'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SyncPage()),
              ),
            ),
            if (scope.reminders case final reminders?) ...[
              section('Reminders'),
              const ListTile(
                leading: Icon(Icons.event_available_outlined),
                title: Text('Release-day reminders'),
                subtitle: Text('Mark anything "Not out yet" with a date '
                    '(tap it, then Not out yet) and the phone reminds you on '
                    'the day, if notifications are allowed. Those items sit '
                    'at the top of their list.'),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.notifications_active_outlined),
                title: const Text('New episode reminders'),
                subtitle: const Text(
                  'For shows you follow (Series → Edit → Episodes). About '
                  'once a day the app asks TVmaze for their episode lists; '
                  'the phone then reminds you on the air date.',
                ),
                value: settings.episodeReminders,
                onChanged: (on) async {
                  if (!on) {
                    await settings.setEpisodeReminders(false);
                    await reminders.cancelAll();
                    return;
                  }
                  final allowed = await reminders.requestPermission();
                  if (!allowed) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text('Notifications are blocked for this '
                              'app in your phone settings.')));
                    }
                    return;
                  }
                  await settings.setEpisodeReminders(true);
                  await reminders.run(force: true);
                },
              ),
            ],
            section('Appearance'),
            for (final mode in AppThemeModeLabels.shown)
              ListTile(
                title: Text(mode.label),
                trailing: settings.themeMode == mode
                    ? Icon(Icons.check, color: theme.colorScheme.primary)
                    : null,
                onTap: () => settings.setThemeMode(mode),
              ),
            section('Use mobile data'),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Text(
                'Right now: ${scope.network.label}',
                style: theme.textTheme.bodySmall,
              ),
            ),
            for (final option in MobileDataUse.values)
              ListTile(
                title: Text(option.label),
                subtitle: Text(option.description),
                trailing: settings.mobileData == option
                    ? Icon(Icons.check, color: theme.colorScheme.primary)
                    : null,
                onTap: () => settings.setMobileData(option),
              ),
            section('Privacy'),
            SwitchListTile(
              title: const Text('Look up titles automatically'),
              subtitle: const Text(
                'Finds the proper name, year, genre and cover when you add '
                'something. Off: titles are saved exactly as typed.',
              ),
              value: settings.lookupsEnabled,
              onChanged: settings.setLookupsEnabled,
            ),
            SwitchListTile(
              title: const Text('Offline mode'),
              subtitle: const Text(
                'Blocks every network request, including title lookups and '
                'cover downloads.',
              ),
              value: settings.offlineMode,
              onChanged: settings.setOfflineMode,
            ),
            if (scope.lock case final lock?)
              ListTile(
                leading: const Icon(Icons.lock_outline),
                title: const Text('App lock'),
                subtitle: Text(lock.enabled ? 'On' : 'Off'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                      builder: (_) => LockSettingsPage(lock: lock)),
                ),
              ),
            ListTile(
              leading: const Icon(Icons.shield_outlined),
              title: const Text('What leaves this device'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const PrivacyPage()),
              ),
            ),
            section('About'),
            ListTile(
              leading: const Icon(Icons.system_update),
              title: const Text('App updates'),
              subtitle: Text(scope.updater?.available != null
                  ? 'Version ${scope.updater!.available!.version} is ready. '
                      'Tap to update'
                  : 'Version $kAppVersion ($kGitCommit)'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const UpdatePage()),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
