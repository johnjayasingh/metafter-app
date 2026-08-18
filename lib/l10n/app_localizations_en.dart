// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get tabDiscover => 'Discover';

  @override
  String get tabHome => 'Home';

  @override
  String get tabMeet => 'Meet';

  @override
  String get tabMessages => 'Messages';

  @override
  String get youAreDiscoverable => 'You are discoverable';

  @override
  String get youAreNotDiscoverable => 'You are not discoverable';

  @override
  String get discoverableSub => 'People nearby can see you — tap to meet them';

  @override
  String get incognitoSub => 'Incognito is on — others can\'t see you';

  @override
  String get notDiscoverableSub => 'Tap to connect with people nearby';

  @override
  String get letsGo => 'Let’s Go!';

  @override
  String get endSession => 'End Session';

  @override
  String get discoverableForNext => 'Discoverable for the next';

  @override
  String get setDistance => 'Set Distance';

  @override
  String timeRemaining(String time) {
    return 'Time Remaining: $time';
  }

  @override
  String get incognitoMode => 'You are in incognito mode';

  @override
  String get connect => 'Connect';

  @override
  String get requested => 'Requested';

  @override
  String get connected => 'Connected';

  @override
  String get message => 'Message';

  @override
  String get unblock => 'Unblock';

  @override
  String get blockList => 'Block List';

  @override
  String get settingsLanguage => 'Language';

  @override
  String get settingsTimeFormat => 'Time Format';

  @override
  String get settingsAccessibility => 'Accessibility';

  @override
  String get settingsPrivacy => 'Privacy & Security';

  @override
  String get settingsDiscoverableTime => 'Discoverable Time';

  @override
  String get settingsProximity => 'Proximity Distance';

  @override
  String get settingsMood => 'Set Mood Ring';

  @override
  String get settingsShare => 'Share Profile';

  @override
  String get settingsVerification => 'Identity Verification';

  @override
  String get logOut => 'Log Out';

  @override
  String get getPro => 'Get MetAfter Pro';

  @override
  String get seeProfile => 'See Profile';
}
