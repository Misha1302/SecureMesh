"""Locate the visible profile passphrase field on an English GTK window."""
import csv
import io
import subprocess
import time
from itertools import groupby
from operator import itemgetter


def field_position(image):
    raw = subprocess.run(['tesseract', 'stdin', 'stdout', '-l', 'eng', '--psm', '11', 'tsv'],
                         input=image, capture_output=True, check=True, timeout=8).stdout
    rows = (r for r in csv.DictReader(io.StringIO(raw.decode()), delimiter='\t', quoting=csv.QUOTE_NONE)
            if r['level'] == '5' and r['text'].strip())
    for _, line in groupby(rows, key=itemgetter('page_num', 'block_num', 'par_num', 'line_num')):
        words = list(line)
        if [r['text'].casefold() for r in words] == ['store', 'passphrase']:
            field = words[0]
            return int(field['left']) + int(field['width']) // 2, int(field['top']) + int(field['height']) // 2
    return None


def wait_store_passphrase(window, timeout=25):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        image = subprocess.check_output(['import', '-window', window, 'png:-'], timeout=5)
        point = field_position(image)
        if point is not None:
            return point
        time.sleep(.15)
    raise AssertionError('Missing visible Store passphrase field')
