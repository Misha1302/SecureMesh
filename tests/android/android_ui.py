"""ADB and Android accessibility interactions for the installed APK."""
import json
import re
import subprocess
import time
from xml.etree import ElementTree

PACKAGE = 'com.example.securemesh_client'
PROFILE = f'/data/user/0/{PACKAGE}/files/interop.db'


def adb(*args, timeout=30, check=True):
    # Do not include command arguments (which can contain the ephemeral store
    # passphrase) in failure reports.
    try:
        run = subprocess.run(['adb', *args], capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise TimeoutError(f'ADB {args[0]} timed out') from None
    if check and run.returncode:
        raise RuntimeError(f'ADB {args[0]} failed with status {run.returncode}')
    return run.stdout


def wait_node(description, matches, timeout=60, packages=(PACKAGE,)):
    end = time.monotonic() + timeout
    while (remaining := end - time.monotonic()) > 0:
        try:
            nodes = snapshot(timeout=min(30, remaining))
            hits = [n for n in nodes if n.get('package') in packages and matches(n)]
            if hits:
                return hits[0]
        except (ElementTree.ParseError, TimeoutError):
            pass
        time.sleep(.35)
    raise RuntimeError(f'No Android UI element for {description}')


def snapshot(timeout=30):
    # UIAutomator can fail during a window transition. Clear the old dump so
    # a fresh screenshot or user action is never paired with stale bounds.
    xml = adb('shell', 'rm -f /sdcard/interop-ui.xml && '
              'uiautomator dump /sdcard/interop-ui.xml >/dev/null && '
              'cat /sdcard/interop-ui.xml', check=False, timeout=timeout)
    return list(ElementTree.fromstring(xml).iter('node'))


def bounds(node):
    return tuple(map(int, re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', node.attrib['bounds']).groups()))


def composer_button(action):
    captions = {
        'send': ('Поставить сообщение в очередь', 'Queue message'),
        'file': ('Прикрепить файл', 'Attach file'),
        'video': ('Записать видеосообщение', 'Record video message'),
    }
    if action in ('file', 'video'):
        tap(text_node('Вложения', 'Attachments'))
    return text_node(*captions[action])


def type_challenge(value):
    field = wait_node('chat input', lambda n: n.get('class') == 'android.widget.EditText')
    x1, y1, x2, y2 = bounds(field)
    # The suffix formatting button occupies the trailing part of a narrow field.
    adb('shell', 'input', 'tap', str(x1 + (x2 - x1) // 3), str((y1 + y2) // 2))
    wait_node('focused chat input', lambda n: n.get('class') == 'android.widget.EditText' and n.get('focused') == 'true')
    adb('shell', 'input', 'text', value.replace(' ', '%s'))
    wait_node('entered synthetic challenge', lambda n: n.get('class') == 'android.widget.EditText' and
              any(value in n.get(k, '') for k in ('text', 'content-desc')))
    if 'mInputShown=true' in adb('shell', 'dumpsys', 'input_method'):
        adb('shell', 'input', 'keyevent', '4')
    wait_node('retained draft after IME', lambda n: n.get('class') == 'android.widget.EditText' and
              any(value in n.get(k, '') for k in ('text', 'content-desc')))


def chat_diagnostics(report, challenge, response):
    # Called only after unlocking this disposable chat; redact every unknown
    # label instead of writing raw accessibility dumps or arbitrary screenshots.
    labels = {'Message', 'Сообщение', 'Formatting', 'Форматирование', 'Queue message',
              'Поставить сообщение в очередь', 'Send', 'Отправить', 'Private chat', 'Приватный чат'}
    redacted = []
    for n in snapshot():
        if n.get('package') != PACKAGE:
            continue
        entry = {k: n.get(k) for k in ('class', 'bounds', 'clickable', 'enabled', 'focused', 'password')}
        for k in ('text', 'content-desc', 'hint', 'tooltip-text'):
            v = n.get(k)
            if v:
                entry[k] = ('<challenge>' if challenge in v else '<reply>' if response in v
                            else v if v in labels else '<redacted>')
        redacted.append(entry)
    (report / 'android-chat-layout.json').write_text(json.dumps(redacted, indent=2))

def text_node(*labels, timeout=60):
    return wait_node('expected text', lambda node: any(
        label in ' '.join(node.get(k, '') for k in ('text', 'content-desc', 'hint', 'tooltip-text', 'tooltip'))
        for label in labels), timeout)


def tap(node):
    x1, y1, x2, y2 = bounds(node)
    adb('shell', 'input', 'tap', str((x1 + x2) // 2), str((y1 + y2) // 2))


def swipe_android28(x, end, y):
    # Android 9's shell input swipe sets TOOL_TYPE_UNKNOWN. Drive the
    # emulator touchscreen (console device 0) to produce actual finger events.
    viewport = re.search(
        r'Viewport: displayId=0, orientation=0, logicalFrame=\[0, 0, (\d+), (\d+)\], '
        r'physicalFrame=\[(\d+), (\d+), (\d+), (\d+)\]', adb('shell', 'dumpsys', 'input'))
    if not viewport:
        raise RuntimeError('Expected portrait Android 28 emulator touchscreen')
    width, height, left, top, right, bottom = map(int, viewport.groups())

    def touch(px, pressed):
        result = adb('emu', 'event', 'mouse', str(left + px * (right - left) // width),
            str(top + y * (bottom - top) // height), '0', str(int(pressed)))
        if result.strip() != 'OK':
            raise RuntimeError('Android emulator touchscreen event rejected')

    touch(x, True)
    try:
        for step in range(1, 7):
            time.sleep(.025)
            touch(x + (end - x) * step // 6, True)
    finally:
        touch(end, False)


def swipe_reply(message):
    # Connection banners can arrive just after the message and move the row.
    previous = None
    def stable_bubble(node):
        nonlocal previous
        if message not in (node.get('content-desc', '') + ' ' + node.get('text', '')):
            return False
        current = bounds(node)
        stable = current == previous
        previous = current
        return stable
    x1, y1, x2, y2 = bounds(wait_node('stable reply target', stable_bubble))
    x, y = x1 + (x2 - x1) * 2 // 3, (y1 + y2) // 2
    end = max(8, x - (x2 - x1) // 2)
    if adb('shell', 'getprop', 'ro.build.version.sdk').strip() == '28':
        swipe_android28(x, end, y)
    else:
        adb('shell', 'input', 'swipe', str(x), str(y), str(end), str(y), '300')
    text_node('Ответ на сообщение', 'Replying to message', timeout=12)
    wait_node('focused reply editor', lambda n: n.get('class') == 'android.widget.EditText'
              and n.get('focused') == 'true', timeout=8)
    tap(text_node('Отменить ответ', 'Cancel reply'))


def _editors(nodes):
    return [n for n in nodes if n.get('package') == PACKAGE and
            n.get('class') == 'android.widget.EditText']


def wait_field_focus(index, count, password, resource_id, timeout=60):
    end = time.monotonic() + timeout
    while (remaining := end - time.monotonic()) > 0:
        try:
            fields = _editors(snapshot(timeout=min(30, remaining)))
            if len(fields) != count:
                raise RuntimeError('Android input fields changed during focus')
            if resource_id:
                matches = [field for field in fields if field.get('resource-id') == resource_id]
                if len(matches) != 1:
                    raise RuntimeError('Android input target changed during focus')
                field = matches[0]
            else:
                field = fields[index]
            if field.get('password') != password:
                raise RuntimeError('Android input target kind changed during focus')
            if field.get('focused') == 'true':
                return field
        except (ElementTree.ParseError, TimeoutError):
            pass
        time.sleep(.35)
    raise RuntimeError('No Android UI element for focused input')


def type_field(node, value):
    # Capture the requested editor before tapping. Bounds identify this initial
    # snapshot only; the IME may move the same editor while focus is settling.
    fields = _editors(snapshot())
    resource_id = node.get('resource-id')
    identity = ('bounds', 'password', 'text', 'content-desc', 'hint')
    matches = [index for index, field in enumerate(fields) if
               (field.get('resource-id') == resource_id if resource_id else
                all(field.get(key) == node.get(key) for key in identity))]
    if len(matches) != 1:
        raise RuntimeError('Android input target changed before focus')
    index = matches[0]
    tap(fields[index])
    # A different already-focused editor must never receive this private value.
    wait_field_focus(index, len(fields), node.get('password'), resource_id)
    adb('shell', 'input', 'text', value)
    if 'mInputShown=true' in adb('shell', 'dumpsys', 'input_method'):
        adb('shell', 'input', 'keyevent', '4')
