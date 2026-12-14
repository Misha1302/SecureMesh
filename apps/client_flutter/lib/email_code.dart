import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'account_setup.dart';
import 'transport.dart';

const emailQueueBusy = (
  ru: 'Сервер занят. Подождите немного и запросите письмо ещё раз.',
  en: 'The server is busy. Wait a moment and request the email again.',
);

/// Only a definite refusal with a short retry hint may replay a mail request.
/// The same derived credential stays in memory for the active screen only.
Future<void> requestEmail(
  DeviceLoginRequest request,
  String route, {
  required Map<String, dynamic> data,
  required bool Function() active,
  String? notFoundCode,
}) async {
  for (var attempt = 0; ; attempt++) {
    if (!active()) throw ApiFailure(499, 'CANCELLED');
    try {
      await request(route, data: data, notFoundCode: notFoundCode);
      return;
    } on ApiFailure catch (failure) {
      final seconds = failure.retryAfterSeconds;
      if (failure.status != 429 ||
          seconds == null ||
          seconds < 1 ||
          seconds > 10 ||
          attempt >= 2) {
        rethrow;
      }
      // Spread clients released from the same bucket over a short interval.
      await Future<void>.delayed(
        Duration(seconds: seconds, milliseconds: Random().nextInt(400)),
      );
    }
  }
}

/// Local pacing only. A 202 response does not imply a token was issued.
/// Timer.tick includes missed periods while the app was in the background.
class EmailCooldown extends ValueNotifier<int> {
  EmailCooldown() : super(0);
  Timer? _timer;

  void start() {
    _timer?.cancel();
    const seconds = 5 * 60;
    value = seconds;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      value = (seconds - timer.tick).clamp(0, seconds);
      if (value == 0) timer.cancel();
    });
  }

  String get remaining =>
      '${value ~/ 60}:${(value % 60).toString().padLeft(2, '0')}';

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// Both email flows use the same 32-byte, lowercase hexadecimal token.
/// Never read the clipboard until the user explicitly requests a paste.
class EmailCodeField extends StatefulWidget {
  const EmailCodeField({
    super.key,
    required this.controller,
    required this.russian,
    required this.label,
    required this.enabled,
    this.onSubmit,
    this.onChanged,
  });

  final TextEditingController controller;
  final bool russian, enabled;
  final String label;
  final VoidCallback? onSubmit, onChanged;

  @override
  State<EmailCodeField> createState() => _EmailCodeFieldState();
}

class _EmailCodeFieldState extends State<EmailCodeField> {
  static final _format = RegExp(r'^[a-f0-9]{64}$');
  bool pasteFailed = false;
  String tr(String ru, String en) => widget.russian ? ru : en;
  String get hint => tr(
    'Вставьте все 64 символа кода из письма.',
    'Paste all 64 characters of the email code.',
  );

  Future<void> paste() async {
    final original = widget.controller.value;
    String? value;
    try {
      value = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    } on PlatformException {
      // The system can deny clipboard access.
    }
    if (!mounted || !widget.enabled || original != widget.controller.value) {
      return;
    }
    if (value == null || !_format.hasMatch(value)) {
      setState(() => pasteFailed = true);
      return;
    }
    widget.controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    changed();
  }

  void changed() {
    if (pasteFailed) setState(() => pasteFailed = false);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) => TextFormField(
    controller: widget.controller,
    enabled: widget.enabled,
    obscureText: true,
    autocorrect: false,
    enableSuggestions: false,
    autofillHints: const [AutofillHints.oneTimeCode],
    textInputAction: widget.onSubmit == null
        ? TextInputAction.next
        : TextInputAction.done,
    onFieldSubmitted: (_) => widget.onSubmit?.call(),
    onChanged: (_) => changed(),
    autovalidateMode: AutovalidateMode.onUserInteractionIfError,
    validator: (value) => _format.hasMatch(value?.trim() ?? '') ? null : hint,
    decoration: InputDecoration(
      labelText: widget.label,
      floatingLabelBehavior: FloatingLabelBehavior.always,
      helperText: pasteFailed
          ? tr(
              'Не удалось вставить код. Скопируйте 64 символа из письма и повторите.',
              'Could not paste the code. Copy all 64 characters and try again.',
            )
          : null,
      helperMaxLines: 5,
      errorMaxLines: 5,
      suffixIcon: IconButton(
        tooltip: tr('Вставить код', 'Paste code'),
        onPressed: widget.enabled ? paste : null,
        icon: const Icon(Icons.content_paste_outlined),
      ),
    ),
  );
}
