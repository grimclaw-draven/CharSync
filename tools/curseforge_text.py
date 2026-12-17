# Texts for releases and CurseForge.
#   python3 tools/curseforge_text.py description <output file>
#       CurseForge project description: all READMEs as plain text one below the other, separated by a dashed line.
#   python3 tools/curseforge_text.py description-md <output file>
#       The same as Markdown (for the CurseForge Markdown editor): one heading per language, a rule in between.
#   python3 tools/curseforge_text.py changelog <version> <output file>
#       CurseForge changelog: the complete changelog of every language one below the other (plain text with bullets).
#       Aborts if a language does not have the section for the new version yet.
#   python3 tools/curseforge_text.py release-notes <version> <output file>
#       GitHub release: English only, this version only (Markdown), followed by links to the other languages.
import os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = os.environ.get('GITHUB_REPOSITORY') or 'grimclaw-draven/CharSync'
# English lives in the main folder, the other languages in readme/ and changelog/
LANGS = [(None, 'English'), ('de', 'Deutsch'), ('fr', 'Français'), ('es', 'Español'), ('pt-BR', 'Português'),
         ('it', 'Italiano'), ('ru', 'Русский'), ('ko', '한국어'), ('zh-CN', '简体中文'), ('zh-TW', '繁體中文')]
SEP = '\n\n\n--------------------------------------------------\n\n\n'
OTHERS = ' · '.join(name for _, name in LANGS[1:])

def path_of(kind, code):
    return f'{kind.upper()}.md' if code is None else f'{kind}/{code}.md'

def read(name):
    path = os.path.join(ROOT, name)
    return open(path, encoding='utf8').read().splitlines() if os.path.exists(path) else []

def plain(lines, bullets=False):
    """Markdown -> plain text: links to text, without bold/code/heading markers; optionally keep bullets."""
    out = []
    for l in lines:
        l = re.sub(r'\[([^\]]+)\]\([^)]+\)', r'\1', l)
        l = l.replace('**', '').replace('`', '')
        l = re.sub(r'^#+\s*', '', l)
        l = re.sub(r'^\*(.*)\*$', r'\1', l)
        if not bullets: l = re.sub(r'^- ', '', l)
        out.append(l)
    return re.sub(r'\n{3,}', '\n\n', '\n'.join(out)).strip()

def join(sections):
    parts = []
    for index, (title, name, body) in enumerate(sections):
        note = f'\n\n(More languages below: {OTHERS})' if index == 0 else ''
        parts.append(f'{title}  ({name}){note}\n\n{body}')
    return SEP.join(parts) + '\n'

def version_section(lines, version):
    """Lines of the section '## <version> ...' without the heading; None if it does not exist."""
    body, inside = [], False
    for line in lines:
        if line.startswith('## '):
            if inside: break
            head = line[3:].strip()
            inside = head == version or head.startswith(version + ' ')
            continue
        if inside: body.append(line)
    text = '\n'.join(body).strip()
    return text if inside and text else None

def description():
    sections = []
    for code, name in LANGS:
        lines = read(path_of('readme', code))
        sections.append(('CharSync', name, plain(lines[3:])))  # line 1 title, line 3 language bar
    return join(sections)

def description_md():
    parts = []
    for index, (code, name) in enumerate(LANGS):
        lines = read(path_of('readme', code))[3:]  # line 1 title, line 3 language bar
        body = '\n'.join(re.sub(r'^(#+)', r'\1#', l) for l in lines).strip()  # headings one level deeper
        note = f'\n\n*More languages below: {OTHERS}*' if index == 0 else ''
        parts.append(f'## CharSync ({name}){note}\n\n{body}')
    return '\n\n---\n\n'.join(parts) + '\n'

def changelog(version):
    sections, missing = [], []
    for code, name in LANGS:
        path = path_of('changelog', code)
        lines = read(path)
        if not version_section(lines, version):
            missing.append(path)
            continue
        body = [l for l in lines if not l.startswith('# ')]  # omit the title "# Changelog"
        sections.append(('CharSync', name, plain(body, bullets=True)))
    if missing:
        sys.exit(f'Changelog for {version} missing in: {", ".join(missing)}')
    return join(sections)

def release_notes(version):
    english = version_section(read('CHANGELOG.md'), version)
    if not english:
        sys.exit(f'Changelog for {version} missing in: CHANGELOG.md')
    links = ' · '.join(f'[{name}](https://github.com/{REPO}/blob/{version}/changelog/{code}.md)' for code, name in LANGS[1:])
    return f'{english}\n\nChangelog in other languages: {links}\n'

if __name__ == '__main__':
    mode = sys.argv[1]
    if mode == 'description': text, out = description(), sys.argv[2]
    elif mode == 'description-md': text, out = description_md(), sys.argv[2]
    elif mode == 'changelog': text, out = changelog(sys.argv[2]), sys.argv[3]
    elif mode == 'release-notes': text, out = release_notes(sys.argv[2]), sys.argv[3]
    else: sys.exit('description <file> | description-md <file> | changelog <version> <file> | release-notes <version> <file>')
    open(out, 'w', encoding='utf8', newline='\n').write(text)
    print(f'{out}: {len(text)} characters')
