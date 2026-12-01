#!/usr/bin/env python3
"""Сжатие PowerShell-кода для встраивания в Supernova.exe: убирает строки-комментарии,
блоки <# ... #> и пустые строки. Код не меняется: строки, here-strings (@' '@, @" "@)
и комментарии в конце строки с кодом остаются как есть.

Лёгкий разбор следит за состоянием «внутри строки / here-string», чтобы не тронуть
текст, который только похож на комментарий. Тяжёлую обфускацию не делаем: Защитник
Windows считает запутанные загрузчики PowerShell вредоносными.
"""
import sys


def minify(text):
    out = []
    state = None          # None | "'" | '"' | "@'" | '@"' | '<#'
    for line in text.split('\n'):
        s = line.strip()
        if state in ("@'", '@"'):
            out.append(line)
            if line.startswith(state[1] + '@'):
                state = _scan(line[2:], None)
            continue
        if state == '<#':
            if '#>' in line:
                rest = line[line.index('#>') + 2:]
                state = None
                if rest.strip():
                    out.append(rest)
                    state = _scan(rest, None)
            continue
        if state is None:
            if not s:
                continue
            if s.startswith('<#'):
                if '#>' in s[2:]:
                    rest = s[s.index('#>', 2) + 2:]
                    if rest.strip():
                        out.append(rest); state = _scan(rest, None)
                    continue
                state = '<#'
                continue
            if s.startswith('#') and not s.lower().startswith('#requires'):
                continue
        out.append(line)
        state = _scan(line, state)
    return '\n'.join(out) + '\n'


def _scan(line, state):
    """Состояние после строки: открытая обычная строка или here-string."""
    i, n = 0, len(line)
    while i < n:
        c = line[i]
        if state == "'":
            if c == "'":
                if i + 1 < n and line[i + 1] == "'":
                    i += 2; continue
                state = None
            i += 1; continue
        if state == '"':
            if c == '`':
                i += 2; continue
            if c == '"':
                if i + 1 < n and line[i + 1] == '"':
                    i += 2; continue
                state = None
            i += 1; continue
        # обычный код
        if c == '@' and i + 1 < n and line[i + 1] in "'\"" and line[i + 2:].strip() == '':
            return '@' + line[i + 1]
        if c == '#' and (i == 0 or line[i - 1] in ' \t;(){}|,='):
            return None
        if c == '<' and i + 1 < n and line[i + 1] == '#':
            j = line.find('#>', i + 2)
            if j < 0:
                return '<#'
            i = j + 2; continue
        if c in "'\"":
            state = c
        elif c == '`':
            i += 2; continue
        i += 1
    return state


if __name__ == '__main__':
    src, dst = sys.argv[1], sys.argv[2]
    t = open(src, encoding='utf-8-sig').read().replace('\r\n', '\n')
    m = minify(t)
    open(dst, 'w', encoding='utf-8-sig', newline='').write(m.replace('\n', '\r\n'))
    print('minified %s: %d -> %d lines' % (dst, t.count('\n'), m.count('\n')))
