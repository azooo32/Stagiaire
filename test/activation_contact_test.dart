import 'package:flutter_app/core/services/activation_contact.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the account in what the owner types', () {
    for (final s in [
      'Course_Dr',
      ' @Course_Dr ',
      't.me/Course_Dr',
      'https://t.me/Course_Dr',
      'https://telegram.me/Course_Dr/',
      'https://t.me/Course_Dr?text=hi',
    ]) {
      expect(telegramAccount(s), 'Course_Dr', reason: s);
    }
    expect(telegramAccount('+9647701234567'), '+9647701234567');
    expect(telegramAccount('https://t.me/+9647701234567'), '+9647701234567');
    for (final s in [
      null,
      '',
      'abc',
      'حساب',
      'two words',
      'https://t.me/+AbCdEfGh123', // a group invite, not an account
      'https://example.com/name',
    ]) {
      expect(telegramAccount(s), isNull, reason: '$s');
    }
  });

  test('course message: course, lecturer and the price of the button', () {
    final m = courseActivationMessage(
        course: 'Surgery', lecturer: 'د. أحمد', price: '20,000 د.ع');
    expect(
        m,
        'السلام عليكم\n'
        'أريد تفعيل كورس: Surgery\n'
        'المحاضر: د. أحمد\n'
        'سعر التفعيل: 20,000 د.ع');
    expect(courseActivationMessage(course: 'Surgery', lecturer: 'محاضر'),
        'السلام عليكم\nأريد تفعيل كورس: Surgery');
  });

  test('bundle message', () {
    expect(
        bundleActivationMessage(
            bundle: 'الخامسة', courses: ['A', 'B'], price: '80,000 د.ع'),
        'السلام عليكم\nأريد تفعيل حزمة: الخامسة\nالكورسات: A، B\n'
        'سعر التفعيل: 80,000 د.ع');
  });

  test('the email of the student is the last line', () {
    final m = courseActivationMessage(course: 'Surgery', price: '20,000 د.ع');
    expect(
        withStudentEmail(m, ' a.b+1@x.com '),
        'السلام عليكم\nأريد تفعيل كورس: Surgery\nسعر التفعيل: 20,000 د.ع\n'
        'إيميلي في التطبيق: a.b+1@x.com');
    expect(
        activationUri(message: withStudentEmail(m, 'a.b+1@x.com'))
            .queryParameters['text'],
        endsWith('a.b+1@x.com'));
    expect(withStudentEmail(m, null), m);
    expect(withStudentEmail(m, '  '), m);
  });

  test('the link carries the whole message to the right account', () {
    const message = 'السلام عليكم\nA & B + C? 100% #1';
    final own = activationUri(account: 'Course_Dr', message: message);
    expect(own.host, 't.me');
    expect(own.path, '/Course_Dr');
    expect(own.queryParameters, {'text': message});
    expect(own.toString(), isNot(contains('+')));
    expect(activationUri(message: message).path, '/$kActivationTelegram');
    expect(activationUri(account: 'x y', message: message).path,
        '/$kActivationTelegram');
  });
}
