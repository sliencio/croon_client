import 'package:croon_client/src/feedback_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only a public Tally response link can configure feedback', () {
    expect(parseFeedbackForm(''), isNull);
    expect(parseFeedbackForm('https://tally.so/forms/Example/edit'), isNull);
    expect(parseFeedbackForm('https://tally.so.example.net/r/Example'), isNull);
    expect(parseFeedbackForm('http://tally.so/r/Example'), isNull);
    expect(parseFeedbackForm('https://user@tally.so/r/Example'), isNull);
    final form = parseFeedbackForm(
      ' https://tally.so/r/Example?tracking=unexpected#fragment ',
    );
    expect(form.toString(), 'https://tally.so/r/Example');
  });

  test('feedback only pre-fills platform and available app version', () {
    final form = parseFeedbackForm('https://tally.so/r/Example')!;
    expect(
      feedbackLink(form, platform: 'macOS', version: '0.3.3').queryParameters,
      {'platform': 'macOS', 'app_version': '0.3.3'},
    );
    expect(feedbackLink(form, platform: 'web').queryParameters, {
      'platform': 'web',
    });
  });
}
