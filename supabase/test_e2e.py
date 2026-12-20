#!/usr/bin/env python3
"""Live RPC end-to-end test for the lesson-booking Supabase project (uses anon key only)."""
import json, os, re, sys, urllib.request, urllib.error

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
core = open(os.path.join(ROOT, 'app-core.js'), encoding='utf-8').read()
URL = re.search(r"var SUPABASE_URL = global\.SUPABASE_URL \|\| '([^']+)'", core).group(1)
ANON = re.search(r"var SUPABASE_ANON_KEY = global\.SUPABASE_ANON_KEY \|\| '([^']+)'", core).group(1)

PASS = 0
FAIL = 0


def check(name, cond, detail=''):
    global PASS, FAIL
    if cond:
        PASS += 1
        print('  PASS', name)
    else:
        FAIL += 1
        print('  FAIL', name, detail)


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


print('== 1. member_week (empty) ==')
st, w = rpc('member_week', {'p_week_start': ''})
check('member_week ok', st == 200 and w.get('ok'), str(w)[:200])
check('weekStart is Monday of this week', w.get('weekStart') == '2026-12-14', w.get('weekStart'))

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
check('cancels list has 1', d.get('cancelsTotal') == 1 and d['cancels'][0]['sameDay'] is False, str(d.get('cancels'))[:200])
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

print('== 13. admin open regular-closed slot (today Sun 2026-12-20 choi 16:00) ==')
r = rpc('admin_add_block', {'p_pin': '1004', 'p_payload': {'date': '2026-12-20', 'pro': 'choi', 'open': True,
                                                             'allDay': False, 'start': '16:00', 'end': '16:00', 'reason': '보강'}})[1]
check('open slot ok', r.get('ok') and '임시오픈' in r.get('block', {}).get('sheetReason', ''), str(r)[:200])
st, w = rpc('member_week', {'p_week_start': ''})
check('open block in member_week', any(b['date'] == '2026-12-20' for b in w.get('blocks', [])), str(w.get('blocks'))[:200])
r = book('choi', '2026-12-20', '16:00', 1, '박영희', '7777')
check('member books opened regular-closed slot', r.get('ok'), str(r)[:200])

print('== 14. same-day cancel -> 당일취소 + lessonStats ==')
r = rpc('cancel_lesson', {'p_payload': {'pro': 'choi', 'date': '2026-12-20', 'time': '16:00',
                                         'name': '박영희', 'last4': '7777'}})[1]
check('sameDay cancel', r.get('ok') and r.get('sameDay') is True, str(r)[:200])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': ''})
ls = d.get('lessonStats', {})
day20 = [x for x in ls.get('days', []) if x['date'] == '2026-12-20']
check('stats: today choiCancel=1, choiTotal=1', bool(day20) and day20[0]['choiCancel'] == 1 and day20[0]['choiTotal'] == 1, str(day20)[:200])
check('stats months/totals', ls.get('totals', {}).get('choiCancel') == 1 and ls.get('totals', {}).get('choi') >= 1, str(ls.get('totals'))[:200])
check('cancels: 2 total, 1 sameDay', d.get('cancelsTotal') == 2 and d.get('cancelsSameDay') == 1, f"{d.get('cancelsTotal')}/{d.get('cancelsSameDay')}")
check('cancelsByPro.choi', d.get('cancelsByPro', {}).get('choi', {}).get('sameDay') == 1, str(d.get('cancelsByPro'))[:200])

print('== 15. admin proxy booking on regular-closed day (Mon 2026-12-21 choi 07:00) ==')
r = rpc('admin_book_lesson', {'p_pin': '1004', 'p_payload': {'pro': 'choi', 'date': '2026-12-21', 'time': '07:00',
                                                            'duration': 2, 'name': '정하늘', 'last4': ''}})[1]
check('proxy book ok + reg note', r.get('ok') and '정기휴무' in r.get('message', '') and r.get('booked', {}).get('last4') == '0000', str(r)[:300])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': '2026-12-21'})
mon = [b for b in d.get('bookings', []) if b['date'] == '2026-12-21' and b['name'] == '정하늘']
check('proxy rows 2 with last4 0000', len(mon) == 2 and mon[0]['last4'] == '0000', str(mon)[:200])

print('== 16. admin cancel ==')
r = rpc('admin_cancel_lesson', {'p_pin': '1004', 'p_payload': {'pro': 'choi', 'date': '2026-12-21', 'time': '07:00'}})[1]
check('admin cancel ok (2 slots)', r.get('ok') and r.get('cancelled', {}).get('duration') == 2, str(r)[:200])
st, d = rpc('admin_get_data', {'p_pin': '1004', 'p_week_start': '2026-12-21'})
check('cancelsTotal 3 now', d.get('cancelsTotal') == 3, str(d.get('cancelsTotal')))

print('== 17. RLS: anon cannot read tables directly ==')
for t in ('bookings', 'cancellations', 'blocked_slots', 'admin_config'):
    st, body = rest_get(t)
    check(f'{t} direct read blocked/empty', st >= 400 or body.strip() in ('[]', '{}'), f'{st} {body[:120]}')

print()
print(f'RESULT: {PASS} passed, {FAIL} failed')
sys.exit(1 if FAIL else 0)
