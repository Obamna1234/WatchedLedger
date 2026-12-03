import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../core/build_info.dart';
import '../../core/open_link.dart';
import '../../core/update/app_updater.dart';

/// More → App updates: which version this is, whether a newer one is out,
/// and updating it from inside the app.
class UpdatePage extends StatelessWidget {
  const UpdatePage({super.key});

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final updater = scope.updater;
    final settings = scope.settings;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('App updates')),
      body: updater == null
          ? const Center(child: Text('Updates are not available here.'))
          : ListenableBuilder(
              listenable: Listenable.merge([updater, settings]),
              builder: (context, _) {
                final release = updater.available;
                final busy = updater.step == UpdateStep.checking ||
                    updater.step == UpdateStep.downloading ||
                    updater.step == UpdateStep.checkingFile ||
                    updater.step == UpdateStep.installing;
                return ListView(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  children: [
                    ListTile(
                      leading: const Icon(Icons.info_outline),
                      title: Text('This is version $kAppVersion'),
                      subtitle: Text(release != null
                          ? 'Version ${release.version} is out.'
                          : settings.lastUpdateCheck == null
                              ? 'Not checked yet.'
                              : "You're up to date."),
                    ),
                    if (release != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: UpdateButton(updater: updater),
                      ),
                    if (updater.step == UpdateStep.downloading ||
                        updater.step == UpdateStep.checkingFile)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                        child: LinearProgressIndicator(value: updater.progress),
                      ),
                    if (updater.problem != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: Text(updater.problem!,
                            style: theme.textTheme.bodyMedium
                                ?.copyWith(color: theme.colorScheme.error)),
                      ),
                    const SizedBox(height: 8),
                    ListTile(
                      leading: const Icon(Icons.refresh),
                      title: const Text('Check now'),
                      enabled: !busy,
                      onTap: () => updater.check(force: true),
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.update),
                      title: const Text('Check for updates automatically'),
                      subtitle: const Text(
                          'About once a day, on Wi-Fi, never in Offline mode.'),
                      value: settings.updateChecks,
                      onChanged: settings.setUpdateChecks,
                    ),
                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        'Only the question "what is the newest version?" is '
                        "sent to GitHub, where WatchedLedger's releases live. "
                        "GitHub sees your phone's internet address, like any "
                        'website. Nothing about your lists is ever sent.\n\n'
                        'Before installing, the app checks the download '
                        "matches the release's checksum and is signed with "
                        "the same key as the app you have, and Android's own "
                        'installer asks you to confirm.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }
}

/// "Update to 1.4.0" (Android) or "Open the release page" (iPhone, where
/// AltStore / SideStore install it).
class UpdateButton extends StatelessWidget {
  const UpdateButton({super.key, required this.updater});

  final AppUpdater updater;

  @override
  Widget build(BuildContext context) {
    final release = updater.available;
    if (release == null) return const SizedBox.shrink();
    final busy = updater.step == UpdateStep.downloading ||
        updater.step == UpdateStep.checkingFile ||
        updater.step == UpdateStep.installing;
    if (!updater.canInstallInApp) {
      return FilledButton.icon(
        onPressed: () => openLink(context, release.pageUrl.toString()),
        icon: const Icon(Icons.open_in_new),
        label: Text('Get ${release.version} (AltStore, SideStore or GitHub)'),
      );
    }
    if (updater.step == UpdateStep.downloading) {
      return OutlinedButton.icon(
        onPressed: updater.cancel,
        icon: const Icon(Icons.close),
        label: const Text('Stop the download'),
      );
    }
    return FilledButton.icon(
      onPressed: busy ? null : updater.downloadAndInstall,
      icon: const Icon(Icons.system_update),
      label: Text(updater.step == UpdateStep.checkingFile
          ? 'Checking the download…'
          : 'Update to ${release.version}'),
    );
  }
}
