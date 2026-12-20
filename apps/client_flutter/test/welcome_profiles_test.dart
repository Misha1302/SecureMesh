import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/profile_files.dart';
import 'package:securemesh_client/welcome_screen.dart';

void main() {
  final alice = ProfileFileInfo(
    File('/tmp/alice.db'),
    DateTime(2026, 12, 18, 10, 30),
    4096,
  );
  final bob = ProfileFileInfo(
    File('/tmp/bob.db'),
    DateTime(2026, 12, 17, 9, 15),
    8192,
    origin: ProfileOrigin.downloads,
  );

  testWidgets('shows profile cards and routes every action', (tester) async {
    final opened = <ProfileFileInfo>[];
    var signIn = 0, create = 0, recover = 0, openSaved = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WelcomeScreen(
            profiles: [alice, bob],
            russian: true,
            onCreate: () => create++,
            onSignIn: () => signIn++,
            onOpenProfile: opened.add,
            onOpenSaved: () => openSaved++,
            onRecover: () => recover++,
          ),
        ),
      ),
    );
    expect(find.text('alice'), findsOneWidget);
    expect(find.text('bob'), findsOneWidget);
    expect(find.text('Войти'), findsNWidgets(2));
    expect(find.text('Открыть сохранённый профиль'), findsOneWidget);
    expect(find.textContaining('Загрузки'), findsOneWidget);
    await tester.tap(find.text('Войти').first);
    expect(opened, [alice]);
    await tester.ensureVisible(find.text('Открыть сохранённый профиль'));
    await tester.tap(find.text('Открыть сохранённый профиль'));
    expect(openSaved, 1);
    await tester.ensureVisible(find.text('Войти в другой аккаунт'));
    await tester.tap(find.text('Войти в другой аккаунт'));
    expect(signIn, 1);
    await tester.ensureVisible(find.text('Создать аккаунт'));
    await tester.tap(find.text('Создать аккаунт'));
    expect(create, 1);
    await tester.ensureVisible(find.text('Как вернуть доступ'));
    await tester.tap(find.text('Как вернуть доступ'));
    expect(recover, 1);
  });

  testWidgets('without profiles keeps classic actions', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WelcomeScreen(
            profiles: const [],
            russian: true,
            onCreate: () {},
            onSignIn: () {},
            onOpenProfile: (_) {},
            onOpenSaved: () {},
            onRecover: () {},
          ),
        ),
      ),
    );
    expect(find.text('Создать аккаунт'), findsOneWidget);
    expect(find.text('Войти на этом устройстве'), findsOneWidget);
    expect(find.text('Войти'), findsNothing);
    expect(find.text('Открыть сохранённый профиль'), findsNothing);
  });

  testWidgets('renders English labels', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WelcomeScreen(
            profiles: [alice],
            russian: false,
            onCreate: () {},
            onSignIn: () {},
            onOpenProfile: (_) {},
            onOpenSaved: () {},
            onRecover: () {},
          ),
        ),
      ),
    );
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.text('Open a saved profile'), findsOneWidget);
    expect(find.text('Sign in to another account'), findsOneWidget);
    expect(find.text('Create account'), findsOneWidget);
    expect(
      find.text('A saved profile is available on this device.'),
      findsOneWidget,
    );
  });

  testWidgets('fits compact width with large text scale', (tester) async {
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WelcomeScreen(
            profiles: [alice, bob],
            russian: true,
            onCreate: () {},
            onSignIn: () {},
            onOpenProfile: (_) {},
            onOpenSaved: () {},
            onRecover: () {},
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows only three cards and a note for many profiles', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final many = [
      for (var i = 0; i < 50; i++)
        ProfileFileInfo(
          File('/tmp/profile-$i.db'),
          DateTime(2026, 12, 18).subtract(Duration(minutes: i)),
          4096,
        ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WelcomeScreen(
            profiles: many,
            russian: true,
            onCreate: () {},
            onSignIn: () {},
            onOpenProfile: (_) {},
            onOpenSaved: () {},
            onRecover: () {},
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(Card), findsNWidgets(3));
    expect(find.text('profile-0'), findsOneWidget);
    expect(find.text('profile-1'), findsOneWidget);
    expect(find.text('profile-2'), findsOneWidget);
    expect(find.text('profile-3'), findsNothing);
    expect(
      find.text(
        'Показаны первые 3 из 50. Полный список — по кнопке «Открыть сохранённый профиль».',
      ),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Открыть сохранённый профиль'));
    expect(find.text('Открыть сохранённый профиль'), findsOneWidget);
  });
}
