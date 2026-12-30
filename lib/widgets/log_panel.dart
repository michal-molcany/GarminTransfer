import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/app_state.dart';

/// Log panel with a fixed default height ([height], lowered by the caller on
/// phones) that the user can resize: drag the handle at the top edge, or use
/// the expand/collapse button in the header to jump to the maximum height
/// (45% of the screen) or back to the default.
class LogPanel extends StatefulWidget {
  const LogPanel({super.key, required this.state, this.height = 132});
  final AppState state;
  final double height;

  @override
  State<LogPanel> createState() => _LogPanelState();
}

class _LogPanelState extends State<LogPanel> {
  double? _customHeight;
  bool _dragging = false;

  // Handle (18dp) + header row (~52dp) need at least this much room.
  static const _minHeight = 76.0;

  AppState get state => widget.state;

  double _maxHeight(BuildContext context) =>
      MediaQuery.sizeOf(context).height * 0.45;

  double _height(BuildContext context) =>
      (_customHeight ?? widget.height).clamp(_minHeight, _maxHeight(context));

  void _toggleExpanded(BuildContext context) {
    final maxH = _maxHeight(context);
    final current = _height(context);
    setState(() {
      _customHeight = current >= maxH - 4 ? widget.height : maxH;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = state.log.join('\n');
    final maxH = _maxHeight(context);
    final height = _height(context);
    final expanded = height >= maxH - 4;
    return AnimatedContainer(
      duration: Duration(milliseconds: _dragging ? 0 : 180),
      curve: Curves.easeOut,
      height: height,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Drag handle: drag up/down to resize the panel.
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: (_) => setState(() => _dragging = true),
            onVerticalDragEnd: (_) => setState(() => _dragging = false),
            onVerticalDragUpdate: (details) {
              setState(() {
                _customHeight = (_height(context) - details.primaryDelta!)
                    .clamp(_minHeight, maxH);
              });
            },
            child: SizedBox(
              height: 18,
              child: Center(
                child: Container(
                  width: 44,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 8, 4),
            child: Row(
              children: [
                Icon(
                  Icons.receipt_long_outlined,
                  size: 18,
                  color: scheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  state.strings.get('LogGroup'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: state.strings.get(
                    expanded ? 'CollapseLog' : 'ExpandLog',
                  ),
                  icon: Icon(
                    expanded ? Icons.expand_more : Icons.expand_less,
                    size: 18,
                  ),
                  onPressed: () => _toggleExpanded(context),
                ),
                IconButton(
                  tooltip: state.strings.get('CopyLog'),
                  icon: const Icon(Icons.copy, size: 18),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: text));
                    state.addLog(state.strings.get('LogCopied'));
                  },
                ),
                IconButton(
                  tooltip: state.strings.get('ClearLog'),
                  icon: const Icon(Icons.clear_all, size: 18),
                  onPressed: state.clearLog,
                ),
              ],
            ),
          ),
          Expanded(
            child: SelectionArea(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
                children: [
                  for (final line in state.log)
                    Text(
                      line,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        color:
                            line.contains('ERROR') || line.contains('WARNING')
                            ? scheme.error
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
