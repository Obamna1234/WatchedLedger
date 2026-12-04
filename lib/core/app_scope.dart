import 'package:flutter/widgets.dart';

import '../data/covers/cover_cache.dart';
import '../data/db/database.dart';
import '../data/lookup/background_matcher.dart';
import '../data/lookup/lookup_service.dart';
import '../data/lookup/match_queue.dart';
import 'lock/app_lock.dart';
import 'net/net_client.dart';
import 'reminders.dart';
import 'net/network_status.dart';
import 'settings.dart';
import 'update/app_updater.dart';

/// Makes the app's services available to every screen.
class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.db,
    required this.settings,
    required this.net,
    required this.lookup,
    required this.covers,
    required this.network,
    this.matcher,
    this.matchQueue,
    this.lock,
    this.reminders,
    this.updater,
    this.showPrivate = true,
    required super.child,
  });

  final AppDatabase db;
  final SettingsController settings;
  final NetClient net;
  final LookupService lookup;
  final CoverCache covers;
  final NetworkStatus network;

  /// Matches titles saved as typed once lookups are possible (null in tests).
  final BackgroundMatcher? matcher;

  /// "Match uncategorised titles" running in the background (null in
  /// tests; the Match page then makes its own).
  final MatchQueue? matchQueue;

  /// Optional PIN / biometric lock (null in tests).
  final AppLock? lock;

  /// "New episode" reminders (null in tests).
  final ReminderService? reminders;

  /// In-app updates from GitHub releases (null in tests).
  final AppUpdater? updater;

  /// False while private items are hidden (app lock on, not revealed).
  final bool showPrivate;

  bool isVisible(MediaItem i) => showPrivate || !i.isPrivate;

  static AppScope of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'No AppScope above this widget');
    return scope!;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) =>
      db != oldWidget.db ||
      settings != oldWidget.settings ||
      net != oldWidget.net ||
      lookup != oldWidget.lookup ||
      covers != oldWidget.covers ||
      network != oldWidget.network ||
      matcher != oldWidget.matcher ||
      matchQueue != oldWidget.matchQueue ||
      lock != oldWidget.lock ||
      reminders != oldWidget.reminders ||
      updater != oldWidget.updater ||
      showPrivate != oldWidget.showPrivate;
}
