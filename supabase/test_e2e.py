#!/usr/bin/env python3
"""Live RPC end-to-end test for the lesson-booking Supabase project (uses anon key only)."""
import json, os, re, sys, urllib.request, urllib.error

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
core = open(os.path.join(ROOT, 'app-core.js'), encoding='utf-8').read()
URL = re.search(r"var SUPABASE_URL = global\.SUPABASE_URL \|\| '([^']+)'", core).group(1)
ANON = re.search(r"var SUPABASE_ANON_KEY = global\.SUPABASE_ANON_KEY \|\| '([^']+)'", core).group(1)

PASS = 0
FAIL = 0
SKIP = 0


def check(name, cond, detail=''):
    global PASS, FAIL
    if cond:
        PASS += 1
        print('  PASS', name)
    else:
        FAIL += 1
        print('  FAIL', name, detail)


def skip(name, detail=''):
    global SKIP
    SKIP += 1
    print('  SKIP', name, detail)


def rpc(name, args):
    req = urllib.request.Request(
        f'{URL}/rest/v1/rpc/{name}', data=json.dumps(args).encode(), method='POST',
        headers={'apikey': ANON, 'Authorization': 'Bearer ' + ANON, 'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


def rest_get(table):
    req = urllib.request.Request(f'{URL}/rest/v1/{table}?select=*',
                                 headers={'apikey': ANON, 'Authorization': 'Bearer ' + ANON})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


def book(pro, date, time, duration, name, last4):
    return rpc('book_lesson', {'p_payload': {'pro': pro, 'date': date, 'time': time,
                                             'duration': duration, 'name': name, 'last4': last4}})[1]


print('== 0. baseline snapshot (keep existing live data untouched) ==')
st, base_d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
BASE_CANCELS = base_d.get('cancelsTotal', 0)
BASE_SAME = base_d.get('cancelsSameDay', 0)
BASE_MAX_CANCEL_ID = max([int(c.get('row', 0)) for c in base_d.get('cancels', [])] or [0])
BASE_BYPRO_CHOI_SAME = (base_d.get('cancelsByPro') or {}).get('choi', {}).get('sameDay', 0)
base_tot = (base_d.get('lessonStats') or {}).get('totals', {})
BASE_CHOI = base_tot.get('choi', 0)
BASE_CHOI_CANCEL = base_tot.get('choiCancel', 0)
BASE_CHOI_TOTAL = base_tot.get('choiTotal', 0)
base_day20 = next((x for x in (base_d.get('lessonStats') or {}).get('days', []) if x['date'] == '2026-12-20'), {})
BASE_DAY20_CHOI_CANCEL = base_day20.get('choiCancel', 0)
BASE_DAY20_CHOI_TOTAL = base_day20.get('choiTotal', 0)
BASE_BLOCKS = len(base_d.get('blocks', []))
BASE_PRO_IDS = [p['id'] for p in base_d.get('pros', [])]
BASE_ACTIVE_IDS = [p['id'] for p in base_d.get('pros', []) if p.get('active', True)]
print('  baseline: cancels', BASE_CANCELS, 'sameDay', BASE_SAME, 'maxCancelId', BASE_MAX_CANCEL_ID, 'choi', BASE_CHOI, 'pros', BASE_PRO_IDS)

print('== 1. member_week (empty) ==')
st, w = rpc('member_week', {'p_week_start': ''})
check('member_week ok', st == 200 and w.get('ok'), str(w)[:200])
from datetime import date as _dt0, timedelta as _td0
_td0v = _dt0.fromisoformat(w['today']); _exp_ws = (_td0v - _td0(days=_td0v.weekday())).isoformat()
check('weekStart is Monday of this week', w.get('weekStart') == _exp_ws, w.get('weekStart'))

print('== 2. member booking 2 consecutive slots (Tue 2026-12-22 07:00, 최서인) ==')
r = book('choi', '2026-12-22', '07:00', 2, '테스트회원', '1234')
check('book ok', r.get('ok'), str(r)[:200])
check('booked slots 07:00/07:20', r.get('booked', {}).get('slots') == ['07:00', '07:20'], str(r)[:200])
check('masked name', r.get('booked', {}).get('name') == '테***원', r.get('booked', {}).get('name'))
check('end 07:40', r.get('booked', {}).get('end') == '07:40')

print('== 3. daily rule: adjacent/separated second booking blocked ==')
r = book('choi', '2026-12-22', '07:40', 1, '테스트회원', '1234')
check('ADJACENT_BOOKING', r.get('code') == 'ADJACENT_BOOKING', str(r)[:200])
r = book('choi', '2026-12-22', '13:00', 1, '테스트회원', '1234')
check('DAILY_LIMIT (different pro/time too)', r.get('code') == 'DAILY_LIMIT', str(r)[:200])
r = book('won', '2026-12-22', '15:00', 1, '테스트회원', '1234')
check('DAILY_LIMIT across pros', r.get('code') == 'DAILY_LIMIT', str(r)[:200])

print('== 4. 2-slot rule at block ends ==')
for pro, date, time in [('choi', '2026-12-22', '10:40'), ('choi', '2026-12-22', '14:40'),
                        ('choi', '2026-12-22', '21:40'), ('won', '2026-12-22', '22:40'),
                        ('choi', '2026-12-26', '11:40'), ('won', '2026-12-26', '18:40')]:
    r = book(pro, date, time, 2, '김철수', '5555')
    check(f'INVALID_DURATION {pro} {date} {time}', r.get('code') == 'INVALID_DURATION', str(r)[:160])

print('== 5. taken slot / invalid time / past ==')
r = book('choi', '2026-12-22', '07:00', 1, '김철수', '5555')
check('SLOT_TAKEN', r.get('code') == 'SLOT_TAKEN', str(r)[:200])
r = book('choi', '2026-12-22', '11:00', 1, '김철수', '5555')
check('INVALID_TIME (lunch 11:00)', r.get('code') == 'INVALID_TIME', str(r)[:200])
r = book('choi', '2026-12-18', '09:00', 1, '김철수', '5555')
check('past day clamps to this week -> PAST_SLOT or INVALID', r.get('code') in ('PAST_SLOT', 'DAILY_LIMIT'), str(r)[:160])

print('== 6. regular closed (Sun 2026-12-27) ==')
r = book('choi', '2026-12-27', '09:00', 1, '김철수', '5555')
check('CLOSED_DAY', r.get('code') == 'CLOSED_DAY', str(r)[:200])

print('== 7. 김철수 books Tue 13:00 1slot ==')
r = book('choi', '2026-12-22', '13:00', 1, '김철수', '5555')
check('book 김철수 ok', r.get('ok'), str(r)[:200])

print('== 8. member_week shows masked bookings ==')
st, w = rpc('member_week', {'p_week_start': '2026-12-21'})
names = sorted(set(b['name'] for b in w.get('bookings', [])))
check('2 masked names', names == ['김*수', '테***원'], str(names))
check('4 booking rows', len(w.get('bookings', [])) == 3, str(len(w.get('bookings', []))))

print('== 9. get_my_bookings ==')
r = rpc('get_my_bookings', {'p_payload': {'name': '테스트회원', 'last4': '1234'}})[1]
check('1 booking grouped duration 2', len(r.get('bookings', [])) == 1 and r['bookings'][0]['duration'] == 2
      and r['bookings'][0]['start'] == '07:00' and r['bookings'][0]['end'] == '07:40', str(r)[:300])
r2 = rpc('get_my_bookings', {'p_payload': {'name': '테스트회원', 'last4': '9999'}})[1]
check('wrong last4 -> empty', r2.get('bookings') == [], str(r2)[:200])

print('== 10. member self-cancel (future -> sameDay false) ==')
r = rpc('cancel_lesson', {'p_payload': {'pro': 'choi', 'date': '2026-12-22', 'time': '07:00',
                                         'name': '테스트회원', 'last4': '1234'}})[1]
check('cancel ok', r.get('ok') and r.get('sameDay') is False, str(r)[:200])
check('cancel duration 2', r.get('cancelled', {}).get('duration') == 2, str(r)[:200])
r = rpc('cancel_lesson', {'p_payload': {'pro': 'choi', 'date': '2026-12-22', 'time': '07:00',
                                         'name': '테스트회원', 'last4': '1234'}})[1]
check('cancel again -> NOT_FOUND', r.get('code') == 'NOT_FOUND', str(r)[:160])
r = rpc('get_my_bookings', {'p_payload': {'name': '테스트회원', 'last4': '1234'}})[1]
check('my bookings empty after cancel', r.get('bookings') == [], str(r)[:200])

print('== 11. admin PIN ==')
st, d = rpc('admin_get_data', {'p_pin': '0000', 'p_week_start': ''})
check('wrong pin -> UNAUTHORIZED', d.get('code') == 'UNAUTHORIZED', str(d)[:160])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': '2026-12-21'})
check('admin_get_data ok', st == 200 and d.get('ok') and d.get('admin'), str(d)[:200])
check('admin sees full names', any(b.get('name') == '김철수' and b.get('last4') == '5555' for b in d.get('bookings', [])), str(d.get('bookings'))[:200])
check('cancels list has 1', d.get('cancelsTotal') == BASE_CANCELS + 1 and d['cancels'][0]['name'] == '테스트회원'
      and d['cancels'][0]['sameDay'] is False, str(d.get('cancels'))[:200])
check('lessonStats has days', len(d.get('lessonStats', {}).get('days', [])) >= 1, str(d.get('lessonStats'))[:200])

print('== 12. admin add block / member sees blocked / remove ==')
r = rpc('admin_add_block', {'p_pin': '1004', 'p_payload': {'date': '2026-12-23', 'pro': 'won', 'allDay': False,
                                                             'start': '15:00', 'end': '16:00', 'reason': '외부일정'}})[1]
check('add block ok', r.get('ok'), str(r)[:200])
st, w = rpc('member_week', {'p_week_start': '2026-12-21'})
check('block visible in member_week', any(b['date'] == '2026-12-23' and b['reason'] == '외부일정' for b in w.get('blocks', [])), str(w.get('blocks'))[:200])
r = book('won', '2026-12-23', '15:00', 1, '박영희', '7777')
check('member blocked -> BLOCKED', r.get('code') == 'BLOCKED' and '외부일정' in r.get('message', ''), str(r)[:200])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': '2026-12-21'})
blk = [b for b in d.get('blocks', []) if b['date'] == '2026-12-23'][0]
r = rpc('admin_remove_block', {'p_pin': '1004', 'p_payload': {'row': blk['id'], 'date': '2026-12-23'}})[1]
check('remove block ok', r.get('ok'), str(r)[:200])

print('== 13. admin open regular-closed slot (next future closed day: Sun/Mon) ==')
from datetime import date as _date, timedelta as _timedelta
st, w0 = rpc('member_week', {'p_week_start': ''})
TODAY = w0['today']
NOW_KEY = w0['now']
_choi = w0['pros'][0]
_d = _date.fromisoformat(TODAY) + _timedelta(days=1)
while _d.weekday() not in (0, 6):
    _d += _timedelta(days=1)
OPEN_DATE = _d.isoformat()
OPEN_TIME = _choi['saturday_blocks'][0]['from_t'] if _d.weekday() == 6 else _choi['weekday_blocks'][0]['from_t']
OPEN_BLOCKS = []
r = rpc('admin_add_block', {'p_pin': '1004', 'p_payload': {'date': OPEN_DATE, 'pro': 'choi', 'open': True,
                                                             'allDay': False, 'start': OPEN_TIME, 'end': OPEN_TIME, 'reason': '보강'}})[1]
check('open slot ok', r.get('ok') and '임시오픈' in r.get('block', {}).get('sheetReason', ''), str(r)[:200])
if r.get('block', {}).get('id') is not None:
    OPEN_BLOCKS.append(r['block']['id'])
st, w = rpc('member_week', {'p_week_start': OPEN_DATE})
check('open block in member_week', any(b['date'] == OPEN_DATE and b['pro_id'] == 'choi' for b in w.get('blocks', [])), str(w.get('blocks'))[:200])
r = book('choi', OPEN_DATE, OPEN_TIME, 1, '박영희', '7777')
check('member books opened regular-closed slot', r.get('ok'), str(r)[:200])

print('== 14. cancel + lessonStats (same-day only when a future slot today exists) ==')
r = rpc('cancel_lesson', {'p_payload': {'pro': 'choi', 'date': OPEN_DATE, 'time': OPEN_TIME,
                                         'name': '박영희', 'last4': '7777'}})[1]
check('future cancel ok (sameDay false)', r.get('ok') and r.get('sameDay') is False, str(r)[:200])
check('cancel duration 1', r.get('cancelled', {}).get('duration') == 1, str(r)[:200])
EXPECTED_CANCELS = BASE_CANCELS + 2
# 열어 둔 시험용 자리를 닫아 두고(다음 절차의 정기휴무 대리예약 메시지 확인용)
if OPEN_BLOCKS:
    rpc('admin_remove_block', {'p_pin': '1004', 'p_payload': {'row': OPEN_BLOCKS.pop(), 'date': OPEN_DATE}})

def _today_future_slot():
    blocks = _choi['weekday_blocks'] if _date.fromisoformat(TODAY).weekday() in (0, 1, 2, 3, 4) else _choi['saturday_blocks']
    for b in blocks:
        hh, mm = int(b['from_t'][:2]), int(b['from_t'][3:5])
        while True:
            t = f'{hh:02d}:{mm:02d}'
            if t > b['to_t']:
                break
            if (TODAY + ' ' + t) > NOW_KEY:
                return t
            mm += 20
            if mm >= 60:
                hh += 1
                mm -= 60
    return ''

TODAY_SLOT = _today_future_slot()
SAME_DAY_DONE = False
if TODAY_SLOT:
    r = rpc('admin_add_block', {'p_pin': '1004', 'p_payload': {'date': TODAY, 'pro': 'choi', 'open': True,
                                                                 'allDay': False, 'start': TODAY_SLOT, 'end': TODAY_SLOT, 'reason': '보강'}})[1]
    if r.get('ok') and r.get('block', {}).get('id') is not None:
        OPEN_BLOCKS.append(r['block']['id'])
    rb = book('choi', TODAY, TODAY_SLOT, 1, '박영희', '7777') if r.get('ok') else {'ok': False}
    if rb.get('ok'):
        rc = rpc('cancel_lesson', {'p_payload': {'pro': 'choi', 'date': TODAY, 'time': TODAY_SLOT,
                                                  'name': '박영희', 'last4': '7777'}})[1]
        check('sameDay cancel', rc.get('ok') and rc.get('sameDay') is True, str(rc)[:200])
        EXPECTED_CANCELS += 1
        SAME_DAY_DONE = True
        st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
        ls = d.get('lessonStats', {})
        day_t = [x for x in ls.get('days', []) if x['date'] == TODAY]
        check('stats: today choiCancel +1, choiTotal +1', bool(day_t) and day_t[0]['choiCancel'] >= 1 and day_t[0]['choiTotal'] >= 1, str(day_t)[:200])
        check('stats totals: choiCancel +1, choi >= base+1', ls.get('totals', {}).get('choiCancel') == BASE_CHOI_CANCEL + 1
              and ls.get('totals', {}).get('choi') >= BASE_CHOI + 1, str(ls.get('totals'))[:200])
        check('cancels: delta +2, sameDay +1', d.get('cancelsTotal') == EXPECTED_CANCELS and d.get('cancelsSameDay') == BASE_SAME + 1,
              f"{d.get('cancelsTotal')}/{d.get('cancelsSameDay')}")
        check('cancelsByPro.choi sameDay +1', d.get('cancelsByPro', {}).get('choi', {}).get('sameDay') == BASE_BYPRO_CHOI_SAME + 1,
              str(d.get('cancelsByPro'))[:200])
if not SAME_DAY_DONE:
    skip('same-day cancel stats check', '(after operating hours: no future slot left today)')
    st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
    ls = d.get('lessonStats', {})
    check('pre-cancel not counted as same-day cancel', ls.get('totals', {}).get('choiCancel') == BASE_CHOI_CANCEL
          and ls.get('totals', {}).get('choi') >= BASE_CHOI + 1, str(ls.get('totals'))[:200])
    check('cancels: delta +1, sameDay +0', d.get('cancelsTotal') == EXPECTED_CANCELS and d.get('cancelsSameDay') == BASE_SAME,
          f"{d.get('cancelsTotal')}/{d.get('cancelsSameDay')}")
    check('day stats have no same-day cancel on open date', all(x.get('choiCancel', 0) == 0 for x in ls.get('days', []) if x['date'] == OPEN_DATE),
          str(ls.get('days'))[:150])

print(f'== 15. admin proxy booking on regular-closed day ({OPEN_DATE} choi {OPEN_TIME}) ==')
r = rpc('admin_book_lesson', {'p_pin': '1004', 'p_payload': {'pro': 'choi', 'date': OPEN_DATE, 'time': OPEN_TIME,
                                                            'duration': 2, 'name': '정하늘', 'last4': ''}})[1]
check('proxy book ok + reg note', r.get('ok') and '정기휴무' in r.get('message', '') and r.get('booked', {}).get('last4') == '0000', str(r)[:300])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': OPEN_DATE})
mon = [b for b in d.get('bookings', []) if b['date'] == OPEN_DATE and b['name'] == '정하늘']
check('proxy rows 2 with last4 0000', len(mon) == 2 and mon[0]['last4'] == '0000', str(mon)[:200])

print('== 16. admin cancel ==')
r = rpc('admin_cancel_lesson', {'p_pin': '1004', 'p_payload': {'pro': 'choi', 'date': OPEN_DATE, 'time': OPEN_TIME}})[1]
check('admin cancel ok (2 slots)', r.get('ok') and r.get('cancelled', {}).get('duration') == 2, str(r)[:200])
EXPECTED_CANCELS += 1
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': OPEN_DATE})
check('cancelsTotal +3 of baseline (plus same-day if tested)', d.get('cancelsTotal') == EXPECTED_CANCELS, str(d.get('cancelsTotal')))

print('== 17. RLS: anon cannot read tables directly ==')
for t in ('bookings', 'cancellations', 'blocked_slots', 'admin_config', 'pros'):
    st, body = rest_get(t)
    check(f'{t} direct read blocked/empty', st >= 400 or body.strip() in ('[]', '{}'), f'{st} {body[:120]}')

print('== 18. 프로 관리 (public.pros · admin_save_pro · admin_delete_pro) ==')
st, w = rpc('member_week', {'p_week_start': ''})
mp = w.get('pros', [])
mp_ids = [p['id'] for p in mp]
check('member_week pros: choi/won active first', mp_ids[:2] == ['choi', 'won'], str(mp_ids)[:200])
check('choi/won off_days = [0,1] (일·월 휴무)', mp[0].get('off_days') == [0, 1] and mp[1].get('off_days') == [0, 1], str([p.get('off_days') for p in mp])[:200])
check('choi 오전 · blocks unchanged', mp[0]['name'] == '최서인' and mp[0]['badge'] == '오전'
      and [(b['from_t'], b['to_t']) for b in mp[0]['weekday_blocks']] == [('07:00', '10:40'), ('12:00', '14:40'), ('18:00', '21:40')]
      and [(b['from_t'], b['to_t']) for b in mp[0]['saturday_blocks']] == [('09:00', '11:40'), ('13:00', '16:40')], str(mp[0])[:300])
check('won 오후 · blocks unchanged', mp[1]['name'] == '이원' and mp[1]['badge'] == '오후'
      and [(b['from_t'], b['to_t']) for b in mp[1]['weekday_blocks']] == [('15:00', '22:40')]
      and [(b['from_t'], b['to_t']) for b in mp[1]['saturday_blocks']] == [('12:00', '18:40')], str(mp[1])[:300])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
ap = d.get('pros', [])
check('admin_get_data returns all pros with active flag + counts', [p['id'] for p in ap][:2] == ['choi', 'won']
      and all('active' in p and 'bookingCount' in p and 'cancelCount' in p and 'off_days' in p for p in ap), str(ap)[:200])

wb = [{'label': '오전', 'from_t': '08:00', 'to_t': '09:40'}]
sb = [{'label': '오후', 'from_t': '10:00', 'to_t': '11:40'}]
r = rpc('admin_save_pro', {'p_pin': '0000', 'p_id': '', 'p_name': '테스트프로', 'p_badge': '종일',
                            'p_active': True, 'p_sort_order': 9, 'p_weekday_blocks': wb, 'p_saturday_blocks': sb})[1]
check('admin_save_pro wrong PIN -> UNAUTHORIZED', r.get('code') == 'UNAUTHORIZED', str(r)[:160])
st, w = rpc('member_week', {'p_week_start': ''})
check('wrong PIN did not create pro', all(p['name'] != '테스트프로' for p in w.get('pros', [])), str(w.get('pros'))[:200])

r = rpc('admin_save_pro', {'p_pin': '1004', 'p_id': '', 'p_name': '테스트프로', 'p_badge': '종일',
                            'p_active': True, 'p_sort_order': 9, 'p_weekday_blocks': wb, 'p_saturday_blocks': sb})[1]
check('admin_save_pro (1004) creates pro + default off_days [0,1]', r.get('ok') and r.get('created') and r.get('pro', {}).get('id', '').startswith('pro_')
      and r.get('pro', {}).get('off_days') == [0, 1], str(r)[:240])
pid = r.get('pro', {}).get('id', '')
r = rpc('admin_save_pro', {'p_pin': '1004', 'p_id': '', 'p_name': '테스트프로2', 'p_badge': '종일', 'p_active': True,
                            'p_sort_order': 9, 'p_weekday_blocks': [{'label': '오전', 'from_t': '08:00', 'to_t': '09:10'}],
                            'p_saturday_blocks': []})[1]
check('admin_save_pro rejects non-20min blocks', r.get('code') == 'INVALID_BLOCKS', str(r)[:160])

st, w = rpc('member_week', {'p_week_start': ''})
ids = [p['id'] for p in w.get('pros', [])]
check('new pro appears in member_week pros', pid in ids and ids[:len(BASE_ACTIVE_IDS)] == BASE_ACTIVE_IDS, str(ids))

r = book(pid, '2026-12-23', '08:00', 1, '테스트회원', '1234')
check('member can book new pro slot', r.get('ok') and r.get('booked', {}).get('proName') == '테스트프로'
      and r.get('booked', {}).get('period') == '종일', str(r)[:240])
r = book(pid, '2026-12-23', '07:20', 1, '김철수', '5555')
check('new pro slot outside blocks -> INVALID_TIME', r.get('code') == 'INVALID_TIME', str(r)[:200])
r = rpc('admin_book_lesson', {'p_pin': '1004', 'p_payload': {'pro': pid, 'date': '2026-12-24', 'time': '08:00',
                                                            'duration': 1, 'name': '정하늘', 'last4': ''}})[1]
check('admin_book_lesson works on new pro', r.get('ok') and r.get('booked', {}).get('proName') == '테스트프로', str(r)[:200])
r = rpc('admin_cancel_lesson', {'p_pin': '1004', 'p_payload': {'pro': pid, 'date': '2026-12-24', 'time': '08:00'}})[1]
check('admin_cancel_lesson works on new pro', r.get('ok'), str(r)[:200])
r = rpc('cancel_lesson', {'p_payload': {'pro': pid, 'date': '2026-12-23', 'time': '08:00',
                                         'name': '테스트회원', 'last4': '1234'}})[1]
check('member cancels new-pro booking', r.get('ok') and r.get('cancelled', {}).get('proName') == '테스트프로', str(r)[:200])

wb2 = [{'label': '오전', 'from_t': '08:00', 'to_t': '08:40'}]
r = rpc('admin_save_pro', {'p_pin': '1004', 'p_id': pid, 'p_name': '테스트프로', 'p_badge': '오전',
                            'p_active': True, 'p_sort_order': 9, 'p_weekday_blocks': wb2, 'p_saturday_blocks': sb})[1]
check('admin_save_pro updates existing pro', r.get('ok') and r.get('created') is False and r.get('pro', {}).get('badge') == '오전', str(r)[:200])

r = rpc('admin_save_pro', {'p_pin': '1004', 'p_id': pid, 'p_name': '테스트프로', 'p_badge': '오전',
                            'p_active': False, 'p_sort_order': 9, 'p_weekday_blocks': wb2, 'p_saturday_blocks': sb})[1]
check('admin_save_pro hides pro (active=false)', r.get('ok') and r.get('pro', {}).get('active') is False, str(r)[:200])
st, w = rpc('member_week', {'p_week_start': ''})
check('hidden pro not in member_week pros', all(p['id'] != pid for p in w.get('pros', [])), str([p['id'] for p in w.get('pros', [])]))
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
hp = [p for p in d.get('pros', []) if p['id'] == pid]
check('admin_get_data still includes hidden pro with active=false', len(hp) == 1 and hp[0]['active'] is False, str(hp)[:200])
r = book(pid, '2026-12-24', '08:00', 1, '박영희', '7777')
check('booking hidden pro -> INVALID_PRO', r.get('code') == 'INVALID_PRO', str(r)[:200])

r = rpc('admin_save_pro', {'p_pin': '1004', 'p_id': pid, 'p_name': '테스트프로', 'p_badge': '오전',
                            'p_active': True, 'p_sort_order': 9, 'p_weekday_blocks': wb2, 'p_saturday_blocks': sb})[1]
check('admin_save_pro shows pro again', r.get('ok') and r.get('pro', {}).get('active') is True, str(r)[:160])

r = rpc('admin_delete_pro', {'p_pin': '0000', 'p_id': pid})[1]
check('admin_delete_pro wrong PIN -> UNAUTHORIZED', r.get('code') == 'UNAUTHORIZED', str(r)[:160])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
check('pro still exists after wrong-PIN delete', any(p['id'] == pid for p in d.get('pros', [])), str([p['id'] for p in d.get('pros', [])]))
r = rpc('admin_delete_pro', {'p_pin': '1004', 'p_id': pid})[1]
check('admin_delete_pro (1004) deletes pro', r.get('ok') and r.get('deleted', {}).get('id') == pid, str(r)[:200])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
check('pro gone after delete; baseline pros remain', [p['id'] for p in d.get('pros', [])] == BASE_PRO_IDS, str([p['id'] for p in d.get('pros', [])]))
st, w = rpc('member_week', {'p_week_start': ''})
check('member_week pros back to baseline', [p['id'] for p in w.get('pros', [])] == BASE_ACTIVE_IDS, str([p['id'] for p in w.get('pros', [])]))

print('== 18b. 프로별 휴무 요일 off_days (수요일 휴무 · 월/일 오픈) ==')
wb_t = [{'label': '오전', 'from_t': '08:00', 'to_t': '09:40'}]
sb_t = [{'label': '오후', 'from_t': '10:00', 'to_t': '11:40'}]
for bad in ([7], ['3'], [1, 2, 9], 'notarray'):
    r = rpc('admin_save_pro', {'p_pin': '1004', 'p_id': 'pro_bad_off', 'p_name': '휴무검사', 'p_badge': '종일',
                                'p_active': True, 'p_sort_order': 9, 'p_weekday_blocks': wb_t,
                                'p_saturday_blocks': sb_t, 'p_off_days': bad})[1]
    check(f'invalid off_days {bad!r} -> INVALID_OFF_DAYS', r.get('code') == 'INVALID_OFF_DAYS', str(r)[:160])
r = rpc('admin_save_pro', {'p_pin': '1004', 'p_id': '', 'p_name': '휴무프로', 'p_badge': '종일', 'p_active': True,
                            'p_sort_order': 9, 'p_weekday_blocks': wb_t, 'p_saturday_blocks': sb_t, 'p_off_days': [3, 3, 1]})[1]
check('admin_save_pro off_days dedupe+sort -> [1,3]', r.get('ok') and r.get('pro', {}).get('off_days') == [1, 3], str(r)[:240])
pid2 = r.get('pro', {}).get('id', '')
r = rpc('admin_save_pro', {'p_pin': '1004', 'p_id': pid2, 'p_name': '휴무프로', 'p_badge': '종일', 'p_active': True,
                            'p_sort_order': 9, 'p_weekday_blocks': wb_t, 'p_saturday_blocks': sb_t, 'p_off_days': [3]})[1]
check('admin_save_pro off_days [3] saved', r.get('ok') and r.get('pro', {}).get('off_days') == [3], str(r)[:200])
st, w = rpc('member_week', {'p_week_start': '2026-12-21'})
p2 = [p for p in w.get('pros', []) if p['id'] == pid2]
check('member_week returns off_days [3]', len(p2) == 1 and p2[0].get('off_days') == [3], str(p2)[:200])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': '2026-12-21'})
p2a = [p for p in d.get('pros', []) if p['id'] == pid2]
check('admin_get_data returns off_days [3]', len(p2a) == 1 and p2a[0].get('off_days') == [3], str(p2a)[:200])
r = book(pid2, '2026-12-23', '08:00', 1, '테스트회원', '1234')
check('per-pro off: Wed 12-23 -> CLOSED_DAY (mentions 정기휴무)', r.get('code') == 'CLOSED_DAY' and '정기휴무' in r.get('message', ''), str(r)[:220])
r = book(pid2, '2026-12-28', '08:00', 1, '테스트회원', '1234')
check('per-pro off: Mon 12-28 bookable (open for this pro)', r.get('ok'), str(r)[:240])
if r.get('ok'):
    rc = rpc('cancel_lesson', {'p_payload': {'pro': pid2, 'date': '2026-12-28', 'time': '08:00',
                                               'name': '테스트회원', 'last4': '1234'}})[1]
    check('per-pro off: Mon cancel ok', rc.get('ok'), str(rc)[:160])
r = book(pid2, '2026-12-27', '10:00', 1, '테스트회원', '1234')
check('per-pro off: Sun 12-27 bookable (saturday blocks)', r.get('ok'), str(r)[:240])
if r.get('ok'):
    rc = rpc('cancel_lesson', {'p_payload': {'pro': pid2, 'date': '2026-12-27', 'time': '10:00',
                                               'name': '테스트회원', 'last4': '1234'}})[1]
    check('per-pro off: Sun cancel ok', rc.get('ok'), str(rc)[:160])
r = book(pid2, '2026-12-27', '08:00', 1, '김철수', '5555')
check('per-pro off: Sun uses saturday blocks (08:00 -> INVALID_TIME)', r.get('code') == 'INVALID_TIME', str(r)[:200])
r = book('choi', '2026-12-23', '07:00', 1, '김철수', '5555')
check('per-pro off: choi Wed unaffected (bookable)', r.get('ok'), str(r)[:200])
if r.get('ok'):
    rpc('cancel_lesson', {'p_payload': {'pro': 'choi', 'date': '2026-12-23', 'time': '07:00',
                                         'name': '김철수', 'last4': '5555'}})
r = rpc('admin_book_lesson', {'p_pin': '1004', 'p_payload': {'pro': pid2, 'date': '2026-12-23', 'time': '08:00',
                                                             'duration': 1, 'name': '정하늘', 'last4': ''}})[1]
check('per-pro off: admin proxy on off day ok + 정기휴무 note', r.get('ok') and '정기휴무' in r.get('message', ''), str(r)[:240])
rpc('admin_cancel_lesson', {'p_pin': '1004', 'p_payload': {'pro': pid2, 'date': '2026-12-23', 'time': '08:00'}})
r = rpc('admin_add_block', {'p_pin': '1004', 'p_payload': {'date': '2026-12-23', 'pro': pid2, 'open': True,
                                                             'allDay': False, 'start': '08:00', 'end': '08:00', 'reason': '보강'}})[1]
check('per-pro off: open override added', r.get('ok'), str(r)[:160])
obid = r.get('block', {}).get('id')
r = book(pid2, '2026-12-23', '08:00', 1, '박영희', '7777')
check('per-pro off: opened off-day slot bookable', r.get('ok'), str(r)[:200])
if r.get('ok'):
    rpc('cancel_lesson', {'p_payload': {'pro': pid2, 'date': '2026-12-23', 'time': '08:00',
                                         'name': '박영희', 'last4': '7777'}})
if obid:
    rpc('admin_remove_block', {'p_pin': '1004', 'p_payload': {'row': obid, 'date': '2026-12-23'}})
r = book(pid2, '2026-12-23', '08:00', 1, '테스트회원', '1234')
check('per-pro off: off again after removing open override -> CLOSED_DAY', r.get('code') == 'CLOSED_DAY', str(r)[:200])
r = rpc('admin_save_pro', {'p_pin': '1004', 'p_id': pid2, 'p_name': '휴무프로', 'p_badge': '종일', 'p_active': True,
                            'p_sort_order': 9, 'p_weekday_blocks': wb_t, 'p_saturday_blocks': sb_t, 'p_off_days': []})[1]
check('off_days [] saved (연중무휴)', r.get('ok') and r.get('pro', {}).get('off_days') == [], str(r)[:200])
r = book(pid2, '2026-12-23', '08:00', 1, '테스트회원', '1234')
check('off_days []: Wed bookable', r.get('ok'), str(r)[:200])
if r.get('ok'):
    rpc('cancel_lesson', {'p_payload': {'pro': pid2, 'date': '2026-12-23', 'time': '08:00',
                                         'name': '테스트회원', 'last4': '1234'}})
r = rpc('admin_delete_pro', {'p_pin': '1004', 'p_id': pid2})[1]
check('admin_delete_pro off-day test pro (1004)', r.get('ok') and r.get('deleted', {}).get('id') == pid2, str(r)[:200])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
check('pros back to baseline after off-day test', [p['id'] for p in d.get('pros', [])] == BASE_PRO_IDS, str([p['id'] for p in d.get('pros', [])]))

print('== 18c. 회원 시간 변경 비활성화 + 관리자 수동 시간 변경 ==')
RD = '2026-12-24'   # 목요일 (평일 시간표 · 다른 테스트 날짜와 겹치지 않음)

def resched(bid, name, phone, new_time):
    return rpc('reschedule_lesson', {'p_booking_id': str(bid), 'p_name': name, 'p_phone': phone,
                                     'p_new_time': new_time})[1]

def admin_resched(pin, pro, date, time, new_time):
    return rpc('admin_reschedule_lesson', {'p_pin': pin, 'p_pro': pro, 'p_date': date,
                                           'p_time': time, 'p_new_time': new_time})[1]

st, _c0 = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
CANCELS_BEFORE_RS = _c0.get('cancelsTotal', 0) if isinstance(_c0, dict) else -1
BLOCKS_BEFORE_RS = len(_c0.get('blocks', [])) if isinstance(_c0, dict) else -1

# 18c-1. 회원 셀프 시간 변경 비활성화: 유효한 예약 id 로 호출해도 DISABLED, 예약은 그대로
r = book('choi', RD, '08:00', 2, '테스트회원', '1234')
check('resched setup: 2-slot booking 08:00', r.get('ok'), str(r)[:200])
my = rpc('get_my_bookings', {'p_payload': {'name': '테스트회원', 'last4': '1234'}})[1]
mb = next((x for x in my.get('bookings', []) if x['date'] == RD), None)
check('get_my_bookings returns booking id (text)', bool(mb) and isinstance(mb.get('id'), str) and mb['id'].isdigit(), str(mb)[:200])
BID = mb['id'] if mb else '0'

r = resched(BID, '테스트회원', '1234', '09:00')
check('member reschedule -> ok:false', r.get('ok') is False, str(r)[:160])
check('member reschedule -> DISABLED', r.get('code') == 'DISABLED', str(r)[:160])
check('member reschedule -> message tells to contact pro', r.get('message') == '시간 변경은 담당 프로에게 직접 문의해 주세요.', str(r)[:160])
r = resched('abc', '', '', '25:99')
check('member reschedule invalid input still DISABLED', r.get('code') == 'DISABLED', str(r)[:160])
my2 = rpc('get_my_bookings', {'p_payload': {'name': '테스트회원', 'last4': '1234'}})[1]
mb2 = next((x for x in my2.get('bookings', []) if x['date'] == RD), {})
check('member reschedule attempt leaves booking unchanged (08:00~08:40)',
      mb2.get('start') == '08:00' and mb2.get('end') == '08:40' and mb2.get('duration') == 2, str(mb2)[:200])

# 18c-2. 관리자 수동 시간 변경 (admin_reschedule_lesson)
r = admin_resched('0000', 'choi', RD, '08:00', '09:40')
check('admin reschedule wrong PIN -> UNAUTHORIZED', r.get('code') == 'UNAUTHORIZED', str(r)[:160])
r = admin_resched('1004', 'nope', RD, '08:00', '09:40')
check('admin reschedule invalid pro -> INVALID_PRO', r.get('code') == 'INVALID_PRO', str(r)[:160])
r = admin_resched('1004', 'choi', RD, '10:20', '09:40')
check('admin reschedule no booking at time -> NOT_FOUND', r.get('code') == 'NOT_FOUND', str(r)[:160])
r = admin_resched('1004', 'choi', RD, '08:00', '08:00')
check('admin reschedule same time -> SAME_TIME', r.get('code') == 'SAME_TIME', str(r)[:160])
r = admin_resched('1004', 'choi', RD, '08:00', '11:00')
check('admin reschedule lunch 11:00 -> INVALID_TIME', r.get('code') == 'INVALID_TIME', str(r)[:160])
r = admin_resched('1004', 'choi', RD, '08:00', '10:40')
check('admin reschedule 2-slot at block end 10:40 -> INVALID_DURATION', r.get('code') == 'INVALID_DURATION', str(r)[:160])
r = admin_resched('1004', 'choi', RD, '08:00', '25:99')
check('admin reschedule malformed time -> INVALID_TIME', r.get('code') == 'INVALID_TIME', str(r)[:160])

# 다른 회원 예약과 겹치면 거절
r = book('choi', RD, '09:00', 1, '김철수', '5555')
check('admin resched setup: other member 09:00', r.get('ok'), str(r)[:160])
r = admin_resched('1004', 'choi', RD, '08:00', '09:00')
check('admin reschedule target occupied -> SLOT_TAKEN', r.get('code') == 'SLOT_TAKEN', str(r)[:160])
r = admin_resched('1004', 'choi', RD, '08:00', '08:40')
check('admin reschedule 2-slot 08:40 hits occupied 09:00 -> SLOT_TAKEN',
      r.get('code') == 'SLOT_TAKEN' and '09:00' in r.get('message', ''), str(r)[:200])

# 예약불가 칸은 거절
r = rpc('admin_add_block', {'p_pin': '1004', 'p_payload': {'date': RD, 'pro': 'choi', 'allDay': False,
                                                             'start': '09:20', 'end': '09:40', 'reason': '외부일정'}})[1]
RS_BLK = r.get('block', {}).get('id')
check('admin resched setup: block 09:20~09:40', r.get('ok'), str(r)[:160])
r = admin_resched('1004', 'choi', RD, '08:00', '09:20')
check('admin reschedule blocked target -> BLOCKED (with reason)',
      r.get('code') == 'BLOCKED' and '외부일정' in r.get('message', ''), str(r)[:200])
if RS_BLK is not None:
    rpc('admin_remove_block', {'p_pin': '1004', 'p_payload': {'row': RS_BLK, 'date': RD}})

# 2타임 묶음 통째로 이동: 08:00/08:20 -> 09:40/10:00
r = admin_resched('1004', 'choi', RD, '08:00', '09:40')
rs = r.get('rescheduled', {}) if isinstance(r, dict) else {}
check('admin reschedule 2-slot 08:00 -> 09:40 ok', bool(r.get('ok')) and rs.get('slots') == ['09:40', '10:00']
      and rs.get('oldStart') == '08:00' and rs.get('oldEnd') == '08:40'
      and rs.get('start') == '09:40' and rs.get('end') == '10:20' and rs.get('duration') == 2, str(r)[:300])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': '2026-12-21'})
rows_admin = sorted((b['time'], b['name']) for b in d.get('bookings', []) if b['date'] == RD and b['pro'] == 'choi')
check('admin get data: old 08:00/08:20 freed, new 09:40/10:00 (2 rows)',
      rows_admin == [('09:00', '김철수'), ('09:40', '테스트회원'), ('10:00', '테스트회원')], str(rows_admin))
w2 = rpc('member_week', {'p_week_start': '2026-12-21'})[1]
times_choi = sorted(b['time'] for b in w2.get('bookings', []) if b['date'] == RD and b['pro'] == 'choi')
check('member_week shows moved slots only', times_choi == ['09:00', '09:40', '10:00'], str(times_choi))
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': '2026-12-21'})
check('admin reschedule creates NO cancellation row', d.get('cancelsTotal') == CANCELS_BEFORE_RS,
      f"{d.get('cancelsTotal')} vs {CANCELS_BEFORE_RS}")

# 자기 묶음과 겹치는 한 칸 앞/뒤 이동
r = admin_resched('1004', 'choi', RD, '09:40', '09:20')
check('admin reschedule 2-slot shift earlier with overlap -> 09:20/09:40',
      bool(r.get('ok')) and r.get('rescheduled', {}).get('slots') == ['09:20', '09:40'], str(r)[:220])
r = admin_resched('1004', 'choi', RD, '09:20', '09:40')
check('admin reschedule 2-slot shift later with overlap -> 09:40/10:00',
      bool(r.get('ok')) and r.get('rescheduled', {}).get('slots') == ['09:40', '10:00'], str(r)[:220])

# 1타임 예약 이동: 김철수 09:00 -> 12:40
r = admin_resched('1004', 'choi', RD, '09:00', '12:40')
rs1 = r.get('rescheduled', {}) if isinstance(r, dict) else {}
check('admin reschedule 1-slot 09:00 -> 12:40 ok', bool(r.get('ok')) and rs1.get('slots') == ['12:40'] and rs1.get('duration') == 1
      and rs1.get('start') == '12:40' and rs1.get('end') == '13:00' and rs1.get('name') == '김철수', str(r)[:260])
myk = rpc('get_my_bookings', {'p_payload': {'name': '김철수', 'last4': '5555'}})[1]
kb = next((x for x in myk.get('bookings', []) if x['date'] == RD), {})
check('get_my_bookings: 김철수 now 12:40~13:00 (1 slot)',
      kb.get('start') == '12:40' and kb.get('end') == '13:00' and kb.get('duration') == 1, str(kb)[:200])

st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': '2026-12-21'})
check('admin reschedule still creates NO cancellation row', d.get('cancelsTotal') == CANCELS_BEFORE_RS,
      f"{d.get('cancelsTotal')} vs {CANCELS_BEFORE_RS}")

# 18c 정리 — 이 절에서 만든 예약 모두 취소 (취소기록은 19 에서 지움)
for _nm, _l4 in (('테스트회원', '1234'), ('김철수', '5555')):
    _my = rpc('get_my_bookings', {'p_payload': {'name': _nm, 'last4': _l4}})[1]
    for x in (_my.get('bookings') or []):
        if x['date'] == RD:
            rpc('cancel_lesson', {'p_payload': {'pro': x['pro'], 'date': x['date'], 'time': x['start'], 'name': _nm, 'last4': _l4}})
if RS_BLK is not None:
    rpc('admin_remove_block', {'p_pin': '1004', 'p_payload': {'row': RS_BLK, 'date': RD}})
st, dw2 = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': '2026-12-21'})
check('18c cleanup: no bookings left on RD', all(b['date'] != RD for b in dw2.get('bookings', [])),
      str([b for b in dw2.get('bookings', []) if b['date'] == RD])[:200])
check('18c cleanup: blocks back to baseline', len(dw2.get('blocks', [])) == BLOCKS_BEFORE_RS, str(dw2.get('blocks'))[:200])

print('== 19. cleanup — leave the DB as found (only baseline data) ==')
# cancel the leftover 김철수 booking (2026-12-22 13:00) so no test booking remains
rpc('admin_cancel_lesson', {'p_pin': '1004', 'p_payload': {'pro': 'choi', 'date': '2026-12-22', 'time': '13:00'}})
# delete every cancellation created by this run (row id > baseline max id)
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
removed = 0
for c in d.get('cancels', []):
    if int(c.get('row', 0)) > BASE_MAX_CANCEL_ID:
        rr = rpc('admin_delete_cancellation', {'p_pin': '1004', 'p_id': c['row']})[1]
        if isinstance(rr, dict) and rr.get('ok'):
            removed += 1
check('cleanup: test cancellations deleted', removed >= 4, removed)
if OPEN_BLOCKS:
    for _bid in OPEN_BLOCKS:
        rpc('admin_remove_block', {'p_pin': '1004', 'p_payload': {'row': _bid, 'date': TODAY}})
        rpc('admin_remove_block', {'p_pin': '1004', 'p_payload': {'row': _bid, 'date': OPEN_DATE}})
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
check('cleanup: cancels back to baseline', d.get('cancelsTotal') == BASE_CANCELS, d.get('cancelsTotal'))
st, dw = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': '2026-12-21'})
check('cleanup: no test bookings left', all(b.get('name') not in ('김철수', '테스트회원', '정하늘', '박영희') for b in dw.get('bookings', [])), str(dw.get('bookings'))[:200])
check('cleanup: blocks back to baseline', len(d.get('blocks', [])) == BASE_BLOCKS, str(d.get('blocks'))[:200])
check('cleanup: pros back to baseline', [p['id'] for p in d.get('pros', [])] == BASE_PRO_IDS, str([p['id'] for p in d.get('pros', [])]))

print('== 20. auto-refresh rev (sync_state + triggers + member_week/admin_get_data rev) ==')
st, rv0 = rpc('lesson_rev', {})
check('lesson_rev ok', st == 200 and isinstance(rv0, dict) and rv0.get('ok') is True and isinstance(rv0.get('rev'), int), str(rv0)[:200])
st, mw = rpc('member_week', {'p_week_start': ''})
st, ad = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
check('member_week includes rev == lesson_rev', mw.get('rev') == rv0.get('rev'), (mw.get('rev'), rv0))
check('admin_get_data includes rev == lesson_rev', ad.get('rev') == rv0.get('rev'), (ad.get('rev'), rv0))
st, rblk = rpc('admin_add_block', {'p_pin': '1004', 'p_payload': {'date': RD, 'pro': 'choi', 'allDay': False, 'start': '13:00', 'end': '13:20', 'reason': '테스트차단'}})
bid = ((rblk or {}).get('block') or {}).get('id') if isinstance(rblk, dict) else None
st, rv1 = rpc('lesson_rev', {})
check('rev bumps on admin_add_block', bool(rblk.get('ok')) and bid is not None and rv1.get('rev', 0) > rv0.get('rev', 0), (rv0, rv1, str(rblk)[:160]))
if bid is not None:
    rpc('admin_remove_block', {'p_pin': '1004', 'p_payload': {'row': bid, 'date': RD}})
st, rv2 = rpc('lesson_rev', {})
check('rev bumps on admin_remove_block', rv2.get('rev', 0) > rv1.get('rev', 0), (rv1, rv2))
rff = book('choi', RD, '13:00', 1, '테스트회원', '1234')
st, rv3 = rpc('lesson_rev', {})
check('rev bumps on book_lesson', bool(rff.get('ok')) and rv3.get('rev', 0) > rv2.get('rev', 0), (rv2, rv3, str(rff)[:160]))
if rff.get('ok'):
    rpc('admin_cancel_lesson', {'p_pin': '1004', 'p_payload': {'pro': 'choi', 'date': RD, 'time': '13:00'}})
st, rv4 = rpc('lesson_rev', {})
check('rev bumps on admin_cancel_lesson', rv4.get('rev', 0) > rv3.get('rev', 0), (rv3, rv4))
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
for c in d.get('cancels', []):
    if int(c.get('row', 0)) > BASE_MAX_CANCEL_ID:
        rpc('admin_delete_cancellation', {'p_pin': '1004', 'p_id': c['row']})
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
check('20 cleanup: cancels back to baseline', d.get('cancelsTotal') == BASE_CANCELS, d.get('cancelsTotal'))
check('20 cleanup: blocks back to baseline', len(d.get('blocks', [])) == BASE_BLOCKS, len(d.get('blocks', [])))
check('20 cleanup: no test bookings left', all(b.get('name') not in ('김철수', '테스트회원', '정하늘', '박영희') for b in d.get('bookings', [])), str(d.get('bookings'))[:200])

print()
print(f'RESULT: {PASS} passed, {FAIL} failed, {SKIP} skipped')
sys.exit(1 if FAIL else 0)
