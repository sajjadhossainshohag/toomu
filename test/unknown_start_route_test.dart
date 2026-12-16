// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/routes/app_pages.dart';

void main() {
  testWidgets('opening a video from a file manager starts on the home page instead of crashing', (tester) async {
    // "Open with Toomu" on a Xiaomi file manager: Flutter made the content:// link's path the first route,
    // which matches no page ("Null check operator used on a null value" in GetX's PageRedirect.page).
    tester.platformDispatcher.defaultRouteNameTestValue = '/document/video:1000038';
    addTearDown(tester.platformDispatcher.clearDefaultRouteNameTestValue);
    addTearDown(Get.reset);
    await tester.pumpWidget(GetMaterialApp(
      initialRoute: AppPages.initial,
      getPages: [GetPage(name: AppPages.initial, page: () => const Text('home'))],
      unknownRoute: AppPages.unknownRoute.copy(page: () => const Text('home')),
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('home'), findsOneWidget);
    expect(AppPages.unknownRoute.name, AppPages.initial);
  });
}
