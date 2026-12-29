import 'package:flutter/material.dart';

Future<String> showMfaCodeDialog(
  BuildContext context,
  String method,
  String promptPrefix,
  String promptSuffix,
  String methodLabel,
  String title,
  String header,
  String enterCode,
  String cancel,
  String verify,
) async {
  final controller = TextEditingController();
  final result = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(header, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text('$promptPrefix$methodLabel$promptSuffix'),
          const SizedBox(height: 14),
          TextField(
            controller: controller,
            autofillHints: const [AutofillHints.oneTimeCode],
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: enterCode),
            onSubmitted: (_) => Navigator.of(context).pop(controller.text),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: Text(cancel),
        ),
        FilledButton(
          onPressed: () {
            if (controller.text.trim().isEmpty) return;
            Navigator.of(context).pop(controller.text);
          },
          child: Text(verify),
        ),
      ],
    ),
  );
  controller.dispose();
  if (result == null) throw Exception('MFA cancelled');
  return result;
}
