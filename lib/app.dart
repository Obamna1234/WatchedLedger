import 'package:flutter/material.dart';

import 'core/app_scope.dart';
import 'core/lock/app_lock.dart';
import 'core/reminders.dart';
import 'core/net/net_client.dart';
import 'core/net/network_status.dart';
import 'core/settings.dart';
import 'core/theme.dart';
import 'core/update/app_updater.dart';
import 'data/covers/cover_cache.dart';
import 'data/db/database.dart';
import 'data/lookup/background_matcher.dart';
import 'data/lookup/lookup_service.dart';
import 'data/lookup/match_queue.dart';
import 'features/home/home_page.dart';
import 'features/lock/lock_gate.dart';

/// Everything created once at startup after the database opens.
class AppServices {
  const AppServices({
    required this.db,
    required this.settings,
    required this.net,
    required this.lookup,
    required this.covers,
    required this.network,
    required this.matcher,
    this.matchQueue,
    this.lock,
    this.reminders,
    this.updater,
  });

  final AppDatabase db;
  final SettingsController settings;
  final NetClient net;
  final LookupService lookup;
  final CoverCache covers;
  final NetworkStatus network;
  final BackgroundMatcher matcher;
  final MatchQueue? matchQueue;
  final AppLock? lock;
  final ReminderService? reminders;
  final AppUpdater? updater;
}

class WatchedLedgerApp extends StatelessWidget {
  const WatchedLedgerApp({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final settings = services.settings;
    // Rebuilt when the lock changes, so private items show or hide everywhere.
    return ListenableBuilder(
      listenable: Listenable.merge([services.lock]),
      builder: (context, child) => _scope(child!),
      child: ListenableBuilder(
        listenable: settings,
        builder: (context, _) {
          final mode = settings.themeMode;
          return MaterialApp(
            title: 'WatchedLedger',
            debugShowCheckedModeBanner: false,
            theme: mode.lightData(),
            darkTheme: mode.darkData(),
            themeMode: mode.materialMode,
            home: const HomePage(),
            builder: services.lock == null
                ? null
                : (context, child) => LockGate(
                      lock: services.lock!,
                      child: child ?? const SizedBox.shrink(),
                    ),
          );
        },
      ),
    );
  }

  Widget _scope(Widget child) {
    return AppScope(
      showPrivate: services.lock?.privateVisible ?? true,
      db: services.db,
      settings: services.settings,
      net: services.net,
      lookup: services.lookup,
      covers: services.covers,
      network: services.network,
      matcher: services.matcher,
      matchQueue: services.matchQueue,
      lock: services.lock,
      reminders: services.reminders,
      updater: services.updater,
      child: child,
    );
  }
}
