"""Check the first-run controls of an APK without saved profiles on a disposable emulator.

The caller supplies ANDROID_SERIAL and installs the APK on an empty emulator.
This check never clears profiles, enters credentials or submits a form.
"""
import hashlib
import os
from pathlib import Path
import subprocess
import sys

import android_ui as ui


def main(apk):
    serial = os.environ['ANDROID_SERIAL']
    selected = subprocess.check_output(
        ['bash', str(Path(__file__).with_name('emulator-serial.sh'))], text=True,
    ).strip()
    if selected != serial:
        raise RuntimeError('Unexpected emulator')
    installed = ui.adb('shell', 'pm', 'path', ui.PACKAGE).strip()
    if not installed.startswith('package:') or '\n' in installed:
        raise RuntimeError('Expected one installed APK')
    with apk.open('rb') as binary:
        digest = hashlib.file_digest(binary, 'sha256').hexdigest()
    if ui.adb('shell', 'sha256sum', installed.removeprefix('package:')).split()[0] != digest:
        raise RuntimeError('Installed APK differs from the requested build')

    ui.adb('shell', 'am', 'start', '-W', '-n', ui.PACKAGE + '/.MainActivity', timeout=60)
    login = ('Войти на этом устройстве', 'Sign in on this device')
    create = ('Создать аккаунт', 'Create account')
    ui.text_node(*login)
    ui.text_node(*create)
    hidden = ('Открыть сохранённый профиль', 'Open a saved profile',
              'Подключить новое устройство', 'Link a new device')
    for node in ui.snapshot():
        if node.get('package') == ui.PACKAGE and any(
            label in node.get(key, '') for key in ('text', 'content-desc') for label in hidden
        ):
            raise RuntimeError('Unexpected first-run action')

    ui.tap(ui.text_node('Как вернуть доступ', 'Regain access'))
    ui.text_node('только для чтения', 'read-only')
    ui.text_node('Посмотреть сохранённую историю', 'View saved history')
    ui.tap(ui.text_node('Закрыть', 'Close'))
    ui.tap(ui.text_node(*login))
    ui.text_node('Нет доступа к старому устройству?', 'Lost access to your old device?')
    ui.adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
    ui.tap(ui.text_node(*create))
    ui.text_node('Телефон не нужен', 'No phone number is required')
    ui.text_node('Шаг 1 из 3', 'Step 1 of 3')
    ui.text_node('Как вас зовут?', 'What’s your name?')
    # UIAutomator does not serialize Flutter's empty EditText hint on API 35.
    # Check the profile fields' semantics and positions here, labels in layout_test.
    editors = [node for node in ui.snapshot() if node.get('package') == ui.PACKAGE
               and node.get('class') == 'android.widget.EditText']
    if len(editors) not in (2, 3) or any(
        field.get('password') != 'false' or field.get('focusable') != 'true'
        for field in editors
    ):
        raise RuntimeError('Expected profile name, username and optional server')
    if len(editors) == 3:
        ui.text_node('организатора или администратора', 'organizer or server administrator')
    button = ui.text_node('Продолжить', 'Continue')
    controls = [*editors, button]
    for first, second in zip(controls, controls[1:]):
        if ui.bounds(first)[3] > ui.bounds(second)[1]:
            raise RuntimeError('Overlapping registration controls')
    print(f'PASS Android first run, recovery, sign-in and signup navigation. APK SHA256 {digest}')


if __name__ == '__main__':
    main(Path(sys.argv[1]))
