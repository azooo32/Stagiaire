import 'package:url_launcher/url_launcher.dart';

import 'supabase_service.dart';

/// The Telegram account that activates subscriptions. A course may have its
/// own (courses.activation_telegram, set by the owner).
const String kActivationTelegram = 'Subscribemoh';

/// The account in what the owner typed: "name", "@name", "t.me/name",
/// "https://t.me/name?..." or an international phone number ("+964...").
/// Null when it is not one (a group invite link, a short name...).
String? telegramAccount(String? input) {
  var s = (input ?? '').trim();
  s = s.replaceFirst(
      RegExp(r'^(https?://)?(www\.)?(t|telegram)\.me/', caseSensitive: false),
      '');
  s = s.split(RegExp(r'[/?#]')).first.trim();
  if (s.startsWith('@')) s = s.substring(1);
  final ok = RegExp(r'^([A-Za-z][A-Za-z0-9_]{3,31}|\+[0-9]{8,15})$');
  return ok.hasMatch(s) ? s : null;
}

/// Opens the chat with [message] already written: the student only presses
/// send. An empty or unusable [account] goes to [kActivationTelegram].
Uri activationUri({String? account, required String message}) =>
    // encodeComponent: a space must be %20 (Telegram shows "+" as a plus).
    Uri.parse('https://t.me/${telegramAccount(account) ?? kActivationTelegram}'
        '?text=${Uri.encodeComponent(message)}');

/// [price]: as the button shows it ("20,000 د.ع"), or null when it has none.
String courseActivationMessage({
  required String course,
  String lecturer = '',
  String? price,
}) =>
    _message('أريد تفعيل كورس: ${course.trim()}', [
      // 'محاضر' is what the database sends when the lecturer has no name.
      if (lecturer.trim().isNotEmpty && lecturer.trim() != 'محاضر')
        'المحاضر: ${lecturer.trim()}',
      if (price != null) 'سعر التفعيل: $price',
    ]);

String bundleActivationMessage({
  required String bundle,
  List<String> courses = const [],
  String? price,
}) =>
    _message('أريد تفعيل حزمة: ${bundle.trim()}', [
      if (courses.isNotEmpty) 'الكورسات: ${courses.join('، ')}',
      if (price != null) 'سعر التفعيل: $price',
    ]);

/// A question bank or a clinical subject: their buttons show no price.
String bankActivationMessage(String subject) =>
    _message('أريد تفعيل بنك أسئلة: ${subject.trim()}');

String clinicalActivationMessage(String subject) =>
    _message('أريد تفعيل المادة العملية: ${subject.trim()}');

String _message(String what, [List<String> more = const []]) =>
    ['السلام عليكم', what, ...more].join('\n');

/// [message] with the account to activate: the email the student signed in
/// with (no line when there is none).
String withStudentEmail(String message, String? email) {
  final e = (email ?? '').trim();
  return e.isEmpty ? message : '$message\nإيميلي في التطبيق: $e';
}

/// Opens Telegram with [message] and the signed-in student's email.
Future<void> openActivation({String? account, required String message}) async {
  final text =
      withStudentEmail(message, SupabaseService().currentUser?.email);
  try {
    await launchUrl(activationUri(account: account, message: text),
        mode: LaunchMode.externalApplication);
  } catch (e) {
    // ignore: avoid_print
    print('Could not launch Telegram: $e');
  }
}
