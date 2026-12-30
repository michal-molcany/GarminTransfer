import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'l10n/app_strings.dart';
import 'screens/accounts_screen.dart';
import 'screens/mfa_dialog.dart';
import 'screens/workspace_screen.dart';
import 'services/credential_store.dart';
import 'services/fit_donor_cache.dart';
import 'state/app_state.dart';
import 'theme.dart';
import 'version.dart';
import 'widgets/log_panel.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FitDonorCache? cache;
  try {
    cache = await FitDonorCache.create();
  } catch (_) {
    cache = null;
  }
  final store = CredentialStore(const FlutterSecureStorage());
  final state = AppState(store, donorCache: cache);
  await state.init();
  runApp(GarminTransferApp(state: state));
}

class GarminTransferApp extends StatelessWidget {
  const GarminTransferApp({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => MaterialApp(
        title: state.strings.get('AppTitle'),
        theme: buildAppTheme(),
        debugShowCheckedModeBanner: false,
        home: AppShell(state: state),
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.state});
  final AppState state;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _screen = 0; // 0 accounts, 1 workspace

  AppState get s => widget.state;

  Future<String> _mfaPrompt(String method) async {
    final ctx = context;
    // Method comes from Garmin ('email', 'sms', ...); show the localized label when known.
    final methodLabel = method.toLowerCase() == 'email'
        ? s.strings.get('EmailMethod')
        : method;
    return showMfaCodeDialog(
      ctx,
      method,
      s.strings.get('MfaPromptPrefix'),
      s.strings.get('MfaPromptSuffix'),
      methodLabel,
      s.strings.get('MfaTitle'),
      s.strings.get('MfaHeader'),
      s.strings.get('MfaEnterCode'),
      s.strings.get('Cancel'),
      s.strings.get('Verify'),
    );
  }

  @override
  Widget build(BuildContext context) {
    s.mfaPrompt = _mfaPrompt;
    final scheme = Theme.of(context).colorScheme;
    final phoneWidth = MediaQuery.sizeOf(context).width < 640;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        // Phones: the language selector lives here as a compact globe menu
        // instead of taking a row of the limited vertical space; desktop
        // keeps the labelled dropdown next to the screen switcher.
        actions: phoneWidth
            ? [
                PopupMenuButton<String>(
                  icon: const Icon(Icons.language),
                  enabled: !s.busy,
                  onSelected: (code) => s.setLanguage(code),
                  itemBuilder: (context) => AppStrings.languages
                      .map(
                        (code) => PopupMenuItem<String>(
                          value: code,
                          child: Row(
                            children: [
                              SizedBox(
                                width: 32,
                                child: code == s.language
                                    ? const Icon(Icons.check, size: 18)
                                    : null,
                              ),
                              Text(AppStrings.languageNames[code] ?? code),
                            ],
                          ),
                        ),
                      )
                      .toList(),
                ),
              ]
            : null,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius: BorderRadius.circular(9),
              ),
              child: const Icon(
                Icons.directions_run,
                color: Colors.white,
                size: 20,
              ),
            ),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                s.strings.get('AppTitle'),
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 17,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              'v$kAppVersion',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final segmented = SegmentedButton<int>(
                  segments: [
                    ButtonSegment(
                      value: 0,
                      icon: const Icon(
                        Icons.manage_accounts_outlined,
                        size: 18,
                      ),
                      label: Text(
                        s.strings.get('ScreenAccounts'),
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    ButtonSegment(
                      value: 1,
                      icon: const Icon(Icons.fitness_center_outlined, size: 18),
                      label: Text(
                        s.strings.get('ScreenWorkspace'),
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  selected: {_screen},
                  onSelectionChanged: (v) => setState(() => _screen = v.first),
                  showSelectedIcon: false,
                );
                final languageDropdown = DropdownButton<String>(
                  value: s.language,
                  underline: const SizedBox.shrink(),
                  items: AppStrings.languages
                      .map(
                        (code) => DropdownMenuItem(
                          value: code,
                          child: Text(AppStrings.languageNames[code] ?? code),
                        ),
                      )
                      .toList(),
                  onChanged: s.busy
                      ? null
                      : (v) {
                          if (v != null) s.setLanguage(v);
                        },
                );
                // Phones (iPhone 16 / Pixel 6a ≈ 393-412dp wide): just the
                // screen switcher — language is in the AppBar globe menu.
                if (constraints.maxWidth < 640) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                    child: segmented,
                  );
                }
                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  child: Row(
                    children: [segmented, const Spacer(), languageDropdown],
                  ),
                );
              },
            ),
            Expanded(
              child: _screen == 0
                  ? AccountsScreen(
                      state: s,
                      onContinue: () => setState(() => _screen = 1),
                    )
                  : WorkspaceScreen(
                      state: s,
                      onBack: () => setState(() => _screen = 0),
                    ),
            ),
            // Phones: a shorter log so the workspace list keeps the space.
            Builder(
              builder: (context) {
                final phone = MediaQuery.sizeOf(context).width < 640;
                return Padding(
                  padding: EdgeInsets.fromLTRB(
                    phone ? 12 : 20,
                    8,
                    phone ? 12 : 20,
                    16,
                  ),
                  child: LogPanel(state: s, height: phone ? 92 : 132),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
