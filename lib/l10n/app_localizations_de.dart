// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for German (`de`).
class AppLocalizationsDe extends AppLocalizations {
  AppLocalizationsDe([String locale = 'de']) : super(locale);

  @override
  String get tabDiscover => 'Entdecken';

  @override
  String get tabHome => 'Start';

  @override
  String get tabMeet => 'Treffen';

  @override
  String get tabMessages => 'Nachrichten';

  @override
  String get youAreDiscoverable => 'Du bist sichtbar';

  @override
  String get youAreNotDiscoverable => 'Du bist nicht sichtbar';

  @override
  String get discoverableSub =>
      'Leute in der Nähe können dich sehen — tippe, um sie zu treffen';

  @override
  String get incognitoSub => 'Inkognito ist an — andere sehen dich nicht';

  @override
  String get notDiscoverableSub => 'Tippe, um Leute in der Nähe zu treffen';

  @override
  String get letsGo => 'Los geht’s!';

  @override
  String get endSession => 'Sitzung beenden';

  @override
  String get discoverableForNext => 'Sichtbar für die nächsten';

  @override
  String get setDistance => 'Entfernung festlegen';

  @override
  String timeRemaining(String time) {
    return 'Verbleibende Zeit: $time';
  }

  @override
  String get incognitoMode => 'Du bist im Inkognito-Modus';

  @override
  String get connect => 'Verbinden';

  @override
  String get requested => 'Angefragt';

  @override
  String get connected => 'Verbunden';

  @override
  String get message => 'Nachricht';

  @override
  String get unblock => 'Entsperren';

  @override
  String get blockList => 'Blockierliste';

  @override
  String get settingsLanguage => 'Sprache';

  @override
  String get settingsTimeFormat => 'Zeitformat';

  @override
  String get settingsAccessibility => 'Barrierefreiheit';

  @override
  String get settingsPrivacy => 'Datenschutz & Sicherheit';

  @override
  String get settingsDiscoverableTime => 'Sichtbarkeitsdauer';

  @override
  String get settingsProximity => 'Näherungsdistanz';

  @override
  String get settingsMood => 'Stimmungsring';

  @override
  String get settingsShare => 'Profil teilen';

  @override
  String get settingsVerification => 'Identitätsprüfung';

  @override
  String get logOut => 'Abmelden';

  @override
  String get getPro => 'MetAfter Pro holen';

  @override
  String get seeProfile => 'Profil ansehen';
}
