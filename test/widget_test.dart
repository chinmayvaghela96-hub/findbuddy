import 'package:flutter_test/flutter_test.dart';
import 'package:find_my_friend/main.dart';

void main() {
  testWidgets('App loads correctly', (WidgetTester tester) async {
    await tester.pumpWidget(const FindMyFriendApp());

    // Title is split as 'Find My\nFriend', so we check each part separately
    expect(find.textContaining('Find My'), findsOneWidget);
    expect(find.text('Host'), findsOneWidget);
    expect(find.text('Join'), findsOneWidget);
  });
}