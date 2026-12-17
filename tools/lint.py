#!/usr/bin/env python3
# Static checks for the addon: luacheck (errors, globals, unused variables), Lua Language Server
# (types, WoW API) and StyLua (formatting). Run from the addon folder:
#   python -I tools/lint.py            luacheck + LuaLS (errors block) + StyLua report
#   python -I tools/lint.py --strict   LuaLS warnings and StyLua deviations fail too
#   python -I tools/lint.py --only luacheck|luals|stylua
#   python -I tools/lint.py --format   format files with StyLua (modifies files!)
# Tools are looked up in: PATH, dev/tools/ of this addon, dev/tools/ of sibling addons; LuaLS also in the
# VS Code extension (sumneko.lua), the WoW API annotations in ketho.wow-api or via WOW_API_ANNOTATIONS.
# Settings: .luacheckrc, .luarc.json, stylua.toml/.styluaignore in the addon folder.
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
        print('luacheck: not found (https://github.com/lunarmodules/luacheck) - skipped')
        return None
    res = run([exe, '.', '--formatter', 'plain', '--codes', '--no-color'])
    lines = [l for l in res.stdout.splitlines() if l.strip()]
    for line in lines:
        print('  ' + line)
    print(f'luacheck: {len(lines)} issue(s)')
    return len(lines) == 0


def luals(strict):
    exe = find_tool('lua-language-server') or newest('~/.vscode/extensions/sumneko.lua-*/server/bin/lua-language-server' + EXE)
    if not exe:
        print('LuaLS: not found (VS Code extension sumneko.lua or lua-language-server in PATH) - skipped')
        return None
    config = json.load(open(os.path.join(ROOT, '.luarc.json'), encoding='utf8'))
    config.pop('$schema', None)
    lib = os.environ.get('WOW_API_ANNOTATIONS') or newest('~/.vscode/extensions/ketho.wow-api-*/Annotations/Core')
    if lib:
        config.setdefault('workspace', {}).setdefault('library', []).append(lib.replace('\\', '/'))
    else:
        print('LuaLS: WoW API annotations not found (ketho.wow-api), WoW functions are treated as unknown')
    with tempfile.TemporaryDirectory() as tmp:
        cfg = os.path.join(tmp, 'luarc.json')
        out = os.path.join(tmp, 'check.json')
        json.dump(config, open(cfg, 'w', encoding='utf8'))
        run([exe, '--check=' + ROOT, '--configpath=' + cfg, '--checklevel=Warning',
             '--check_format=json', '--check_out_path=' + out])
        data = json.load(open(out, encoding='utf8')) if os.path.exists(out) else {}
    if not isinstance(data, dict):  # without findings LuaLS writes an empty list
        data = {}
    errors = warnings = 0
    for uri, diags in sorted(data.items()):
        name = uri
        if uri.startswith('file:'):
            name = os.path.relpath(url2pathname(unquote(urlparse(uri).path)), ROOT).replace(os.sep, '/')
        for d in sorted(diags, key=lambda d: d['range']['start']['line']):
            level = 'error' if d.get('severity') == 1 else 'warning'
            if d.get('severity') == 1:
                errors += 1
            else:
                warnings += 1
            msg = d['message'].splitlines()[0]
            print(f"  {name}:{d['range']['start']['line'] + 1}: {level}: {msg} ({d.get('code')})")
    print(f'LuaLS: {errors} error(s), {warnings} warning(s)')
    return errors == 0 and (warnings == 0 or not strict)


def stylua(strict, fix):
    exe = find_tool('stylua')
    if not exe:
        print('StyLua: not found (https://github.com/JohnnyMorganz/StyLua) - skipped')
        return None
    if fix:
        res = run([exe, '.'])
        print(res.stdout + res.stderr)
        return res.returncode == 0
    res = run([exe, '--check', '--output-format', 'summary', '.'])
    files = [l.strip() for l in (res.stdout + res.stderr).splitlines() if l.strip().endswith('.lua')]
    for line in sorted(files):
        print('  ' + line)
    print(f'StyLua: {len(files)} file(s) deviate from stylua.toml' + ('' if strict else ' (report only)'))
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
    print('Result: ' + ('OK' if not failed else 'failed: ' + ', '.join(failed)))
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
