import 'package:flutter_test/flutter_test.dart';

import 'package:qmanja_rider/app.dart';

void main() {
  testWidgets('App launches successfully', (WidgetTester tester) async {
    await tester.pumpWidget(const QmanjaRiderApp());

    // Verify the home screen renders with the app title
    expect(find.text('Qmanja Rider'), findsOneWidget);
  });
}
