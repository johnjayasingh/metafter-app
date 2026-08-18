// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Japanese (`ja`).
class AppLocalizationsJa extends AppLocalizations {
  AppLocalizationsJa([String locale = 'ja']) : super(locale);

  @override
  String get tabDiscover => '発見';

  @override
  String get tabHome => 'ホーム';

  @override
  String get tabMeet => '出会う';

  @override
  String get tabMessages => 'メッセージ';

  @override
  String get youAreDiscoverable => 'あなたは見つけられます';

  @override
  String get youAreNotDiscoverable => 'あなたは見つけられません';

  @override
  String get discoverableSub => '近くの人があなたを見つけられます — タップして出会いましょう';

  @override
  String get incognitoSub => 'シークレットモード中 — 他の人には見えません';

  @override
  String get notDiscoverableSub => 'タップして近くの人とつながる';

  @override
  String get letsGo => 'はじめる！';

  @override
  String get endSession => 'セッション終了';

  @override
  String get discoverableForNext => '見つけられる時間';

  @override
  String get setDistance => '距離を設定';

  @override
  String timeRemaining(String time) {
    return '残り時間: $time';
  }

  @override
  String get incognitoMode => 'シークレットモード中です';

  @override
  String get connect => 'つながる';

  @override
  String get requested => '申請済み';

  @override
  String get connected => 'つながり済み';

  @override
  String get message => 'メッセージ';

  @override
  String get unblock => 'ブロック解除';

  @override
  String get blockList => 'ブロックリスト';

  @override
  String get settingsLanguage => '言語';

  @override
  String get settingsTimeFormat => '時刻表示';

  @override
  String get settingsAccessibility => 'アクセシビリティ';

  @override
  String get settingsPrivacy => 'プライバシーとセキュリティ';

  @override
  String get settingsDiscoverableTime => '公開時間';

  @override
  String get settingsProximity => '近接距離';

  @override
  String get settingsMood => 'ムードリング';

  @override
  String get settingsShare => 'プロフィールを共有';

  @override
  String get settingsVerification => '本人確認';

  @override
  String get logOut => 'ログアウト';

  @override
  String get getPro => 'MetAfter Proを入手';

  @override
  String get seeProfile => 'プロフィールを見る';
}
