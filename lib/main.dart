import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'core/lock/app_lock.dart';
import 'core/lock/platform_lock.dart';
import 'core/net/net_client.dart';
import 'core/net/network_status.dart';
import 'core/reminders.dart';
import 'core/settings.dart';
import 'core/update/app_updater.dart';
import 'core/theme.dart';
import 'data/covers/cover_cache.dart';
import 'data/db/open.dart';
import 'data/lookup/background_matcher.dart';
import 'data/lookup/lookup_service.dart';
import 'data/lookup/match_queue.dart';
import 'features/recovery/recovery_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BootApp());
}

/// Opens the encrypted database, then shows either the app or a recovery
/// screen if the database can't be unlocked.
class BootApp extends StatefulWidget {
  const BootApp({super.key});

  @override
  State<BootApp> createState() => _BootAppState();
}

class _BootAppState extends State<BootApp> {
  OpenResult? _result;
  AppServices? _services;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    if (_result != null) setState(() => _result = null);
    var result = await openAppDatabase();
    if (result is DbFailed) {
      // Right after the phone starts, its secure key store can briefly
      // refuse requests. Try once more before showing the problem screen.
      debugPrint('WatchedLedger: opening the library failed, retrying: '
          '${result.message}');
      await Future<void>.delayed(const Duration(seconds: 2));
      result = await openAppDatabase();
      if (result is DbFailed) {
        debugPrint('WatchedLedger: opening the library failed: '
            '${result.message}');
      }
    }
    AppServices? services;
    if (result is DbOpened) {
      // Diary upkeep: entries for older finished items, none left orphaned.
      await result.db.purgeTrash();
      await result.db.tidyOrphans();
      await result.db.backfillDiary();
      final settings = SettingsController(result.db);
      await settings.load();
      final network = NetworkStatus();
      await network.start();
      final net = NetClient(
        isOffline: () => settings.offlineMode,
        // Wi-Fi is always fine; on mobile data the setting decides.
        mayUseConnection: (purpose) =>
            !network.isMetered || settings.mobileData.allows(purpose),
        hostSpacing: NetClient.politeSpacing,
      );
      final lookup = LookupService(net);
      final covers = await CoverCache.open(net);
      final matchQueue = MatchQueue(
        db: result.db,
        lookup: lookup,
        covers: covers,
        net: net,
        settings: settings,
      );
      final matcher = BackgroundMatcher(
        db: result.db,
        lookup: lookup,
        covers: covers,
        net: net,
        settings: settings,
        paused: () => matchQueue.running,
      );
      // Fill in details/covers when the connection or settings allow it.
      network.addListener(matcher.run);
      settings.addListener(matcher.run);
      unawaited(Future<void>.delayed(const Duration(seconds: 3), matcher.run));
      final reminders =
          ReminderService(db: result.db, settings: settings, net: net);
      network.addListener(() => unawaited(reminders.run()));
      unawaited(Future<void>.delayed(const Duration(seconds: 5), reminders.run));
      final lock = AppLock(
        storage: SecureLockStorage(),
        biometrics: DeviceBiometrics(),
      );
      await lock.load();
      // In-app updates: about once a day on Wi-Fi, never in Offline mode.
      final updater = AppUpdater(
        net: net,
        settings: settings,
        downloadsDir: getTemporaryDirectory,
      );
      unawaited(updater.cleanUp());
      network.addListener(() => unawaited(updater.check()));
      unawaited(Future<void>.delayed(const Duration(seconds: 8), updater.check));
      services = AppServices(
        db: result.db,
        settings: settings,
        net: net,
        lookup: lookup,
        covers: covers,
        network: network,
        matcher: matcher,
        matchQueue: matchQueue,
        lock: lock,
        reminders: reminders,
        updater: updater,
      );
    }
    if (!mounted) return;
    setState(() {
      _result = result;
      _services = services;
    });
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final services = _services;
    if (result is DbOpened && services != null) {
      return WatchedLedgerApp(services: services);
    }
    return MaterialApp(
      title: 'WatchedLedger',
      debugShowCheckedModeBanner: false,
      theme: slateTheme(),
      darkTheme: darkTheme(),
      home: switch (result) {
        null => const Scaffold(body: Center(child: CircularProgressIndicator())),
        final DbKeyProblem problem => RecoveryPage(
            problem: problem,
            onStartFresh: () async {
              await moveUnreadableDatabaseAside(problem.file);
              await _open();
            },
            onRetry: _open,
          ),
        final DbFailed failure => RecoveryPage(failure: failure, onRetry: _open),
        DbOpened() => const SizedBox.shrink(),
      },
    );
  }
}
