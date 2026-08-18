// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for French (`fr`).
class AppLocalizationsFr extends AppLocalizations {
  AppLocalizationsFr([String locale = 'fr']) : super(locale);

  @override
  String get tabDiscover => 'Découvrir';

  @override
  String get tabHome => 'Accueil';

  @override
  String get tabMeet => 'Rencontrer';

  @override
  String get tabMessages => 'Messages';

  @override
  String get youAreDiscoverable => 'Vous êtes visible';

  @override
  String get youAreNotDiscoverable => 'Vous n\'êtes pas visible';

  @override
  String get discoverableSub =>
      'Les personnes à proximité peuvent vous voir — touchez pour les rencontrer';

  @override
  String get incognitoSub =>
      'Mode incognito activé — les autres ne vous voient pas';

  @override
  String get notDiscoverableSub =>
      'Touchez pour rencontrer des personnes à proximité';

  @override
  String get letsGo => 'C’est parti !';

  @override
  String get endSession => 'Terminer la session';

  @override
  String get discoverableForNext => 'Visible pendant les prochaines';

  @override
  String get setDistance => 'Définir la distance';

  @override
  String timeRemaining(String time) {
    return 'Temps restant : $time';
  }

  @override
  String get incognitoMode => 'Vous êtes en mode incognito';

  @override
  String get connect => 'Se connecter';

  @override
  String get requested => 'Demandé';

  @override
  String get connected => 'Connecté';

  @override
  String get message => 'Message';

  @override
  String get unblock => 'Débloquer';

  @override
  String get blockList => 'Liste de blocage';

  @override
  String get settingsLanguage => 'Langue';

  @override
  String get settingsTimeFormat => 'Format de l\'heure';

  @override
  String get settingsAccessibility => 'Accessibilité';

  @override
  String get settingsPrivacy => 'Confidentialité et sécurité';

  @override
  String get settingsDiscoverableTime => 'Durée de visibilité';

  @override
  String get settingsProximity => 'Distance de proximité';

  @override
  String get settingsMood => 'Anneau d\'humeur';

  @override
  String get settingsShare => 'Partager le profil';

  @override
  String get settingsVerification => 'Vérification d\'identité';

  @override
  String get logOut => 'Se déconnecter';

  @override
  String get getPro => 'Obtenir MetAfter Pro';

  @override
  String get seeProfile => 'Voir le profil';
}
