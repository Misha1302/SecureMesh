import 'package:material_ui/material_ui.dart';

class ClientApp extends StatelessWidget {
  const ClientApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'SecureMesh',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF16685B)),
    ),
    home: Scaffold(
      appBar: AppBar(title: const Text('SecureMesh')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lock_outline, size: 40),
                  SizedBox(height: 24),
                  Text(
                    'Приватные чаты в браузере пока недоступны',
                    style: TextStyle(fontSize: 28),
                  ),
                  SizedBox(height: 16),
                  Text(
                    'Интеграция OpenMLS/WASM ещё не прошла проверку. Для переписки и публикации в каналах используйте приложение SecureMesh. Открытые публичные каналы можно читать в браузере на странице channels.html; сервер видит их текст.',
                  ),
                  SizedBox(height: 16),
                  Text(
                    'Private chats are disabled until the browser crypto integration is verified. Use the SecureMesh app for messaging and channel publishing. Public channels can be read in a browser at channels.html; the server can read their text.',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
