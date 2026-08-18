// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Spanish Castilian (`es`).
class AppLocalizationsEs extends AppLocalizations {
  AppLocalizationsEs([String locale = 'es']) : super(locale);

  @override
  String get tabDiscover => 'Descubrir';

  @override
  String get tabHome => 'Inicio';

  @override
  String get tabMeet => 'Conocer';

  @override
  String get tabMessages => 'Mensajes';

  @override
  String get youAreDiscoverable => 'Eres visible';

  @override
  String get youAreNotDiscoverable => 'No eres visible';

  @override
  String get discoverableSub =>
      'La gente cercana puede verte — toca para conocerla';

  @override
  String get incognitoSub => 'Modo incógnito activado — otros no pueden verte';

  @override
  String get notDiscoverableSub => 'Toca para conectar con gente cercana';

  @override
  String get letsGo => '¡Vamos!';

  @override
  String get endSession => 'Terminar sesión';

  @override
  String get discoverableForNext => 'Visible durante las próximas';

  @override
  String get setDistance => 'Definir distancia';

  @override
  String timeRemaining(String time) {
    return 'Tiempo restante: $time';
  }

  @override
  String get incognitoMode => 'Estás en modo incógnito';

  @override
  String get connect => 'Conectar';

  @override
  String get requested => 'Solicitado';

  @override
  String get connected => 'Conectado';

  @override
  String get message => 'Mensaje';

  @override
  String get unblock => 'Desbloquear';

  @override
  String get blockList => 'Lista de bloqueados';

  @override
  String get settingsLanguage => 'Idioma';

  @override
  String get settingsTimeFormat => 'Formato de hora';

  @override
  String get settingsAccessibility => 'Accesibilidad';

  @override
  String get settingsPrivacy => 'Privacidad y seguridad';

  @override
  String get settingsDiscoverableTime => 'Tiempo visible';

  @override
  String get settingsProximity => 'Distancia de proximidad';

  @override
  String get settingsMood => 'Anillo de ánimo';

  @override
  String get settingsShare => 'Compartir perfil';

  @override
  String get settingsVerification => 'Verificación de identidad';

  @override
  String get logOut => 'Cerrar sesión';

  @override
  String get getPro => 'Obtener MetAfter Pro';

  @override
  String get seeProfile => 'Ver perfil';
}
