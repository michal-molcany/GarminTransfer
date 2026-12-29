import 'package:flutter/material.dart';

class StatusChip extends StatelessWidget {
  const StatusChip({
    super.key,
    required this.connected,
    required this.connectedLabel,
    required this.notConnectedLabel,
  });
  final bool connected;
  final String connectedLabel;
  final String notConnectedLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = connected ? const Color(0xFF15803D) : scheme.outline;
    return Chip(
      avatar: Icon(
        connected ? Icons.check_circle : Icons.circle_outlined,
        size: 16,
        color: color,
      ),
      label: Text(
        connected ? connectedLabel : notConnectedLabel,
        style: TextStyle(color: color, fontSize: 12),
      ),
      backgroundColor: connected
          ? const Color(0xFFDCFCE7)
          : const Color(0xFFF1F5F9),
      side: BorderSide.none,
      visualDensity: VisualDensity.compact,
    );
  }
}
