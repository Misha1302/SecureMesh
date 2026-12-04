import 'package:material_ui/material_ui.dart';

import 'identity_comparison.dart';

/// Controls the existing account-wide delivery barrier and the nearby-device hold.
class ChatDeliveryPolicy extends StatefulWidget {
  const ChatDeliveryPolicy({
    super.key,
    required this.tr,
    required this.local,
    required this.remote,
  });

  final IdentityTranslation tr;
  final Future<Map> Function(String action, bool? paused, String? ticket) local;
  final Future<dynamic> Function(String method) remote;

  @override
  State<ChatDeliveryPolicy> createState() => _ChatDeliveryPolicyState();
}

class _ChatDeliveryPolicyState extends State<ChatDeliveryPolicy> {
  bool busy = false;
  bool? localHold, byYou, serverPaused;
  String? error;

  @override
  void initState() {
    super.initState();
    run('GET');
  }

  Future<void> run(String method) async {
    if (!mounted || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final local = await widget.local(
        method == 'PUT' ? 'pause' : 'begin',
        null,
        null,
      );
      if (!mounted) return;
      localHold = local['localHold'] as bool;
      final response = await widget.remote(method);
      if (response is! Map ||
          response['blockedByYou'] is! bool ||
          response['paused'] is! bool ||
          response['blockedByYou'] == true && response['paused'] != true ||
          method == 'DELETE' && response['blockedByYou'] != false ||
          method == 'PUT' && response['blockedByYou'] != true) {
        throw const FormatException();
      }
      if (!mounted) return;
      final saved = await widget.local(
        method == 'DELETE' ? 'resume' : 'observe',
        response['paused'] as bool,
        local['ticket'] as String,
      );
      localHold = saved['localHold'] as bool;
      byYou = response['blockedByYou'] as bool;
      serverPaused = response['paused'] as bool;
    } catch (_) {
      if (!mounted) return;
      byYou = null;
      serverPaused = null;
      error = widget.tr(
        'Не удалось проверить состояние на сервере. Проверьте подключение и повторите.',
        'Could not confirm the server setting. Check your connection and retry.',
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    final resume = localHold == true || byYou == true;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(tr('Доставка сообщений', 'Message delivery')),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr(
                'Сервер приостанавливает приём новых сообщений с обеих сторон. Уже принятые сообщения могут прийти. История и очередь сохраняются.',
                'The server pauses new messages in both directions. Already accepted messages may still arrive. Your history and queue are preserved.',
              ),
            ),
            if (localHold == true)
              Text(
                tr(
                  'На этом устройстве передача поблизости приостановлена.',
                  'Nearby delivery is paused on this device.',
                ),
              ),
            if (serverPaused != null)
              Text(
                serverPaused!
                    ? tr(
                        'Доставка через сервер приостановлена.',
                        'Server delivery is paused.',
                      )
                    : tr(
                        'Доставка через сервер разрешена.',
                        'Server delivery is allowed.',
                      ),
              ),
            if (error != null) Text(error!),
            if (busy) const LinearProgressIndicator(),
          ],
        ),
        actions: [
          if (!busy && error != null)
            TextButton(
              onPressed: () => run('GET'),
              child: Text(tr('Проверить снова', 'Check again')),
            ),
          if (!busy && localHold == true && byYou != true)
            TextButton(
              onPressed: () => run('PUT'),
              child: Text(
                tr('Повторить паузу на сервере', 'Retry server pause'),
              ),
            ),
          if (localHold != null)
            TextButton(
              onPressed: busy ? null : () => run(resume ? 'DELETE' : 'PUT'),
              child: Text(
                resume
                    ? tr('Снять мою паузу', 'Remove my pause')
                    : tr('Приостановить', 'Pause delivery'),
              ),
            ),
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: Text(tr('Закрыть', 'Close')),
          ),
        ],
      ),
    );
  }
}
