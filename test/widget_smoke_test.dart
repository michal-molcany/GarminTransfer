import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garmin_transfer/main.dart';
import 'package:garmin_transfer/models/training_item.dart';
import 'package:garmin_transfer/services/credential_store.dart';
import 'package:garmin_transfer/state/app_state.dart';
import 'package:garmin_transfer/theme.dart';

void main() {
  testWidgets(
    'accounts screen -> continue with files -> workspace renders without overflow',
    (tester) async {
      // Use a real font (Arial) instead of the square test font for realistic metrics.
      final fontFile = File('/System/Library/Fonts/Supplemental/Arial.ttf');
      if (fontFile.existsSync()) {
        await tester.runAsync(() async {
          final loader = FontLoader('Roboto')
            ..addFont(
              Future.value(ByteData.sublistView(fontFile.readAsBytesSync())),
            );
          await loader.load();
        });
      }
      tester.view.physicalSize = const Size(1280, 880);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final state = AppState(CredentialStore(const FlutterSecureStorage()));
      final itemA = TrainingItem(
        id: '1',
        kind: TrainingKind.activity,
        name: 'ROUVY - Cool Down - Obergesteln to Fiesch',
        type: 'virtual_ride',
        durationSeconds: 71,
        distanceMeters: 450,
        source: ItemSource.disk,
        localPath: '/tmp/morning-run.fit',
      );
      final itemB = TrainingItem(
        id: '2',
        kind: TrainingKind.activity,
        name: 'ROUVY - Obergesteln to Fiesch | Switzerland',
        type: 'virtual_ride',
        durationSeconds: 1953,
        distanceMeters: 20000,
        source: ItemSource.disk,
        localPath: '/tmp/evening-ride.fit',
      );
      state.items.addAll([itemA, itemB]);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: AppShell(state: state),
        ),
      );
      await tester.pump();

      expect(find.text('Sender (source account)'), findsOneWidget);
      expect(find.text('Receiver (destination account)'), findsOneWidget);
      // Version is shown next to the app name.
      expect(find.textContaining(RegExp(r'^v\d+\.\d+\.\d+$')), findsOneWidget);

      // Regression: tapping the "Connect login" segment must switch the
      // donor form from Personal API key to email/password fields.
      await tester.tap(find.text('Connect login'));
      await tester.pump();
      // Labels are plain "Email"/"Password" (no "Connect" prefix).
      expect(find.widgetWithText(TextField, 'Email'), findsWidgets);
      expect(find.widgetWithText(TextField, 'Password'), findsWidgets);
      expect(tester.takeException(), isNull);

      // Regression: Tab from donor Email must go to donor Password
      // (widget order), not to the receiver Email on the same row
      // (screen-position order).
      await tester.tap(find.widgetWithText(TextField, 'Email').first);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final passwordElement = tester.element(
        find.widgetWithText(TextField, 'Password').first,
      );
      expect(Focus.of(passwordElement).hasFocus, isTrue);

      await tester.tap(find.text('Continue with local files only'));
      await tester.pump();

      expect(find.text('Activities & Merge'), findsWidgets);
      expect(find.textContaining('ROUVY - Cool Down'), findsOneWidget);

      // Regression: selecting a merge pair must not overflow the chip column
      // into the activity name (full "Primary"/"HR donor" labels did).
      state.setPairPrimary(itemA);
      state.setPairDonor(itemB);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Heart-rate merge pair'), findsWidgets);
      expect(tester.takeException(), isNull);
      // Flush the pending relayout scheduled by the late font load.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
    },
  );

  testWidgets('workspace table header fits in en/cs/sk without wrapping', (
    tester,
  ) async {
    final fontFile = File('/System/Library/Fonts/Supplemental/Arial.ttf');
    if (fontFile.existsSync()) {
      await tester.runAsync(() async {
        final loader = FontLoader('Roboto')
          ..addFont(
            Future.value(ByteData.sublistView(fontFile.readAsBytesSync())),
          );
        await loader.load();
      });
    }
    tester.view.physicalSize = const Size(1280, 880);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const pairLabels = {'en': 'Pair', 'cs': 'Dvojice', 'sk': 'Dvojica'};
    const continueLabels = {
      'en': 'Continue with local files only',
      'cs': 'Pokračovat pouze s místními soubory',
      'sk': 'Pokračovať iba s miestnymi súbormi',
    };
    for (final entry in pairLabels.entries) {
      final state = AppState(CredentialStore(const FlutterSecureStorage()));
      state.strings.language = entry.key;
      final item = TrainingItem(
        id: '1',
        kind: TrainingKind.activity,
        name: 'ROUVY - Cool Down - Obergesteln to Fiesch | Switzerland',
        type: 'virtual_ride',
        durationSeconds: 71,
        distanceMeters: 450,
        source: ItemSource.disk,
        localPath: '/tmp/morning-run.fit',
      );
      final item2 = TrainingItem(
        id: '2',
        kind: TrainingKind.activity,
        name: 'ROUVY - Obergesteln to Fiesch | Switzerland',
        type: 'virtual_ride',
        durationSeconds: 1953,
        distanceMeters: 20000,
        source: ItemSource.disk,
        localPath: '/tmp/evening-ride.fit',
      );
      state.items.addAll([item, item2]);
      state.setPairPrimary(item);
      state.setPairDonor(item2);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          // Fresh shell state per language (otherwise the Accounts/Workspace
          // screen index persists between pumpWidget calls).
          home: AppShell(key: ValueKey(entry.key), state: state),
        ),
      );
      await tester.pump();

      await tester.tap(find.text(continueLabels[entry.key]!));
      await tester.pump();

      expect(
        find.text(entry.value),
        findsWidgets,
        reason: 'short pair header label must be present in ${entry.key}',
      );
      expect(
        tester.takeException(),
        isNull,
        reason: 'header/rows must not overflow or wrap in ${entry.key}',
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  });
}
