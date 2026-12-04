import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Reports hardware declared by Android. Transfer readiness requires a
/// separate end-to-end check with a trusted peer.
class NearbySupport extends StatelessWidget {
  const NearbySupport({super.key, required this.russian});

  final bool russian;
  static const _platform = MethodChannel('securemesh/nearby-support');

  String _text(String ru, String en) => russian ? ru : en;

  Future<void> _show(BuildContext context) async {
    Map<String, bool>? support;
    try {
      support = await _platform.invokeMapMethod<String, bool>('hardware');
    } on PlatformException {
      support = null;
    } on MissingPluginException {
      support = null;
    }
    if (!context.mounted) return;
    final features = {
      'ble': 'Bluetooth LE',
      'wifiDirect': 'Wi-Fi Direct',
      'wifiAware': 'Wi-Fi Aware',
    };
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_text('Возможности телефона', 'Phone capabilities')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _text(
                  'Android сообщает, какие способы связи поддерживает этот телефон. Отправка сообщений поблизости пока недоступна.',
                  'Android reports which connections this phone supports. Nearby messaging is currently unavailable.',
                ),
              ),
              for (final feature in features.entries)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(feature.value),
                  subtitle: Text(switch (support?[feature.key]) {
                    true => _text('Поддерживается', 'Supported'),
                    false => _text('Не поддерживается', 'Unsupported'),
                    null => _text('Не удалось определить', 'Unknown'),
                  }),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(_text('Закрыть', 'Close')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.devices),
    title: Text(_text('Связь поблизости', 'Nearby connections')),
    subtitle: Text(_text('Возможности телефона', 'Phone capabilities')),
    onTap: () => _show(context),
  );
}
