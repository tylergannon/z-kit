"""Search the linked Svelte notes or check the routes, citations and retrieval cases."""
import argparse
import json
import math
import os
import re
from collections import Counter, deque
from pathlib import Path

ROOT = Path(__file__).resolve().parent
META = ROOT / '.semantic-index'
LINK = re.compile(r'\[([^\]]+)\]\(([^)#]+)\)')
CITE = re.compile(r'`((?:packages|documentation|benchmarking)/[^`\n]+?):L(\d+)-L(\d+)`')
STOP = set('the a an and it in as to this that on where when which how why does do is for from '
           'what after should with svelte can into by of or are at its have will'.split())


def words(text):
    return set(re.findall('[a-z][a-z0-9_]+', text.lower())) - STOP


def read_tree():
    """Only follow links from the entrypoint. Keep the shortest path to each note."""
    queue = deque([('README.md',)])
    routes, documents, children = {}, {}, {}
    while queue:
        path = queue.popleft()
        name = path[-1]
        if name in routes:
            continue
        routes[name] = path
        page = ROOT / name
        body = page.read_text()
        if page.name not in {'README.md', 'routes.md'}:
            documents[name] = body
            continue
        for _, target in LINK.findall(body):
            if target.startswith('https://'):
                continue
            dest = (page.parent / target).resolve()
            if not dest.is_file():
                raise ValueError(f'Broken link in {name} to {target}')
            if dest.is_relative_to(ROOT) and dest.suffix == '.md':
                child = dest.relative_to(ROOT).as_posix()
                children.setdefault(name, set()).add(child)
                queue.append(path + (child,))
    return routes, documents, children


def ranker(documents):
    # Prefer distinctive words in headings. Ignore repeated path prefixes.
    headings = {name: words(body.splitlines()[0]) for name, body in documents.items()}
    terms = {name: words(CITE.sub('', body)) for name, body in documents.items()}
    counts = Counter(t for note in terms.values() for t in note)
    weight = {t: math.log(1 + len(terms) / count) for t, count in counts.items()}

    def search(query):
        q = words(query)

        def score(name):
            return sum(weight[t] * (3 if t in headings[name] else 1)
                       for t in sorted(q & terms[name]))

        return [name for name in sorted(terms, key=score, reverse=True) if score(name)]
    return search


def check(source, routes, documents, children, search):
    missing = {p.relative_to(ROOT).as_posix() for p in ROOT.rglob('*.md')} - routes.keys()
    if missing:
        raise ValueError(f'Unreachable pages {sorted(missing)}')
    lengths = {}
    ranges = 0
    for name, body in documents.items():
        cites = CITE.findall(body)
        if not cites or len(cites) != len(re.findall(r'`(?:packages|documentation|benchmarking)/[^`\n]+?:L?\d+', body)):
            raise ValueError(f'Missing or malformed citations in {name}')
        for file, start, end in cites:
            if file not in lengths:
                lengths[file] = len((source / file).read_bytes().splitlines())
            if not 1 <= int(start) <= int(end) <= lengths[file]:
                raise ValueError(f'{name} has invalid range {file} {start}-{end}')
            ranges += 1
    print(f'{len(documents)} linked notes, {ranges} ranges in {len(lengths)} source files')
    cases = [json.loads(line) for line in (META / 'evals.jsonl').read_text().splitlines()]
    first = top3 = 0
    for case in cases:
        expected = case['expected_citations']
        for name in expected:
            if name not in documents or not any(name in children.get(route, ())
                                                for route in case['expected_routes']):
                raise ValueError(f'No expected route to {name}')
        results = search(case['query'])
        first += any(n in results[:1] for n in expected)
        top3 += any(n in results[:3] for n in expected)
        if not results or results[0] not in expected:
            print(case['id'], 'expected', expected, 'retrieved', results[:3])
    print(f'{len(cases)} cases, {first} first choice, {top3} in first three')
    if first < 0.8 * len(cases):
        raise SystemExit(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('query', nargs='*')
    parser.add_argument('--check', action='store_true')
    parser.add_argument('--source', type=Path, default=os.getenv('SVELTE_ROOT'))
    args = parser.parse_args()
    routes, documents, children = read_tree()
    search = ranker(documents)
    if args.check:
        if args.source is None:
            parser.error('--check requires --source or SVELTE_ROOT pointing to the pinned Svelte checkout')
        check(args.source, routes, documents, children, search)
    elif args.query:
        results = search(' '.join(args.query))
        if not results:
            raise SystemExit('No matches. Start with README.md.')
        for name in results[:3]:
            print(' → '.join(routes[name]))
        print()
        print(documents[results[0]])
    else:
        parser.print_help()


if __name__ == '__main__':
    main()
