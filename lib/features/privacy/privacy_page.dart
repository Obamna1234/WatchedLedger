import 'package:flutter/material.dart';

import '../../core/app_scope.dart';

/// Plain statement of what leaves the device. Keep in sync with PRIVACY.md
/// and NetClient.allowedHosts.
class PrivacyPage extends StatelessWidget {
  const PrivacyPage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = AppScope.of(context).settings;

    Widget heading(String text) => Padding(
          padding: const EdgeInsets.only(top: 20, bottom: 6),
          child: Text(text, style: theme.textTheme.titleMedium),
        );
    Widget body(String text) =>
        Text(text, style: theme.textTheme.bodyMedium?.copyWith(height: 1.4));

    Widget service(String name, String what) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 120,
                child: Text(name, style: theme.textTheme.titleSmall),
              ),
              Expanded(child: body(what)),
            ],
          ),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Privacy')),
      body: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  settings.offlineMode
                      ? 'Offline mode is ON. Nothing is leaving this device.'
                      : settings.lookupsEnabled
                          ? 'Lookups are ON. Only the items below are ever sent.'
                          : 'Lookups are OFF. Only cover images for titles you '
                              'matched earlier may still be downloaded.',
                  style: theme.textTheme.titleSmall,
                ),
              ),
            ),
            heading('What leaves this device'),
            body(
              'Only these, and nothing at all while Offline mode is on '
              '(1 to 4 also need lookups to be on):\n'
              '1. The title you type, sent when you add a title, import a '
              'list (a few at a time, spaced out), tap "Look up details" or '
              'use "Match uncategorised titles". If nothing is found it may '
              'be tried again without extra words like "tv series".\n'
              '2. A request for a cover picture, the first time a cover is '
              'shown. After that it is kept on this device.\n'
              '3. A director, author or host name, only when you tap '
              '"More by…".\n'
              '4. A show\u2019s TVmaze number, when you open its episode '
              'list, and about once a day for shows you follow if "New '
              'episode reminders" is on. The phone then sets its own '
              'reminders; there is no push server or account.\n'
              '5. The question "what is the newest version?", sent to '
              'GitHub about once a day on Wi-Fi (mobile data only if you '
              'allow everything on it) if "Check for updates '
              'automatically" is on (More > App updates). Tapping "Update" '
              'downloads the new version from GitHub, checks it, and '
              'Android asks you before installing it.\n\n'
              'Nothing else is sent: no account, no device ID, no list '
              'contents, no cookies. Requests use HTTPS and name the app '
              'only as "WatchedLedger". Wikimedia (Wikipedia, Wikidata and '
              'their picture server) also gets its version and GitHub page '
              '(github.com/Obamna1234/WatchedLedger), '
              'because they slow down apps that don\u2019t say who they are. '
              'Like any internet request, the service can see your IP '
              'address.',
            ),
            body(
              'Mobile data: by default nothing is fetched on mobile data '
              '(More > Use mobile data). Titles added then are saved as '
              'typed and looked up once you are back on Wi-Fi.',
            ),
            heading('Who receives it'),
            service('Movies', 'Wikipedia (Wikimedia Foundation), then iTunes'),
            service('Series', 'TVmaze, then iTunes Search if needed'),
            service('Books', 'Open Library (Internet Archive), then Google Books'),
            service('Audiobooks', 'iTunes Search, then Open Library'),
            service('Podcasts', 'iTunes Search; Wikipedia only to fix a '
                'misspelled show name'),
            service('Games', 'Wikipedia'),
            service('Niche titles', 'Wikidata, only if the services above '
                'find nothing'),
            service('Links', 'Only the link you paste, sent to the site it '
                'points to, to get the title and thumbnail: YouTube, Vimeo, '
                'TikTok, Dailymotion, Spotify, SoundCloud, Reddit and X '
                '(publish.twitter.com) through their public preview service. '
                'For Facebook, Instagram and BitChute the app opens the page '
                'itself, like a browser without cookies or sign-in, and reads '
                'its preview; these sites often refuse, and then you type '
                'the title. Share-tracking bits (like "si" or "fbclid") are '
                'removed from the link first. A link saved as "Link from …" '
                'is tried again in the background every few days for a '
                'month. Web pages count as "everything" on mobile data.'),
            service('Covers', 'The same services’ image servers '
                '(mzstatic.com, static.tvmaze.com, covers.openlibrary.org / '
                'archive.org, books.google.com, upload.wikimedia.org, and for '
                'links fbcdn.net, cdninstagram.com, bitchute.com)'),
            body('The app refuses to contact any other address.'),
            heading('Never collected'),
            body(
              'No account. No analytics. No ads. No crash reporting. '
              'No tracking or advertising identifiers. No third-party SDKs.',
            ),
            heading('Your data on this device'),
            body(
              'Your library is encrypted with a random key kept in the '
              "phone's secure storage (Android Keystore / iOS Keychain), and "
              'that key never leaves this phone. Android device backups are '
              'switched off for this app; an iCloud device backup would only '
              'ever hold the encrypted file, which cannot be opened without '
              'the key. Your real backups are files you create yourself and '
              'save wherever you choose.',
            ),
            const SizedBox(height: 8),
            body(
              'Phone-to-phone sync: only when you start it, and only on '
              'your home network (never the internet). Everything sent is '
              'encrypted with the one-time code shown on the other phone.',
            ),
            const SizedBox(height: 8),
            body(
              'Home screen widget (Android): if you add it, the few titles it '
              "shows are kept in the app's private storage so the widget can "
              'draw them. Remove the widget and they are deleted. While the '
              'app lock is on it only says "Locked".',
            ),
            const SizedBox(height: 8),
            body(
              'Shared folders: when you tap Share on a folder, your phone '
              'opens its normal share menu with a plain message (titles and '
              'links). Nothing is uploaded anywhere by WatchedLedger, and '
              'private items are never included.',
            ),
            const SizedBox(height: 8),
            body(
              'Recently deleted and private items stay in the encrypted '
              'database on this phone. Deleted items are erased for good '
              'after 30 days.',
            ),
          ],
        ),
      ),
    );
  }
}
