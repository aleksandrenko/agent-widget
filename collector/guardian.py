#!/usr/bin/env python3
"""The CI and e2e gate columns' collector (modules "CI of my repos" and "E2E gates"): reads CI of the
repositories you watch and the e2e gates from GitHub with the gh CLI (no AI, no tokens beyond your gh
login) and writes ~/.agent-widget/guardian.json for the app.

    python3 guardian.py --ci --e2e --repos payhawk/portal,payhawk/public-api
    python3 guardian.py --e2e          only the e2e gates (a module that is off is not fetched)

A repository's CI is its "PR" workflow (pull requests) and its "Main" workflow on the default branch,
the names every Payhawk repo uses; config.json → guardian.ci.repos.<repo> can name other workflows.
Settings come from ~/.agent-widget/config.json → "guardian" (keys "ci" and "e2e"); every key has a default.
"""
import concurrent.futures as cf
import datetime as dt
import json
import os
import re
import subprocess
import sys
import time

HOME = os.path.expanduser('~/.agent-widget')
STATE = os.path.join(HOME, 'guardian.json')
CACHE = os.path.join(HOME, 'guardian-cache.json')

DEFAULTS = dict(
    ci=dict(prWorkflow='PR', mainWorkflow='Main', recentHours=6, greenMinutes=30, repos={}),
    e2e=dict(repo='payhawk/solution', workflow=317564165, titlePrefix='e2eGate:', prodLauncher='cd-scheduler',
             recentHours=3, retryGraceMinutes=10),
)

# Jobs that only report another job's result: never the reason a run is red.
NOT_A_CAUSE = re.compile(r'^(On failure|All checks passed|CI / Required|Notify|Image size report|Check coverage delta)', re.I)
ANSI = re.compile(r'\x1b\[[0-9;]*m')
STAMP = re.compile(r'^\S+Z ', re.M)


def load_config():
    cfg = json.loads(json.dumps(DEFAULTS))
    try:
        for key, value in (json.load(open(os.path.join(HOME, 'config.json'))).get('guardian') or {}).items():
            if isinstance(value, dict) and key in cfg:
                cfg[key].update(value)
    except (OSError, ValueError):
        pass
    return cfg


def gh(path, raw=False, timeout=60):
    out = subprocess.run(['gh', 'api', path], capture_output=True, text=True, timeout=timeout)
    if out.returncode != 0:
        raise RuntimeError(f'gh api {path}: {out.stderr.strip()[:200]}')
    return out.stdout if raw else json.loads(out.stdout)


def now():
    return dt.datetime.now(dt.timezone.utc)


def ts(value):
    return dt.datetime.fromisoformat(value.replace('Z', '+00:00')) if value else None


def iso_ago(hours):
    return (now() - dt.timedelta(hours=hours)).strftime('%Y-%m-%dT%H:%M:%SZ')


def clean(log):
    return ANSI.sub('', STAMP.sub('', log))


# ---------------------------------------------------------------- failure reasons (from the job log)

def reason_from_log(log):
    """One short line saying why a job failed: the TypeScript error, the failing spec, the lint rule, or
    the first ##[error]. Plain text matching, no AI."""
    ts_errors = re.findall(r'^(\S+\.tsx?)[:(](\d+)[:,]\d+\)?:? - error (TS\d+): (.*)$', log, re.M)
    if ts_errors:
        file, line, code, text = ts_errors[0]
        more = f' (+{len(ts_errors) - 1})' if len(ts_errors) > 1 else ''
        return f'compile: {os.path.basename(file)}:{line} {code} {text[:90]}{more}'
    specs = re.findall(r'^\s*FAIL\s+(?:\S+\s+)?((?:src|packages|scripts)/\S+?\.tsx?)\s+>\s+(.*)$', log, re.M)
    if specs:
        names = sorted({os.path.basename(s) for s, _ in specs})
        test = specs[0][1].split(' > ')[-1]
        more = f' (+{len(names) - 1} specs)' if len(names) > 1 else ''
        return f'unit: {names[0]} › {test[:80]}{more}'
    if re.search(r'Unhandled (Rejection|Error)s?\s*\W*$', log, re.M):
        return 'unit: unhandled error after the tests'
    target = re.search(r'make: \*\*\* \[makefile:\d+: ([\w:-]+)\]', log)
    if target:
        lines = [l.strip() for l in log.splitlines() if re.search(r'\berror\b|✖|×', l, re.I) and not l.startswith('##')]
        return f'{target.group(1)}: {lines[0][:110]}' if lines else target.group(1)
    if 'The operation was canceled' in log:
        return 'cancelled'
    errors = [l[9:].strip() for l in log.splitlines() if l.startswith('##[error]') and 'exit code' not in l]
    return errors[0][:120] if errors else 'failed (no reason found in the log)'


def excerpt_from_log(log, limit=40):
    """The lines that show the failure, for the preview and the AI prompt: the TypeScript errors, the
    failing tests with their assertion, or the lines before the first ##[error]."""
    lines = log.splitlines()
    ts_lines = [i for i, l in enumerate(lines) if re.search(r'\.tsx?[:(]\d+[:,]\d+\)?:? - error TS\d+', l)]
    if ts_lines:
        out = []
        for i in ts_lines[:6]:
            out += lines[i:i + 4] + ['']
        return '\n'.join(out[:limit]).strip()
    fails = [i for i, l in enumerate(lines) if re.match(r'^\s*FAIL\s+(?:\S+\s+)?(src|packages|scripts)/', l)]
    if fails:
        out = []
        for i in fails[:3]:
            block = lines[i:i + 18]
            stop = next((k for k, l in enumerate(block[1:], 1) if re.match(r'^\s*(FAIL|⎯{5,}|Test Files)', l)), len(block))
            out += block[:stop] + ['']
        return '\n'.join(out[:limit]).strip()
    first = next((i for i, l in enumerate(lines) if l.startswith('##[error]') and 'exit code' not in l), None)
    if first is None:
        first = next((i for i, l in enumerate(lines) if l.startswith('##[error]')), len(lines))
    # The failing step's own output: after the last step header (and its env listing) before the error.
    step = max((i for i, l in enumerate(lines[:first]) if l.startswith('##[endgroup]')), default=max(0, first - limit))
    block = [l[:300] for l in lines[step + 1:first + 5]
             if l.strip() and not l.startswith(('##[group]', '##[endgroup]')) and not re.match(r'^\s*[A-Z][A-Z0-9_]+: ', l)]
    return '\n'.join(block[-limit:]).strip()


def failed_jobs(repo, run_id, attempt, cache):
    key = f'jobs:{repo}:{run_id}:{attempt}'
    if key not in cache:
        jobs = gh(f'repos/{repo}/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100')['jobs']
        cache[key] = [dict(id=j['id'], name=j['name'], url=j['html_url']) for j in jobs
                      if j['conclusion'] == 'failure' and not NOT_A_CAUSE.search(j['name'])]
    return cache[key]


def job_detail(repo, job, cache):
    """{reason, excerpt} of a failed job, read from its log once."""
    key = f'detail:{job["id"]}'
    if key not in cache:
        try:
            log = clean(gh(f'repos/{repo}/actions/jobs/{job["id"]}/logs', raw=True, timeout=120))
            cache[key] = dict(reason=reason_from_log(log), excerpt=excerpt_from_log(log))
        except Exception as error:  # an expired or huge log: say so instead of nothing
            cache[key] = dict(reason=f'(log unreadable: {str(error)[:60]})', excerpt='')
    return cache[key]


# ---------------------------------------------------------------- CI of the watched repositories

def repo_workflows(repo, cfg, cache):
    """Ids of the repo's PR and Main workflows and its default branch, looked up once a day."""
    key = f'repo:{repo}'
    hit = cache.get(key)
    if hit and time.time() - hit['at'] < 86400:
        return hit
    own = cfg['repos'].get(repo, {})
    names = dict(pr=str(own.get('prWorkflow', cfg['prWorkflow'])), main=str(own.get('mainWorkflow', cfg['mainWorkflow'])))
    workflows = gh(f'repos/{repo}/actions/workflows?per_page=100')['workflows']

    def find(name):
        return next((w['id'] for w in workflows if str(w['id']) == name or w['name'] == name), None)

    info = dict(at=time.time(), pr=find(names['pr']), main=find(names['main']),
                branch=own.get('mainBranch') or gh(f'repos/{repo}')['default_branch'])
    if info['pr'] is None and info['main'] is None:
        raise RuntimeError(f'{repo}: no workflow named {names["pr"]} or {names["main"]}')
    cache[key] = info
    return info


def ci_repo(repo, cfg, cache):
    wf = repo_workflows(repo, cfg, cache)
    runs = {}
    queries = []
    if wf['pr']:
        queries += [(wf['pr'], 'status=in_progress'), (wf['pr'], 'status=queued'),
                    (wf['pr'], f'created=>={iso_ago(cfg["recentHours"])}')]
    if wf['main']:
        queries.append((wf['main'], f'branch={wf["branch"]}&per_page=20'))
    for workflow, query in queries:
        sep = '&' if 'per_page' in query else '&per_page=100&'
        for run in gh(f'repos/{repo}/actions/workflows/{workflow}/runs?{query}{sep}'.rstrip('&'))['workflow_runs']:
            runs[run['id']] = run

    def is_main(run):
        return run['head_branch'] == wf['branch'] and run['event'] == 'push'

    newest = {}  # one row per branch: its newest run (a new push supersedes the older run)
    for run in runs.values():
        if run['conclusion'] in ('cancelled', 'skipped'):
            continue
        key = run['head_branch']
        if key not in newest or run['created_at'] > newest[key]['created_at']:
            newest[key] = run

    rows, green_cutoff = [], now() - dt.timedelta(minutes=cfg['greenMinutes'])
    for run in newest.values():
        main = is_main(run)
        if run['status'] != 'completed':
            state = 'queued' if run['status'] in ('queued', 'waiting', 'pending', 'requested') else 'running'
        elif run['conclusion'] == 'success':
            if ts(run['updated_at']) < green_cutoff and not main:
                continue
            state = 'passed'
        else:
            state = 'failed'
        prs = [p['number'] for p in run.get('pull_requests') or []]
        rows.append(dict(
            id=run['id'], repo=repo, state=state, main=main, mainBranch=wf['branch'],
            title=run['display_title'], branch=run['head_branch'], author=(run.get('actor') or {}).get('login', ''),
            pr=prs[0] if prs else None, sha=run['head_sha'], workflow=run['name'],
            url=run['html_url'], prUrl=f'https://github.com/{repo}/pull/{prs[0]}' if prs else None,
            started=run.get('run_started_at') or run['created_at'], updated=run['updated_at'], attempt=run['run_attempt'],
        ))

    def details(run_id, attempt):
        jobs = failed_jobs(repo, run_id, attempt, cache)
        return [dict(name=j['name'], url=j['url'], **job_detail(repo, j, cache)) for j in jobs[:3]]

    # The default branch while a run is going: the last finished result says whether it is red right now.
    main_row = next((r for r in rows if r['main']), None)
    if main_row and main_row['state'] in ('running', 'queued'):
        done = sorted((r for r in runs.values() if is_main(r) and r['status'] == 'completed'
                       and r['conclusion'] in ('success', 'failure')), key=lambda r: r['created_at'])
        if done and done[-1]['conclusion'] == 'failure':
            jobs = details(done[-1]['id'], done[-1]['run_attempt'])
            main_row['lastFailed'] = jobs[0]['reason'] if jobs else 'failed'
            main_row['lastUrl'] = jobs[0]['url'] if jobs else done[-1]['html_url']
            main_row['jobs'] = jobs

    for row in rows:
        if row['state'] == 'failed':
            row['jobs'] = details(row['id'], row['attempt'])
            row['reason'] = row['jobs'][0]['reason'] if row['jobs'] else 'failed (no failed job found)'
            if row['jobs']:
                row['url'] = row['jobs'][0]['url']
    return rows


def ci_watch(cfg, cache, repos):
    rows, errors = [], []
    with cf.ThreadPoolExecutor(4) as pool:
        futures = {pool.submit(ci_repo, repo, cfg, cache): repo for repo in repos}
        for future in cf.as_completed(futures):
            try:
                rows += future.result()
            except Exception as error:  # one repo failing never blanks the others
                errors.append(f'{futures[future]}: {str(error)[:150]}')
    order = {'failed': 0, 'running': 1, 'queued': 2, 'passed': 3}
    # Default branches first, then by state, the newest first inside each state.
    rows.sort(key=lambda r: (not r['main'], order[r['state']], -ts(r['started']).timestamp()))
    counts = {s: sum(1 for r in rows if r['state'] == s) for s in order}
    if errors and not rows:
        raise RuntimeError('; '.join(errors))
    return dict(rows=rows, counts=counts, repos=repos, error='; '.join(errors) or None)


# ---------------------------------------------------------------- e2e gates

TITLE = re.compile(r'^e2eGate:([^:]+):([0-9a-f]+):([0-9a-f]+)(?:#(\w+))?$')
SUITE_JOB = re.compile(r'Run ([\w-]+) E2E Tests$')


def gate_jobs(repo, run, cache):
    """Suites (total, done, failed) and who launched the run. Finished runs are cached for good."""
    key = f'gate:{run["id"]}:{run["run_attempt"]}'
    if key in cache and 'failedJobs' in cache[key] and run['status'] == 'completed':
        return cache[key]
    jobs = gh(f'repos/{repo}/actions/runs/{run["id"]}/attempts/{run["run_attempt"]}/jobs?per_page=100')['jobs']
    launcher = ''
    for job in jobs:
        m = re.match(r'Correlate marker \(launched by (.+)\)', job['name'])
        if m:
            launcher = m.group(1)
    suites = [(SUITE_JOB.search(j['name']).group(1), j) for j in jobs if SUITE_JOB.search(j['name'])]
    info = dict(launcher=launcher, total=len(suites),
                done=sum(1 for _, j in suites if j['status'] == 'completed'),
                failed=[s for s, j in suites if j['conclusion'] == 'failure'],
                failedJobs={s: dict(id=j['id'], url=j['html_url']) for s, j in suites if j['conclusion'] == 'failure'})
    if run['status'] == 'completed':
        cache[key] = info
    return info


def suite_failures(repo, job, cache):
    """The tests that failed in an e2e suite job and their first error line, read from its log once."""
    key = f'suite:{job["id"]}'
    if key in cache:
        return cache[key]
    try:
        log = clean(gh(f'repos/{repo}/actions/jobs/{job["id"]}/logs', raw=True, timeout=120))
    except Exception as error:
        return dict(tests=[], summary=f'(log unreadable: {str(error)[:60]})')
    lines = log.splitlines()
    tests, seen = [], set()
    for i, line in enumerate(lines):
        m = re.match(r'^\s+\d+\) \[\w+\] › (.+?)\s*$', line)
        if not m or m.group(1) in seen:
            continue
        seen.add(m.group(1))
        error = next((l.strip() for l in lines[i + 1:i + 12] if re.match(r'^\s*(Error|TimeoutError|expect)', l.strip())), '')
        tests.append(dict(test=m.group(1), error=error[:300]))
    # The API suites (mocha) log each failed test as a JSON line instead.
    for line in lines:
        if not tests or len(tests) < 12:
            if line.startswith('{') and '"status":"failed"' in line:
                try:
                    entry = json.loads(line)
                except ValueError:
                    continue
                if entry.get('test') and entry['test'] not in seen:
                    seen.add(entry['test'])
                    kind = (entry.get('thrownValue') or {}).get('name') or 'Error'
                    tests.append(dict(test=entry['test'], error=f'{kind}: {entry.get("message", "")}'[:300]))
    hard = re.search(r'HARD FAILURES \(failed all retries\): (\d+)', log)
    timeout = re.search(r'Error: (Timed out waiting \d+s for the test suite to run)', log)
    summary = ', '.join(x for x in [f'{hard.group(1)} hard failures' if hard else '',
                                    timeout.group(1) if timeout else ''] if x)
    if not tests and not summary:
        errors = [l[9:].strip() for l in lines if l.startswith('##[error]') and 'exit code' not in l]
        summary = errors[0][:200] if errors else 'failed (no test failures found in the log)'
    cache[key] = dict(tests=tests[:12], summary=summary)
    return cache[key]


def e2e_watch(cfg, cache):
    repo = cfg['repo']
    since = iso_ago(cfg['recentHours'])
    runs = []
    for page in (1, 2, 3):
        batch = gh(f'repos/{repo}/actions/workflows/{cfg["workflow"]}/runs?per_page=100&page={page}&created=>={since}')['workflow_runs']
        runs += batch
        if len(batch) < 100:
            break
    launches = {}
    for run in runs:
        m = TITLE.match(run['display_title'])
        if not m or run['conclusion'] in ('cancelled', 'skipped'):
            continue
        suite, launch, _, retry = m.groups()
        run['_suite'], run['_retry'] = suite, retry
        launches.setdefault(launch, []).append(run)

    with cf.ThreadPoolExecutor(6) as pool:
        all_runs = [r for rs in launches.values() for r in rs]
        infos = dict(zip([r['id'] for r in all_runs], pool.map(lambda r: gate_jobs(repo, r, cache), all_runs)))

    grace = dt.timedelta(minutes=cfg['retryGraceMinutes'])
    rows = []
    for launch, rs in launches.items():
        rs.sort(key=lambda r: r['created_at'])
        first, last = rs[0], rs[-1]
        launcher = next((infos[r['id']]['launcher'] for r in rs if infos[r['id']]['launcher']), '')
        active = [r for r in rs if r['status'] != 'completed']
        main = next((r for r in reversed(rs) if r['_suite'] == 'all'), first)
        info = infos[main['id']]
        # Suites failing now: their newest failure, unless a later retry of that suite passed.
        latest = {}
        for r in rs:
            for s in infos[r['id']]['failed']:
                latest[s] = infos[r['id']]['failedJobs'][s]
            if r['_suite'] != 'all' and r['status'] == 'completed' and r['conclusion'] == 'success':
                latest.pop(r['_suite'], None)
        if any(r['_suite'] == 'all' and r['conclusion'] == 'success' for r in rs if r['created_at'] >= main['created_at']):
            latest = {}
        failing = sorted(latest)
        if active:
            state = 'warning' if failing else 'running'
        elif last['conclusion'] == 'success' or not failing and last['conclusion'] != 'failure':
            state = 'passed'
        elif now() - ts(last['updated_at']) < grace:
            state = 'warning'  # the engine usually re-runs the failed suites within a few minutes
        else:
            state = 'failed'
        url = latest[failing[0]]['url'] if failing and state == 'failed' else (active or [last])[-1]['html_url']
        rows.append(dict(
            launch=launch, state=state, prod=launcher == cfg['prodLauncher'], launcher=launcher,
            title=main['display_title'], started=first['created_at'], updated=max(r['updated_at'] for r in rs),
            suites=info['total'], done=info['done'], failing=failing, retries=len(rs) - 1,
            running=[r['_suite'] + (f'#{r["_retry"]}' if r['_retry'] else '') for r in active], url=url,
            runUrl=(active or [last])[-1]['html_url'], _latest=latest,
        ))

    # A prod launch that a newer prod launch replaced is history, not a red that needs you.
    prods = sorted((r for r in rows if r['prod']), key=lambda r: r['started'])
    for old in prods[:-1]:
        if old['state'] in ('failed', 'warning'):
            old['state'] = 'superseded'

    # What failed, for the preview: only rows that are orange or red now.
    def explain(row):
        latest = row.pop('_latest')
        if row['state'] in ('failed', 'warning'):
            row['suiteDetails'] = [dict(suite=s, url=latest[s]['url'], **suite_failures(repo, latest[s], cache))
                                   for s in row['failing'][:8]]
        return row

    with cf.ThreadPoolExecutor(6) as pool:
        rows = list(pool.map(explain, rows))
    order = {'failed': 0, 'warning': 1, 'running': 2, 'passed': 3, 'superseded': 4}
    rows.sort(key=lambda r: (not (r['prod'] and r['state'] != 'superseded'), order[r['state']], -ts(r['started']).timestamp()))
    counts = {s: sum(1 for r in rows if r['state'] == s) for s in order}
    return dict(rows=rows, counts=counts)


# ---------------------------------------------------------------- main

def main(argv):
    args = argv[1:]
    repos = []
    if '--repos' in args:
        i = args.index('--repos')
        repos = [r.strip() for r in (args[i + 1] if i + 1 < len(args) else '').split(',') if r.strip()]
        del args[i:i + 2]
    want = {a.lstrip('-') for a in args} or {'ci', 'e2e'}
    os.makedirs(HOME, exist_ok=True)
    cfg = load_config()
    try:
        cache = json.load(open(CACHE))
    except (OSError, ValueError):
        cache = {}
    try:
        state = json.load(open(STATE))
    except (OSError, ValueError):
        state = {}
    watches = dict(ci=lambda: ci_watch(cfg['ci'], cache, repos or ['payhawk/portal']),
                   e2e=lambda: e2e_watch(cfg['e2e'], cache))
    for name, watch in watches.items():
        if name not in want:
            state.pop(name, None)  # a stopped watcher shows nothing stale
            continue
        started = time.time()
        try:
            result = watch()
            result.setdefault('error', None)
            result.update(at=now().isoformat(), seconds=round(time.time() - started, 1))
        except Exception as error:  # keep the last good rows and say what went wrong
            result = dict(state.get(name) or dict(rows=[], counts={}))
            result.update(error=str(error)[:300], at=now().isoformat())
        state[name] = result
    if len(cache) > 4000:  # finished runs only: old entries are never read again
        cache = dict(list(cache.items())[-2000:])
    json.dump(cache, open(CACHE + '.tmp', 'w'))
    os.replace(CACHE + '.tmp', CACHE)
    json.dump(state, open(STATE + '.tmp', 'w'), indent=1)
    os.replace(STATE + '.tmp', STATE)


if __name__ == '__main__':
    main(sys.argv)
