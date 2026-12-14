#!/usr/bin/env python3
# Statische Prüfung des Addons: luacheck (Fehler, Globale, unbenutzte Variablen), Lua Language Server
# (Typen, WoW-API) und StyLua (Formatierung). Aufruf aus dem Addon-Ordner:
#   python -I tools/lint.py            luacheck + LuaLS (Fehler blockieren) + StyLua-Bericht
#   python -I tools/lint.py --strict   auch LuaLS-Warnungen und StyLua-Abweichungen schlagen fehl
#   python -I tools/lint.py --only luacheck|luals|stylua
#   python -I tools/lint.py --format   Dateien mit StyLua formatieren (ändert Dateien!)
# Werkzeuge werden gesucht: PATH, dev/tools/ dieses Addons, dev/tools/ der Nachbar-Addons; LuaLS zusätzlich in der
# VS-Code-Erweiterung (sumneko.lua), die WoW-API-Annotationen in ketho.wow-api oder über WOW_API_ANNOTATIONS.
# Einstellungen: .luacheckrc, .luarc.json, stylua.toml/.styluaignore im Addon-Ordner.
import argparse, glob, json, os, shutil, subprocess, sys, tempfile
from urllib.parse import unquote, urlparse
from urllib.request import url2pathname

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXE = '.exe' if os.name == 'nt' else ''


def find_tool(name):
    hit = shutil.which(name)
    if hit:
        return hit
    for folder in [os.path.join(ROOT, 'dev', 'tools')] + sorted(glob.glob(os.path.join(ROOT, '..', '*', 'dev', 'tools'))):
        path = os.path.join(folder, name + EXE)
        if os.path.isfile(path):
            return os.path.abspath(path)
    return None


def newest(pattern):
    hits = sorted(glob.glob(os.path.expanduser(pattern)))
    return hits[-1] if hits else None


def run(cmd):
    return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, encoding='utf8', errors='replace')


def luacheck(strict):
    exe = find_tool('luacheck')
    if not exe:
        print('luacheck: nicht gefunden (https://github.com/lunarmodules/luacheck) - übersprungen')
        return None
    res = run([exe, '.', '--formatter', 'plain', '--codes', '--no-color'])
    lines = [l for l in res.stdout.splitlines() if l.strip()]
    for line in lines:
        print('  ' + line)
    print(f'luacheck: {len(lines)} Meldung(en)')
    return len(lines) == 0


def luals(strict):
    exe = find_tool('lua-language-server') or newest('~/.vscode/extensions/sumneko.lua-*/server/bin/lua-language-server' + EXE)
    if not exe:
        print('LuaLS: nicht gefunden (VS-Code-Erweiterung sumneko.lua oder lua-language-server im PATH) - übersprungen')
        return None
    config = json.load(open(os.path.join(ROOT, '.luarc.json'), encoding='utf8'))
    config.pop('$schema', None)
    lib = os.environ.get('WOW_API_ANNOTATIONS') or newest('~/.vscode/extensions/ketho.wow-api-*/Annotations/Core')
    if lib:
        config.setdefault('workspace', {}).setdefault('library', []).append(lib.replace('\\', '/'))
    else:
        print('LuaLS: WoW-API-Annotationen nicht gefunden (ketho.wow-api), WoW-Funktionen gelten als unbekannt')
    with tempfile.TemporaryDirectory() as tmp:
        cfg = os.path.join(tmp, 'luarc.json')
        out = os.path.join(tmp, 'check.json')
        json.dump(config, open(cfg, 'w', encoding='utf8'))
        run([exe, '--check=' + ROOT, '--configpath=' + cfg, '--checklevel=Warning',
             '--check_format=json', '--check_out_path=' + out])
        data = json.load(open(out, encoding='utf8')) if os.path.exists(out) else {}
    if not isinstance(data, dict):  # ohne Befunde schreibt LuaLS eine leere Liste
        data = {}
    errors = warnings = 0
    for uri, diags in sorted(data.items()):
        name = uri
        if uri.startswith('file:'):
            name = os.path.relpath(url2pathname(unquote(urlparse(uri).path)), ROOT).replace(os.sep, '/')
        for d in sorted(diags, key=lambda d: d['range']['start']['line']):
            level = 'Fehler' if d.get('severity') == 1 else 'Warnung'
            if d.get('severity') == 1:
                errors += 1
            else:
                warnings += 1
            msg = d['message'].splitlines()[0]
            print(f"  {name}:{d['range']['start']['line'] + 1}: {level}: {msg} ({d.get('code')})")
    print(f'LuaLS: {errors} Fehler, {warnings} Warnung(en)')
    return errors == 0 and (warnings == 0 or not strict)


def stylua(strict, fix):
    exe = find_tool('stylua')
    if not exe:
        print('StyLua: nicht gefunden (https://github.com/JohnnyMorganz/StyLua) - übersprungen')
        return None
    if fix:
        res = run([exe, '.'])
        print(res.stdout + res.stderr)
        return res.returncode == 0
    res = run([exe, '--check', '--output-format', 'summary', '.'])
    files = [l.strip() for l in (res.stdout + res.stderr).splitlines() if l.strip().endswith('.lua')]
    for line in sorted(files):
        print('  ' + line)
    print(f'StyLua: {len(files)} Datei(en) weichen von stylua.toml ab' + ('' if strict else ' (nur Bericht)'))
    return len(files) == 0 or not strict


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--strict', action='store_true')
    ap.add_argument('--format', action='store_true')
    ap.add_argument('--only', choices=['luacheck', 'luals', 'stylua'])
    args = ap.parse_args()
    if hasattr(sys.stdout, 'reconfigure'):
        sys.stdout.reconfigure(encoding='utf8')
    if args.format:
        sys.exit(0 if stylua(False, True) else 1)
    results = {}
    for name, step in [('luacheck', lambda: luacheck(args.strict)), ('luals', lambda: luals(args.strict)),
                       ('stylua', lambda: stylua(args.strict, False))]:
        if args.only and args.only != name:
            continue
        print(f'== {name}')
        results[name] = step()
    failed = [n for n, ok in results.items() if ok is False]
    print('Ergebnis: ' + ('OK' if not failed else 'fehlgeschlagen: ' + ', '.join(failed)))
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
