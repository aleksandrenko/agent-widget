#!/usr/bin/env python3
"""The support channel module's collector: reads one Slack channel (its messages of the last days and
their threads) with your Slack user token from the keychain (entry slack_user_token, made by
setup-slack-token.sh) and writes ~/.agent-widget/support.json for the app. No AI.

    python3 support.py --channel support-portal
    python3 support.py --channel https://payhawk.slack.com/archives/C0123ABC

The channel is a name (with or without #), a channel id or a link to it. Threads are read again only when
their newest reply changed; names of people are cached in ~/.agent-widget/support-cache.json.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import time
import urllib.parse
import urllib.request

HOME = os.path.expanduser('~/.agent-widget')
STATE = os.path.join(HOME, 'support.json')
CACHE = os.path.join(HOME, 'support-cache.json')
DAYS = 3
LIMIT = 40
SKIPPED_SUBTYPES = {'channel_join', 'channel_leave', 'channel_topic', 'channel_purpose', 'channel_name',
                    'pinned_item', 'unpinned_item', 'reminder_add', 'bot_add', 'bot_remove'}


class SlackError(RuntimeError):
    pass


def token():
    out = subprocess.run(['security', 'find-generic-password', '-s', 'slack_user_token', '-w'], capture_output=True, text=True)
    return out.stdout.strip() if out.returncode == 0 else ''


def call(tok, method, **params):
    query = urllib.parse.urlencode({k: v for k, v in params.items() if v is not None})
    request = urllib.request.Request(f'https://slack.com/api/{method}?{query}', headers={'Authorization': f'Bearer {tok}'})
    for attempt in range(3):
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                answer = json.loads(response.read())
        except urllib.error.HTTPError as e:
            if e.code == 429 and attempt < 2:
                time.sleep(int(e.headers.get('Retry-After', '2')))
                continue
            raise SlackError(f'{method}: HTTP {e.code}')
        if answer.get('ok'):
            return answer
        raise SlackError(f"{method}: {answer.get('error', '?')}" + (f" (needs {answer['needed']})" if answer.get('needed') else ''))
    raise SlackError(f'{method}: rate limited')


def load_cache():
    try:
        return json.load(open(CACHE))
    except (OSError, ValueError):
        return {}


def channel_id(text):
    """'C0123ABC', a link with /archives/C0123ABC, or None for a name."""
    match = re.search(r'/archives/([CG][A-Z0-9]+)', text) or re.fullmatch(r'([CG][A-Z0-9]{6,})', text.strip())
    return match.group(1) if match else None


def resolve(tok, text, cache):
    """The channel's id and name, cached per what was typed."""
    if cache.get('channelInput') == text and cache.get('channelId'):
        return cache['channelId'], cache['channelName']
    cid = channel_id(text)
    if cid:
        info = call(tok, 'conversations.info', channel=cid)['channel']
        return cid, info.get('name', cid)
    name = text.strip().lstrip('#').lower()
    cursor = None
    while True:
        page = call(tok, 'users.conversations', types='public_channel,private_channel', exclude_archived='true', limit=1000, cursor=cursor)
        for channel in page.get('channels', []):
            if channel.get('name', '').lower() == name:
                return channel['id'], channel['name']
        cursor = (page.get('response_metadata') or {}).get('next_cursor')
        if not cursor:
            break
    raise SlackError(f'#{name}: not found among the channels you are in (join it in Slack first)')


def user_name(tok, uid, cache):
    users = cache.setdefault('users', {})
    if uid not in users:
        try:
            user = call(tok, 'users.info', user=uid)['user']
            profile = user.get('profile') or {}
            users[uid] = profile.get('display_name') or profile.get('real_name') or user.get('name') or uid
        except SlackError:
            users[uid] = uid
    return users[uid]


def author(tok, message, cache):
    if message.get('user'):
        return user_name(tok, message['user'], cache)
    return (message.get('bot_profile') or {}).get('name') or message.get('username') or 'bot'


def plain(tok, text, cache):
    """Slack's markup as plain text: <@U1> → @name, <#C1|x> → #x, <url|label> → label (url), entities."""
    text = re.sub(r'<@([UW][A-Z0-9]+)(?:\|[^>]*)?>', lambda m: '@' + user_name(tok, m.group(1), cache), text or '')
    text = re.sub(r'<#[CG][A-Z0-9]+\|([^>]*)>', r'#\1', text)
    text = re.sub(r'<!subteam\^[A-Z0-9]+\|?([^>]*)>', r'\1', text)
    text = re.sub(r'<!(here|channel|everyone)[^>]*>', r'@\1', text)
    text = re.sub(r'<(https?://[^|>]+)\|([^>]+)>', r'\2 (\1)', text)
    text = re.sub(r'<(https?://[^>]+)>', r'\1', text)
    return text.replace('&lt;', '<').replace('&gt;', '>').replace('&amp;', '&')


def link(team_url, cid, ts, thread=None):
    url = f"{team_url.rstrip('/')}/archives/{cid}/p{ts.replace('.', '')}"
    return url + (f'?thread_ts={thread}&cid={cid}' if thread and thread != ts else '')


def entry(tok, message, cache, me, team_url, cid, thread=None):
    files = [f.get('name') or f.get('title') or 'file' for f in message.get('files') or []]
    return dict(ts=message['ts'], user=message.get('user') or '', name=author(tok, message, cache),
                mine=message.get('user') == me, text=plain(tok, message.get('text', ''), cache), files=files,
                url=link(team_url, cid, message['ts'], thread), edited=bool(message.get('edited')))


def collect(channel_text):
    tok = token()
    if not tok:
        return dict(error='no-token')
    cache = load_cache()
    auth = call(tok, 'auth.test')
    me, team_url = auth.get('user_id'), auth.get('url', 'https://slack.com/')
    cid, cname = resolve(tok, channel_text, cache)
    cache.update(channelInput=channel_text, channelId=cid, channelName=cname)
    history = call(tok, 'conversations.history', channel=cid, oldest=f'{time.time() - DAYS * 86400:.6f}', limit=LIMIT)
    threads = cache.setdefault('threads', {})
    if threads and cache.get('threadsChannel') != cid:
        threads.clear()
    cache['threadsChannel'] = cid
    messages = []
    for message in history.get('messages', []):
        if message.get('subtype') in SKIPPED_SUBTYPES:
            continue
        item = entry(tok, message, cache, me, team_url, cid)
        count = message.get('reply_count') or 0
        item['replyCount'] = count
        replies = []
        if count:
            known = threads.get(message['ts'])
            if known and known.get('latest') == message.get('latest_reply'):
                replies = known['replies']
            else:
                answer = call(tok, 'conversations.replies', channel=cid, ts=message['ts'], limit=200)
                replies = [entry(tok, r, cache, me, team_url, cid, thread=message['ts'])
                           for r in answer.get('messages', [])[1:] if r.get('subtype') not in SKIPPED_SUBTYPES]
                threads[message['ts']] = dict(latest=message.get('latest_reply'), replies=replies)
        item['replies'] = replies
        messages.append(item)
    live = {m['ts'] for m in messages}
    for ts in [t for t in threads if t not in live]:
        del threads[ts]
    json.dump(cache, open(CACHE, 'w'))
    return dict(channel=dict(id=cid, name=cname), me=me, messages=messages)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--channel', required=True)
    args = parser.parse_args()
    os.makedirs(HOME, exist_ok=True)
    try:
        state = collect(args.channel)
    except SlackError as e:
        state = dict(error=str(e))
    except Exception as e:  # noqa: BLE001 — anything else still reaches the panel as a line
        state = dict(error=f'{type(e).__name__}: {e}'[:300])
    state['at'] = time.time()
    if state.get('error'):
        print(f"support: {state['error']}", file=sys.stderr)
        try:  # keep the last messages on screen when one fetch fails
            previous = json.load(open(STATE))
            state = dict(previous, error=state['error'], at=state['at'])
        except (OSError, ValueError):
            pass
    tmp = STATE + '.tmp'
    json.dump(state, open(tmp, 'w'), ensure_ascii=False)
    os.replace(tmp, STATE)


if __name__ == '__main__':
    main()
