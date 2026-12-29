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
    return Scaffold(
      appBar: AppBar(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        elevation: 0,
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
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: Row(
              children: [
                SegmentedButton<int>(
                  segments: [
                    ButtonSegment(
                      value: 0,
                      icon: const Icon(
                        Icons.manage_accounts_outlined,
                        size: 18,
                      ),
                      label: Text(s.strings.get('ScreenAccounts')),
                    ),
                    ButtonSegment(
                      value: 1,
                      icon: const Icon(Icons.fitness_center_outlined, size: 18),
                      label: Text(s.strings.get('ScreenWorkspace')),
                    ),
                  ],
                  selected: {_screen},
                  onSelectionChanged: (v) => setState(() => _screen = v.first),
                  showSelectedIcon: false,
                ),
                const Spacer(),
                DropdownButton<String>(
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
                ),
              ],
            ),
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
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: LogPanel(state: s),
          ),
        ],
      ),
    );
  }
}
