import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class NearbySupport extends StatefulWidget {
  const NearbySupport({super.key, required this.russian});

  final bool russian;

  @override
  State<NearbySupport> createState() => _NearbySupportState();
}

class _NearbySupportState extends State<NearbySupport>
    with WidgetsBindingObserver {
  static const _platform = MethodChannel('securemesh/nearby-support');
  Map<String, bool>? _hardware;
  bool _open = false, _checking = false;
  int _generation = 0;
  String? _result;

  String _text(String ru, String en) => widget.russian ? ru : en;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  Future<void> _show() async {
    final generation = ++_generation;
    setState(() {
      _open = true;
      _result = null;
    });
    Map<String, bool>? hardware;
    try {
      hardware = await _platform.invokeMapMethod<String, bool>('hardware');
    } on PlatformException {
      hardware = null;
    } on MissingPluginException {
      hardware = null;
    }
    if (mounted && generation == _generation) {
      setState(() => _hardware = hardware);
    }
  }

  Future<void> _start() async {
    if (_checking || !_open || _hardware?['ble'] != true) return;
    final generation = ++_generation;
    setState(() {
      _checking = true;
      _result = null;
    });
    String? result;
    try {
      result = await _platform.invokeMethod<String>('startProbe');
    } on PlatformException {
      result = 'unavailable';
    } on MissingPluginException {
      result = 'unavailable';
    }
    if (!mounted || generation != _generation) return;
    setState(() {
      _checking = false;
      _result = result ?? 'unavailable';
    });
  }

  Future<void> _stopRadio(int generation) async {
    try {
      await _platform.invokeMethod<void>('stopProbe');
    } on PlatformException {
      if (mounted && _open && _generation == generation) {
        setState(() => _result = 'unavailable');
      }
    } on MissingPluginException {
      // The platform has no active probe.
    }
  }

  void _stop({bool close = false}) {
    ++_generation;
    if (_checking) unawaited(_stopRadio(_generation));
    setState(() {
      _checking = false;
      _result = 'interrupted';
      if (close) {
        _hardware = null;
        _open = false;
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Android briefly becomes inactive while asking for its Bluetooth permission.
    if (_checking &&
        (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached)) {
      _stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_checking) unawaited(_stopRadio(++_generation));
    super.dispose();
  }

  String _outcome(String value) => switch (value) {
    'exchanged' => _text(
      'Проверочные данные переданы в обе стороны. Личность собеседника не проверена.',
      'Test data exchanged in both directions. The peer’s identity is unverified.',
    ),
    'found' => _text(
      'Обнаружен совместимый сигнал Bluetooth. Отправитель не проверен.',
      'Compatible Bluetooth signal detected. The sender is unverified.',
    ),
    'timeout' => _text(
      'Совместимый сигнал не обнаружен.',
      'No compatible signal detected.',
    ),
    'denied' => _text(
      'Для проверки разрешите доступ к устройствам поблизости.',
      'Allow Nearby devices to run the check.',
    ),
    'bluetoothOff' => _text(
      'Включите Bluetooth и попробуйте ещё раз.',
      'Turn on Bluetooth and try again.',
    ),
    'unsupported' => _text(
      'Этот телефон не поддерживает проверку Bluetooth.',
      'This phone cannot run the Bluetooth check.',
    ),
    'interrupted' => _text('Проверка остановлена.', 'Check stopped.'),
    'busy' => _text(
      'Bluetooth занят. Повторите проверку чуть позже.',
      'Bluetooth is busy. Try again shortly.',
    ),
    _ => _text(
      'Не удалось проверить Bluetooth. Попробуйте ещё раз.',
      'Bluetooth check unavailable. Try again.',
    ),
  };

  @override
  Widget build(BuildContext context) {
    if (!_open) {
      return ListTile(
        leading: const Icon(Icons.devices),
        title: Text(_text('Связь поблизости', 'Nearby connections')),
        subtitle: Text(_text('Возможности телефона', 'Phone capabilities')),
        onTap: _show,
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _text('Возможности телефона', 'Phone capabilities'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          for (final feature in const {
            'ble': 'Bluetooth LE',
            'wifiDirect': 'Wi-Fi Direct',
            'wifiAware': 'Wi-Fi Aware',
          }.entries)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(feature.value),
              subtitle: Text(switch (_hardware?[feature.key]) {
                true => _text('Поддерживается', 'Supported'),
                false => _text('Не поддерживается', 'Unsupported'),
                null => _text('Не удалось определить', 'Unknown'),
              }),
            ),
          if (_hardware?['ble'] == true) ...[
            Text(
              _text(
                'Запустите проверку на обоих телефонах. До 10 секунд телефон ищет и передаёт общий сигнал SecureMesh, видимый устройствам рядом. При соединении телефоны обмениваются случайными проверочными данными. Данные вашего профиля SecureMesh и сообщения в проверку не входят.',
                'Start the check on both phones. For up to 10 seconds, this phone looks for and broadcasts a shared SecureMesh signal visible to nearby devices. Connected phones exchange random test data. The check contains no SecureMesh profile details or messages.',
              ),
            ),
            if (_result case final result?)
              Semantics(liveRegion: true, child: Text(_outcome(result))),
            TextButton(
              onPressed: _checking ? () => _stop() : _start,
              child: Text(
                _checking
                    ? _text('Остановить проверку', 'Stop check')
                    : _text('Проверить Bluetooth', 'Start Bluetooth check'),
              ),
            ),
          ],
          TextButton(
            onPressed: () => _stop(close: true),
            child: Text(_text('Закрыть', 'Close')),
          ),
        ],
      ),
    );
  }
}
