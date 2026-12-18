import 'package:test/test.dart';
import 'package:youtube_explode_dart/src/reverse_engineering/pages/channel_page.dart';

void main() {
  test('parses the channel header subscriber text and label forms', () {
    expect(parseSubscriberCount('5.22M subscribers'), 5220000);
    expect(parseSubscriberCount('5.22 million subscribers'), 5220000);
    expect(parseSubscriberCount('15.8K subscribers'), 15800);
    expect(parseSubscriberCount('88.4 thousand subscribers'), 88400);
    expect(parseSubscriberCount('1.2 billion subscribers'), 1200000000);
    expect(parseSubscriberCount('1,234 subscribers'), 1234);
    expect(parseSubscriberCount('123 subscribers'), 123);
    expect(parseSubscriberCount('no subscribers'), isNull);
  });
}
