"""Add new translation keys to assets/i18n/*.json safely.

Usage:
    python tool/i18n_add.py batch.json

batch.json: {"someKey": {"en": "English text", "ru": "Русский текст", ...}, ...}

- Only the languages given for a key are written; the English text is required.
- A key that already exists with the same English text is skipped; with a
  different English text the whole batch is refused (pick another key name).
- Several people/agents may run this at once: a lock file serialises writes.
- Keeps each file's BOM and line endings; keys are appended at the end.
"""
import json
import os
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
I18N = os.path.join(ROOT, 'assets', 'i18n')
LOCK = os.path.join(I18N, '.i18n_add.lock')


def _lock():
    deadline = time.time() + 120
    while True:
        try:
            fd = os.open(LOCK, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            os.close(fd)
            return
        except FileExistsError:
            if time.time() > deadline:
                raise SystemExit('i18n_add: lock busy for 2 minutes: ' + LOCK)
            time.sleep(0.2)


def _read(lang):
    path = os.path.join(I18N, f'{lang}.json')
    raw = open(path, 'rb').read().decode('utf-8')
    bom = raw.startswith('﻿')
    if bom:
        raw = raw[1:]
    nl = '\r\n' if '\r\n' in raw else '\n'
    return path, raw, bom, nl, json.loads(raw)


def main():
    batch = json.load(open(sys.argv[1], encoding='utf-8'))
    _lock()
    try:
        _, _, _, _, en = _read('en')
        for key, texts in batch.items():
            if 'en' not in texts:
                raise SystemExit(f'i18n_add: {key} has no English text')
            if key in en and en[key] != texts['en']:
                raise SystemExit(
                    f'i18n_add: {key} already exists with other English text: {en[key]!r}')
        langs = sorted({lang for texts in batch.values() for lang in texts})
        added = 0
        for lang in langs:
            path, raw, bom, nl, data = _read(lang)
            lines = []
            for key, texts in batch.items():
                if lang in texts and key not in data:
                    lines.append(f'  {json.dumps(key)}: {json.dumps(texts[lang], ensure_ascii=False)}')
                    data[key] = texts[lang]
                    added += 1
            if not lines:
                continue
            body = raw.rstrip()
            assert body.endswith('}'), path
            body = body[:-1].rstrip()
            sep = ',' if not body.endswith('{') else ''
            body = body + sep + nl + (',' + nl).join(lines) + nl + '}' + nl
            json.loads(body)
            open(path, 'w', encoding='utf-8', newline='').write(('﻿' if bom else '') + body)
        print(f'i18n_add: {added} texts added')
    finally:
        os.remove(LOCK)


if __name__ == '__main__':
    main()
