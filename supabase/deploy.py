#!/usr/bin/env python3
"""Supabase Management API helper for the lesson-booking app.

Token is read from the environment (SUPABASE_ACCESS_TOKEN) — never printed.
Usage:
  python3 deploy.py list
  python3 deploy.py sql <ref> <sql_file>
  python3 deploy.py keys <ref>            # prints anon key (public), hides service_role
  python3 deploy.py config <ref>          # writes SUPABASE_URL / anon key / DB_EDITOR_URL into app-core.js
  python3 deploy.py bucket <ref> [name]   # create public storage bucket
  python3 deploy.py upload <ref> [name]   # upload index.html, admin.html, app-core.js
  python3 deploy.py verify <ref>          # smoke-test REST RPCs with the anon key
"""
import json, os, re, sys, urllib.request, urllib.error

API = 'https://api.supabase.com/v1'
TOKEN = os.environ.get('SUPABASE_ACCESS_TOKEN', '').strip()
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def req(method, url, body=None, headers=None, raw=False, timeout=90):
    h = dict(headers or {})
    data = None
    if body is not None:
        if isinstance(body, (dict, list)):
            data = json.dumps(body).encode('utf-8')
            h.setdefault('Content-Type', 'application/json')
        else:
            data = body if isinstance(body, bytes) else body.encode('utf-8')
    r = urllib.request.Request(url, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=timeout) as resp:
            payload = resp.read()
            return resp.status, dict(resp.headers), (payload if raw else payload.decode('utf-8', 'replace'))
    except urllib.error.HTTPError as e:
        payload = e.read()
        return e.code, dict(e.headers), (payload if raw else payload.decode('utf-8', 'replace'))


def mgmt(method, path, body=None):
    if not TOKEN:
        sys.exit('SUPABASE_ACCESS_TOKEN is not set')
    st, hd, tx = req(method, API + path, body, {'Authorization': 'Bearer ' + TOKEN})
    try:
        js = json.loads(tx) if tx else None
    except Exception:
        js = None
    return st, js, tx


def find_project(ref):
    st, js, tx = mgmt('GET', '/projects')
    if st >= 400:
        sys.exit(f'list projects failed: {st} {tx[:300]}')
    for p in js or []:
        if p.get('id') == ref or p.get('ref') == ref or p.get('name') == ref:
            return p
    sys.exit('project not found: ' + ref)


def split_sql(sql):
    """Split SQL into statements, respecting $$..$$ dollar-quoted bodies and single quotes."""
    out, buf, i, n = [], [], 0, len(sql)
    in_s = in_d = False
    tag = ''
    while i < n:
        ch = sql[i]
        if in_d:
            buf.append(ch)
            if sql.startswith(tag, i):
                buf.append(sql[i:i + len(tag)][1:])
                i += len(tag)
                in_d = False
                continue
            i += 1
            continue
        if in_s:
            buf.append(ch)
            if ch == "'":
                if i + 1 < n and sql[i + 1] == "'":
                    buf.append("'"); i += 2; continue
                in_s = False
            i += 1
            continue
        if ch == '-' and sql.startswith('--', i):
            j = sql.find('\n', i)
            if j < 0: break
            buf.append(sql[i:j + 1]); i = j + 1; continue
        if ch == '$':
            m = re.match(r'\$[A-Za-z_]*\$', sql[i:])
            if m:
                tag = m.group(0)
                buf.append(tag); i += len(tag); in_d = True; continue
        if ch == "'":
            in_s = True; buf.append(ch); i += 1; continue
        if ch == ';':
            buf.append(ch)
            stmt = ''.join(buf).strip()
            if stmt and re.sub(r'--[^\n]*', '', stmt).strip(' ;\n\t') != '':
                out.append(stmt)
            buf = []
            i += 1
            continue
        buf.append(ch); i += 1
    tail = ''.join(buf).strip()
    if tail and re.sub(r'--[^\n]*', '', tail).strip(' ;\n\t') != '':
        out.append(tail)
    return out


def run_sql(ref, sql):
    st, js, tx = mgmt('POST', f'/projects/{ref}/database/query', {'query': sql})
    if st < 400:
        return True, tx
    # fallback: statement by statement
    last = tx
    for i, stmt in enumerate(split_sql(sql)):
        s2, j2, t2 = mgmt('POST', f'/projects/{ref}/database/query', {'query': stmt})
        if s2 >= 400:
            return False, f'statement #{i + 1}: {t2[:500]}'
    return True, 'ok (split)'


def get_keys(ref):
    st, js, tx = mgmt('GET', f'/projects/{ref}/api-keys')
    if st >= 400:
        sys.exit(f'api-keys failed: {st} {tx[:300]}')
    anon = svc = None
    for k in js or []:
        nm = (k.get('name') or '').lower()
        if nm == 'anon':
            anon = k.get('api_key')
        elif nm == 'service_role':
            svc = k.get('api_key')
    return anon, svc


def get_url(ref):
    p = find_project(ref)
    url = 'https://' + (p.get('id') or ref) + '.supabase.co'
    return url, p


def cmd_list():
    st, js, tx = mgmt('GET', '/projects')
    print(st)
    for p in js or []:
        print(json.dumps({k: p.get(k) for k in ('id', 'name', 'region', 'status', 'created_at')}, ensure_ascii=False))


def cmd_sql(ref, path):
    sql = open(path, encoding='utf-8').read()
    ok, msg = run_sql(ref, sql)
    print('SQL', 'OK' if ok else 'FAIL', msg[:800] if not ok else '')


def cmd_keys(ref):
    anon, svc = get_keys(ref)
    print('anon:', anon)
    print('service_role present:', bool(svc))


def cmd_config(ref):
    anon, _ = get_keys(ref)
    url, p = get_url(ref)
    if not anon:
        sys.exit('no anon key')
    f = os.path.join(ROOT, 'app-core.js')
    s = open(f, encoding='utf-8').read()
    s = re.sub(r"var SUPABASE_URL = global\.SUPABASE_URL \|\| '[^']*';",
               f"var SUPABASE_URL = global.SUPABASE_URL || '{url}';", s)
    s = re.sub(r"var SUPABASE_ANON_KEY = global\.SUPABASE_ANON_KEY \|\| '[^']*';",
               f"var SUPABASE_ANON_KEY = global.SUPABASE_ANON_KEY || '{anon}';", s)
    s = re.sub(r"var DB_EDITOR_URL = global\.DB_EDITOR_URL \|\| '[^']*';",
               f"var DB_EDITOR_URL = global.DB_EDITOR_URL || 'https://supabase.com/dashboard/project/{p.get('id') or ref}/editor';", s)
    open(f, 'w', encoding='utf-8').write(s)
    print('config written:', url)


def cmd_bucket(ref, name='lesson-booking'):
    url, _ = get_url(ref)
    _, svc = get_keys(ref)
    h = {'Authorization': 'Bearer ' + svc, 'apikey': svc, 'Content-Type': 'application/json'}
    st, hd, tx = req('POST', url + '/storage/v1/bucket', {'id': name, 'name': name, 'public': True, 'file_size_limit': 5242880}, h)
    print('create bucket', st, tx[:300])
    if st >= 400 and 'already' not in tx.lower() and 'exists' not in tx.lower():
        st2, hd2, tx2 = req('PUT', url + '/storage/v1/bucket/' + name, {'public': True}, h)
        print('update bucket', st2, tx2[:300])


def cmd_upload(ref, name='lesson-booking'):
    url, _ = get_url(ref)
    _, svc = get_keys(ref)
    h = {'Authorization': 'Bearer ' + svc, 'apikey': svc, 'x-upsert': 'true'}
    files = {'index.html': 'text/html; charset=utf-8', 'admin.html': 'text/html; charset=utf-8', 'app-core.js': 'application/javascript; charset=utf-8'}
    for fn, ctype in files.items():
        data = open(os.path.join(ROOT, fn), 'rb').read()
        hh = dict(h); hh['Content-Type'] = ctype
        st, hd, tx = req('POST', f'{url}/storage/v1/object/{name}/{fn}', data, hh)
        print('upload', fn, st, tx[:200])
    print('member url:', f'{url}/storage/v1/object/public/{name}/index.html')
    print('admin url :', f'{url}/storage/v1/object/public/{name}/index.html?mode=admin')


def cmd_func(ref, slug, file_path):
    import uuid
    boundary = '----pickle' + uuid.uuid4().hex
    meta = json.dumps({'entrypoint_path': os.path.basename(file_path), 'name': slug, 'verify_jwt': False})
    content = open(file_path, 'rb').read()
    parts = []
    parts.append(f'--{boundary}\r\nContent-Disposition: form-data; name="metadata"\r\nContent-Type: application/json\r\n\r\n{meta}\r\n'.encode())
    parts.append(f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="{os.path.basename(file_path)}"\r\nContent-Type: application/typescript\r\n\r\n'.encode() + content + b'\r\n')
    parts.append(f'--{boundary}--\r\n'.encode())
    body = b''.join(parts)
    st, hd, tx = req('POST', API + f'/projects/{ref}/functions/deploy?slug={slug}', body,
                     {'Authorization': 'Bearer ' + TOKEN, 'Content-Type': 'multipart/form-data; boundary=' + boundary}, timeout=180)
    print('deploy', st, tx[:600])


def rpc(url, anon, name, args):
    st, hd, tx = req('POST', f'{url}/rest/v1/rpc/{name}', args,
                     {'apikey': anon, 'Authorization': 'Bearer ' + anon, 'Content-Type': 'application/json'})
    return st, tx


def cmd_verify(ref):
    url, _ = get_url(ref)
    anon, _ = get_keys(ref)
    for name, args in [('member_week', {'p_week_start': ''}),
                       ('admin_get_data', {'p_pin': '0000', 'p_week_start': ''}),
                       ('get_my_bookings', {'p_payload': {'name': '테스트', 'last4': '1234'}})]:
        st, tx = rpc(url, anon, name, args)
        print(name, st, tx[:200])


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    c = sys.argv[1]
    if c == 'list':
        cmd_list()
    elif c == 'sql':
        cmd_sql(sys.argv[2], sys.argv[3])
    elif c == 'keys':
        cmd_keys(sys.argv[2])
    elif c == 'config':
        cmd_config(sys.argv[2])
    elif c == 'bucket':
        cmd_bucket(sys.argv[2], *(sys.argv[3:4] or []))
    elif c == 'upload':
        cmd_upload(sys.argv[2], *(sys.argv[3:4] or []))
    elif c == 'verify':
        cmd_verify(sys.argv[2])
    elif c == 'func':
        cmd_func(sys.argv[2], sys.argv[3], sys.argv[4])
    elif c == 'reset':
        ok, msg = run_sql(sys.argv[2], 'truncate table public.bookings, public.cancellations, public.blocked_slots restart identity;')
        print('reset', 'OK' if ok else 'FAIL', msg[:300])
    else:
        sys.exit(__doc__)
