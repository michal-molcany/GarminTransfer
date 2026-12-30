import 'package:flutter/material.dart';

import '../state/app_state.dart';
import '../widgets/status_chip.dart';

typedef GoToWorkspace = void Function();

class AccountsScreen extends StatefulWidget {
  const AccountsScreen({
    super.key,
    required this.state,
    required this.onContinue,
  });
  final AppState state;
  final GoToWorkspace onContinue;

  @override
  State<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends State<AccountsScreen> {
  late final TextEditingController _donorApiKey = TextEditingController(
    text: widget.state.donorApiKey,
  );
  late final TextEditingController _donorEmail = TextEditingController(
    text: widget.state.donorEmail,
  );
  late final TextEditingController _donorPassword = TextEditingController(
    text: widget.state.donorPassword,
  );
  late final TextEditingController _receiverEmail = TextEditingController(
    text: widget.state.receiverEmail,
  );
  late final TextEditingController _receiverPassword = TextEditingController(
    text: widget.state.receiverPassword,
  );

  AppState get s => widget.state;

  @override
  void dispose() {
    for (final c in [
      _donorApiKey,
      _donorEmail,
      _donorPassword,
      _receiverEmail,
      _receiverPassword,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, String>? _lastSynced;

  void _syncControllers() {
    // Keep text fields and state in sync without fighting the user/OS:
    // - if the state changed externally (swap, logout), push it to the field;
    // - otherwise adopt the field's current text (typing or AutoFill from
    //   the Passwords app may not go through onChanged) into the state.
    _lastSynced ??= {
      'apiKey': s.donorApiKey,
      'donorEmail': s.donorEmail,
      'donorPassword': s.donorPassword,
      'receiverEmail': s.receiverEmail,
      'receiverPassword': s.receiverPassword,
    };
    void sync(
      TextEditingController c,
      String key,
      String stateValue,
      void Function(String) setStateValue,
    ) {
      if (_lastSynced![key] != stateValue) {
        if (c.text != stateValue) c.text = stateValue;
        _lastSynced![key] = stateValue;
      } else if (c.text != stateValue) {
        setStateValue(c.text);
        _lastSynced![key] = c.text;
      }
    }

    sync(_donorApiKey, 'apiKey', s.donorApiKey, (v) => s.donorApiKey = v);
    sync(_donorEmail, 'donorEmail', s.donorEmail, (v) => s.donorEmail = v);
    sync(
      _donorPassword,
      'donorPassword',
      s.donorPassword,
      (v) => s.donorPassword = v,
    );
    sync(
      _receiverEmail,
      'receiverEmail',
      s.receiverEmail,
      (v) => s.receiverEmail = v,
    );
    sync(
      _receiverPassword,
      'receiverPassword',
      s.receiverPassword,
      (v) => s.receiverPassword = v,
    );
  }

  @override
  Widget build(BuildContext context) {
    _syncControllers();
    final scheme = Theme.of(context).colorScheme;
    // AutofillGroup + username/password hints let macOS offer credentials
    // from the Passwords app (and the OS on other platforms) in the
    // Connect login fields below.
    return AutofillGroup(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          // Phones: subtitle below the icon/swap row at full width — beside
          // the Swap button it was squeezed into a narrow wrapping column.
          if (MediaQuery.sizeOf(context).width < 640) ...[
            Row(
              children: [
                Icon(Icons.sync_alt, color: scheme.primary, size: 28),
                const Spacer(),
                OutlinedButton.icon(
                  onPressed: s.busy ? null : () => s.swapAccounts(),
                  icon: const Icon(Icons.swap_horiz, size: 18),
                  label: Text(s.strings.get('SwapAccounts')),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              s.strings.get('AppSubtitle'),
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14),
            ),
          ] else
            Row(
              children: [
                Icon(Icons.sync_alt, color: scheme.primary, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.strings.get('AppSubtitle'),
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: s.busy ? null : () => s.swapAccounts(),
                  icon: const Icon(Icons.swap_horiz, size: 18),
                  label: Text(s.strings.get('SwapAccounts')),
                ),
              ],
            ),
          const SizedBox(height: 18),
          // Widget-order traversal: Tab moves donor email -> donor password
          // -> connect button -> receiver email -> ... The default
          // reading-order policy sorts by on-screen position, which
          // interleaved the two side-by-side cards row by row.
          FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final donorCard = _accountCard(
                  title: s.strings.get('SenderGroup'),
                  icon: Icons.upload_outlined,
                  child: _donorBody(),
                );
                final receiverCard = _accountCard(
                  title: s.strings.get('ReceiverGroup'),
                  icon: Icons.download_outlined,
                  child: _receiverBody(),
                );
                if (constraints.maxWidth < 860) {
                  return Column(
                    children: [
                      donorCard,
                      const SizedBox(height: 16),
                      receiverCard,
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: donorCard),
                    const SizedBox(width: 16),
                    Expanded(child: receiverCard),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        value: s.saveCredentials,
                        onChanged: s.busy
                            ? null
                            : (v) => s.updateField(
                                () => s.saveCredentials = v ?? true,
                              ),
                      ),
                      Text(s.strings.get('SaveCredentials')),
                    ],
                  ),
                  OutlinedButton(
                    onPressed: s.busy ? null : () => s.saveSettingsManually(),
                    child: Text(s.strings.get('SaveSettings')),
                  ),
                  OutlinedButton.icon(
                    onPressed: s.busy ? null : widget.onContinue,
                    icon: const Icon(Icons.folder_open_outlined, size: 18),
                    label: Text(s.strings.get('ContinueWithFiles')),
                  ),
                  FilledButton.icon(
                    onPressed: s.isDonorConnected && !s.busy
                        ? widget.onContinue
                        : null,
                    icon: const Icon(Icons.arrow_forward, size: 18),
                    label: Text(s.strings.get('ContinueButton')),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _accountCard({
    required String title,
    required IconData icon,
    required Widget child,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: scheme.onPrimaryContainer, size: 20),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            child,
          ],
        ),
      ),
    );
  }

  Widget _donorBody() {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!s.isDonorConnected) ...[
          SegmentedButton<bool>(
            // Single-line labels + no checkmark: prevents mid-word wrapping
            // of the longer CS/SK labels in narrow phone segments.
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: true,
                label: Text(
                  s.strings.get('PersonalKeyShort'),
                  style: const TextStyle(fontSize: 12),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              ButtonSegment(
                value: false,
                label: Text(
                  s.strings.get('ConnectLoginShort'),
                  style: const TextStyle(fontSize: 12),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            selected: {s.usePersonalKey},
            onSelectionChanged: (v) =>
                s.updateField(() => s.usePersonalKey = v.first),
          ),
          const SizedBox(height: 14),
          if (s.usePersonalKey)
            TextField(
              controller: _donorApiKey,
              obscureText: true,
              decoration: InputDecoration(
                labelText: s.strings.get('PersonalApiKey'),
                hintText: 'GCDC_…',
              ),
              onChanged: (v) =>
                  s.updateField(() => s.donorApiKey = v, autosave: false),
            )
          else ...[
            TextField(
              controller: _donorEmail,
              autofillHints: const [
                AutofillHints.email,
                AutofillHints.username,
              ],
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: s.strings.get('ConnectEmail'),
              ),
              onChanged: (v) =>
                  s.updateField(() => s.donorEmail = v, autosave: false),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _donorPassword,
              autofillHints: const [AutofillHints.password],
              textInputAction: TextInputAction.done,
              obscureText: true,
              decoration: InputDecoration(
                labelText: s.strings.get('ConnectPassword'),
              ),
              onChanged: (v) =>
                  s.updateField(() => s.donorPassword = v, autosave: false),
              onSubmitted: (_) => s.connectDonor(),
            ),
          ],
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: s.busy ? null : () => s.connectDonor(),
            icon: const Icon(Icons.link, size: 18),
            label: Text(s.strings.get('ConnectSender')),
          ),
        ] else ...[
          Row(
            children: [
              StatusChip(
                connected: true,
                connectedLabel: s.strings.get('Connected'),
                notConnectedLabel: s.strings.get('NotConnected'),
              ),
              const SizedBox(width: 8),
              if (s.donorUserName != null && s.donorUserName!.isNotEmpty)
                Flexible(
                  child: Text(
                    '${s.strings.get('LoggedInAs')}${s.donorUserName}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: s.busy ? null : () => s.logoutDonor(),
            icon: const Icon(Icons.logout, size: 18),
            label: Text(s.strings.get('LogoutSender')),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            if (!s.isDonorConnected)
              StatusChip(
                connected: false,
                connectedLabel: s.strings.get('Connected'),
                notConnectedLabel: s.strings.get('NotConnected'),
              ),
            const Spacer(),
            Flexible(
              child: Text(
                s.usePersonalKey
                    ? s.strings.get('PersonalKeyShort')
                    : s.strings.get('ConnectLoginShort'),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
              ),
            ),
          ],
        ),
        if (!s.isDonorConnected) ...[
          const SizedBox(height: 8),
          Text(
            s.strings.get('DonorHint'),
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
          ),
        ],
      ],
    );
  }

  Widget _receiverBody() {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          s.strings.get('ReceiverHint'),
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
        ),
        const SizedBox(height: 12),
        if (!s.isReceiverConnected) ...[
          TextField(
            controller: _receiverEmail,
            autofillHints: const [AutofillHints.email, AutofillHints.username],
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: s.strings.get('ConnectEmail'),
            ),
            onChanged: (v) =>
                s.updateField(() => s.receiverEmail = v, autosave: false),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _receiverPassword,
            autofillHints: const [AutofillHints.password],
            textInputAction: TextInputAction.done,
            obscureText: true,
            decoration: InputDecoration(
              labelText: s.strings.get('ConnectPassword'),
            ),
            onChanged: (v) =>
                s.updateField(() => s.receiverPassword = v, autosave: false),
            onSubmitted: (_) => s.connectReceiver(),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: s.busy ? null : () => s.connectReceiver(),
            icon: const Icon(Icons.link, size: 18),
            label: Text(s.strings.get('ConnectReceiver')),
          ),
        ] else ...[
          Row(
            children: [
              StatusChip(
                connected: true,
                connectedLabel: s.strings.get('Connected'),
                notConnectedLabel: s.strings.get('NotConnected'),
              ),
              const SizedBox(width: 8),
              if (s.receiverUserName != null && s.receiverUserName!.isNotEmpty)
                Flexible(
                  child: Text(
                    '${s.strings.get('LoggedInAs')}${s.receiverUserName}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: s.busy ? null : () => s.logoutReceiver(),
            icon: const Icon(Icons.logout, size: 18),
            label: Text(s.strings.get('LogoutReceiver')),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            if (!s.isReceiverConnected)
              StatusChip(
                connected: false,
                connectedLabel: s.strings.get('Connected'),
                notConnectedLabel: s.strings.get('NotConnected'),
              ),
            const Spacer(),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          s.strings.get('UploadNote'),
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
        ),
      ],
    );
  }
}
