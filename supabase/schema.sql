-- ============================================================================
--  ⛳ 골프 레슨 예약 (최서인·이원 프로) — Supabase 스키마 / RPC
-- ----------------------------------------------------------------------------
--  · 테이블: bookings(예약내역) · cancellations(취소기록) · blocked_slots(예약불가)
--            holidays(음력·대체·임시 공휴일) · admin_config(관리자 PIN·연동 키, 비공개)
--  · 모든 접근은 security definer RPC 로만. 테이블은 RLS 켜고 정책 없음(직접 접근 차단).
--  · 앱(Code.gs)의 규칙을 그대로 옮겼습니다.
--  · v2(2026-12-20): 회원관리 앱 자동 출석·차감 연동용 lesson_sync_feed,
--    관리자 취소기록 삭제 admin_delete_cancellation 추가.
--    (연동 키 admin_config.sync_key 값은 공개 저장소에 적지 않고 DB에만 저장합니다.)
-- ============================================================================

-- ── 테이블 ──────────────────────────────────────────────────────────────────
create table if not exists public.bookings (
  id bigint generated always as identity primary key,
  date date not null,
  dow text not null default '',
  pro_id text not null check (pro_id in ('choi','won')),
  time text not null check (time ~ '^[0-2][0-9]:[0-5][0-9]$'),
  name text not null,
  last4 text not null default '',
  booked_at timestamptz not null default now(),
  status text not null default '예약'
);
create unique index if not exists bookings_slot_uidx on public.bookings (pro_id, date, time);
create index if not exists bookings_date_idx on public.bookings (date);
create index if not exists bookings_member_idx on public.bookings (name, last4);

create table if not exists public.cancellations (
  id bigint generated always as identity primary key,
  date date not null,
  dow text not null default '',
  pro_id text not null,
  time text not null,
  slot_count int not null default 1,
  name text not null,
  last4 text not null default '',
  cancelled_at timestamptz not null default now(),
  same_day boolean not null default false
);
create index if not exists cancellations_date_idx on public.cancellations (date);
create index if not exists cancellations_member_idx on public.cancellations (name, last4);

create table if not exists public.blocked_slots (
  id bigint generated always as identity primary key,
  date date not null,
  pro_id text,
  all_day boolean not null default false,
  start_time text not null default '',
  end_time text not null default '',
  reason text not null default '',
  created_at timestamptz not null default now()
);
create index if not exists blocked_slots_date_idx on public.blocked_slots (date);

create table if not exists public.holidays (
  date date primary key,
  name text not null
);

create table if not exists public.admin_config (
  key text primary key,
  value text not null
);

alter table public.bookings      enable row level security;
alter table public.cancellations enable row level security;
alter table public.blocked_slots enable row level security;
alter table public.holidays      enable row level security;
alter table public.admin_config  enable row level security;
-- (정책을 만들지 않음 → anon/authenticated 직접 읽기·쓰기 불가. RPC 로만 접근)

-- ── 기본 데이터 ─────────────────────────────────────────────────────────────
insert into public.admin_config(key, value) values ('admin_pin', '1004')
on conflict (key) do nothing;

insert into public.holidays(date, name) values
  ('2026-12-25', '성탄절'),
  ('2027-01-01', '신정'),
  ('2027-02-06', '설날 연휴'),
  ('2027-02-07', '설날'),
  ('2027-02-08', '설날 연휴'),
  ('2027-02-09', '설날 대체공휴일'),
  ('2027-03-01', '삼일절'),
  ('2027-05-01', '노동절'),
  ('2027-05-03', '노동절 대체공휴일'),
  ('2027-05-05', '어린이날'),
  ('2027-05-13', '부처님오신날'),
  ('2027-06-06', '현충일'),
  ('2027-07-17', '제헌절'),
  ('2027-07-19', '제헌절 대체공휴일'),
  ('2027-08-15', '광복절'),
  ('2027-08-16', '광복절 대체공휴일'),
  ('2027-09-14', '추석 연휴'),
  ('2027-09-15', '추석'),
  ('2027-09-16', '추석 연휴'),
  ('2027-10-03', '개천절'),
  ('2027-10-04', '개천절 대체공휴일'),
  ('2027-10-09', '한글날'),
  ('2027-10-11', '한글날 대체공휴일'),
  ('2027-12-25', '성탄절'),
  ('2027-12-27', '성탄절 대체공휴일')
on conflict (date) do nothing;

-- ── 공통 도우미 ─────────────────────────────────────────────────────────────
create or replace function public.fail_json(p_code text, p_message text)
returns jsonb language sql immutable as $$
  select jsonb_build_object('ok', false, 'code', p_code, 'message', p_message)
$$;

create or replace function public.kr_today() returns date
language sql stable as $$
  select (now() at time zone 'Asia/Seoul')::date
$$;

create or replace function public.kr_today_key() returns text
language sql stable as $$
  select to_char(now() at time zone 'Asia/Seoul', 'YYYY-MM-DD')
$$;

create or replace function public.kr_now_key() returns text
language sql stable as $$
  select to_char(now() at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')
$$;

create or replace function public.dow_label(p_date date) returns text
language sql immutable as $$
  select (array['일','월','화','수','목','금','토'])[extract(dow from p_date)::int + 1]
$$;

create or replace function public.short_date(p_date date) returns text
language sql immutable as $$
  select extract(month from p_date)::int::text || '/' || extract(day from p_date)::int::text
$$;

create or replace function public.pro_name(p text) returns text
language sql immutable as $$
  select case when p = 'choi' then '최서인' when p = 'won' then '이원' else '' end
$$;

create or replace function public.pro_period(p text) returns text
language sql immutable as $$
  select case when p = 'choi' then '오전' when p = 'won' then '오후' else '' end
$$;

create or replace function public.pro_id_of(v text) returns text
language sql immutable as $$
  select case
    when s = '' then ''
    when s = 'choi' or position('최서인' in s) > 0 or position('오전' in s) > 0 then 'choi'
    when s = 'won'  or position('이원' in s) > 0 or position('오후' in s) > 0 then 'won'
    else '' end
  from (select btrim(regexp_replace(coalesce(v, ''), '\s+', '', 'g')) as s) x
$$;

create or replace function public.norm_date(v text) returns date
language plpgsql immutable as $$
declare s text;
begin
  if v is null or btrim(v) = '' then return null; end if;
  s := replace(replace(btrim(v), '.', '-'), '/', '-');
  s := regexp_replace(s, '\s+', '', 'g');
  if s !~ '^\d{4}-\d{1,2}-\d{1,2}$' then return null; end if;
  begin
    return s::date;
  exception when others then
    return null;
  end;
end $$;

create or replace function public.norm_time(v text) returns text
language plpgsql immutable as $$
declare s text; m text[];
begin
  if v is null or btrim(v) = '' then return ''; end if;
  s := regexp_replace(btrim(v), '\s+', '', 'g');
  if s ~ '^\d{1,2}:\d{2}$' then
    m := regexp_split_to_array(s, ':');
    return lpad(m[1], 2, '0') || ':' || m[2];
  end if;
  if s ~ '^\d{1,2}$' then return lpad(s, 2, '0') || ':00'; end if;
  if s ~ '^\d{4}$' then return left(s, 2) || ':' || right(s, 2); end if;
  return '';
end $$;

create or replace function public.norm_name(v text) returns text
language sql immutable as $$
  select btrim(regexp_replace(coalesce(v, ''), '\s+', ' ', 'g'))
$$;

create or replace function public.name_key(v text) returns text
language sql immutable as $$
  select regexp_replace(coalesce(v, ''), '\s+', '', 'g')
$$;

create or replace function public.norm_last4(v text) returns text
language sql immutable as $$
  select case when length(d) >= 4 then right(d, 4) else d end
  from (select regexp_replace(coalesce(v, ''), '\D', '', 'g') as d) x
$$;

create or replace function public.is_admin_label(v text) returns boolean
language sql immutable as $$
  select btrim(coalesce(v, '')) in ('마감', '휴무', '예약불가')
$$;

create or replace function public.display_name(v text) returns text
language plpgsql immutable as $$
declare n text := btrim(coalesce(v, ''));
begin
  if public.is_admin_label(n) then return n; end if;
  if char_length(n) <= 1 then return '*'; end if;
  if char_length(n) = 2 then return left(n, 1) || '*'; end if;
  return left(n, 1) || repeat('*', char_length(n) - 2) || right(n, 1);
end $$;

create or replace function public.is_open_reason(reason text) returns boolean
language sql immutable as $$
  select coalesce(reason, '') ~ '^(임시오픈|오픈|해제|허용|열기)'
$$;

-- ── 공휴일 / 시간표 ─────────────────────────────────────────────────────────
create or replace function public.holiday_name(p_date date) returns text
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v text;
begin
  if p_date is null then return ''; end if;
  select h.name into v from public.holidays h where h.date = p_date;
  if v is not null then return v; end if;
  return case to_char(p_date, 'MM-DD')
    when '01-01' then '신정'
    when '03-01' then '삼일절'
    when '05-05' then '어린이날'
    when '06-06' then '현충일'
    when '08-15' then '광복절'
    when '10-03' then '개천절'
    when '10-09' then '한글날'
    when '12-25' then '성탄절'
    else '' end;
end $$;

create or replace function public.is_holiday(p_date date) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select public.holiday_name(p_date) <> ''
$$;

-- 프로별 시간표 블록 (Code.gs PRO_SCHEDULES 와 동일)
create or replace function public.pro_blocks(p_pro text, p_type text)
returns table(block_idx int, label text, from_t text, to_t text)
language sql immutable as $$
  select t.block_idx, t.label, t.from_t, t.to_t
  from (values
    ('choi', 'weekday',  1, '오전', '07:00', '10:40'),
    ('choi', 'weekday',  2, '오후', '12:00', '14:40'),
    ('choi', 'weekday',  3, '저녁', '18:00', '21:40'),
    ('choi', 'saturday', 1, '오전', '09:00', '11:40'),
    ('choi', 'saturday', 2, '오후', '13:00', '16:40'),
    ('won',  'weekday',  1, '오후', '15:00', '22:40'),
    ('won',  'saturday', 1, '오후', '12:00', '18:40')
  ) as t(pro, typ, block_idx, label, from_t, to_t)
  where t.pro = p_pro and t.typ = p_type
  order by t.block_idx
$$;

create or replace function public.slots_for_type(p_pro text, p_type text) returns text[]
language sql stable as $$
  select coalesce(array_agg(to_char(g.m, 'HH24:MI') order by g.m), '{}'::text[])
  from public.pro_blocks(p_pro, p_type) b
  cross join lateral generate_series(
    timestamp '2000-01-01' + b.from_t::time,
    timestamp '2000-01-01' + b.to_t::time,
    interval '20 minutes') as g(m)
$$;

-- 해당 프로/날짜의 시간표 종류: 'weekday' | 'saturday' | 'closed'
create or replace function public.day_type(p_pro text, p_date date) returns text
language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  if public.is_holiday(p_date) then return 'saturday'; end if;
  if extract(dow from p_date)::int in (0, 6) then return 'saturday'; end if;
  return 'weekday';
end $$;

create or replace function public.is_regular_closed(p_date date) returns boolean
language sql immutable as $$
  select extract(dow from p_date)::int in (0, 1)
$$;

-- 2타임 연속 예약이 가능한 '시작' 칸인지 (p_idx 는 0부터)
create or replace function public.is_two_start(p_pro text, p_type text, p_idx int) returns boolean
language sql stable as $$
  with sl as (select public.slots_for_type(p_pro, p_type) as arr)
  select case
    when p_idx < 0 or p_idx + 2 > cardinality(arr) then false
    else (arr[p_idx + 2])::time = (arr[p_idx + 1])::time + interval '20 minutes'
  end
  from sl
$$;

create or replace function public.week_start_for(p_date date) returns date
language sql immutable as $$
  select p_date - ((extract(dow from p_date)::int + 6) % 7)
$$;

create or replace function public.resolve_week_start(p_input text, p_today date) returns date
language plpgsql stable as $$
declare
  base date := public.week_start_for(p_today);
  d date; ws date; idx int;
begin
  d := public.norm_date(p_input);
  if d is null then return base; end if;
  ws := public.week_start_for(d);
  idx := (ws - base) / 7;
  if idx < 0 then idx := 0; end if;
  if idx > 8 then idx := 8; end if;
  return base + idx * 7;
end $$;

-- ── 예약불가 / 임시 오픈 ────────────────────────────────────────────────────
create or replace function public.blocks_json(p_date_from date, p_date_to date)
returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', b.id,
      'date', to_char(b.date, 'YYYY-MM-DD'),
      'pro_id', b.pro_id,
      'all_day', b.all_day,
      'start', b.start_time,
      'end', b.end_time,
      'reason', b.reason
    ) order by b.date, b.start_time, b.id), '[]'::jsonb)
  from public.blocked_slots b
  where (p_date_from is null or b.date >= p_date_from)
    and (p_date_to is null or b.date <= p_date_to)
$$;

-- 한 칸의 상태 → {blocked, reason, opened}
create or replace function public.slot_state(p_blocks jsonb, p_pro text, p_date text, p_time text)
returns jsonb
language plpgsql immutable as $$
declare
  b jsonb; hit boolean;
  res jsonb := jsonb_build_object('blocked', false, 'reason', '', 'opened', false);
begin
  if p_blocks is null then return res; end if;
  for b in select value from jsonb_array_elements(p_blocks) loop
    if coalesce(b->>'date', '') <> p_date then continue; end if;
    if coalesce(b->>'pro_id', '') <> '' and (b->>'pro_id') <> p_pro then continue; end if;
    if coalesce((b->>'all_day')::boolean, false) or coalesce(b->>'start', '') = '' then
      hit := true;
    elsif coalesce(b->>'end', '') = '' then
      hit := p_time >= (b->>'start');
    elsif (b->>'end') <= (b->>'start') then
      hit := p_time = (b->>'start');
    else
      hit := p_time >= (b->>'start') and p_time < (b->>'end');
    end if;
    if not hit then continue; end if;
    if public.is_open_reason(b->>'reason') then
      res := jsonb_set(res, '{opened}', 'true'::jsonb);
    elsif not (res->>'blocked')::boolean then
      res := jsonb_set(res, '{blocked}', 'true'::jsonb);
      res := jsonb_set(res, '{reason}', to_jsonb(coalesce(b->>'reason', '')));
    end if;
  end loop;
  return res;
end $$;

-- ── 회원용: 한 주 데이터 ────────────────────────────────────────────────────
create or replace function public.member_week(p_week_start text)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_today date := public.kr_today();
  v_ws date; v_we date; v_bookings jsonb; v_blocks jsonb;
begin
  v_ws := public.resolve_week_start(p_week_start, v_today);
  v_we := v_ws + 6;

  select coalesce(jsonb_agg(jsonb_build_object(
      'pro', b.pro_id,
      'date', to_char(b.date, 'YYYY-MM-DD'),
      'time', b.time,
      'name', public.display_name(b.name)
    ) order by b.date, b.time), '[]'::jsonb)
    into v_bookings
  from public.bookings b
  where b.date between v_ws and v_we;

  v_blocks := public.blocks_json(v_ws, v_we);

  return jsonb_build_object(
    'ok', true,
    'today', public.kr_today_key(),
    'now', public.kr_now_key(),
    'weekStart', to_char(v_ws, 'YYYY-MM-DD'),
    'bookings', v_bookings,
    'blocks', v_blocks
  );
end $$;

-- ── 회원 예약 ───────────────────────────────────────────────────────────────
create or replace function public.book_lesson(p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_name text; v_last4 text; v_pro text; v_date date; v_time text; v_duration int;
  v_type text; v_slots text[]; v_idx int; v_times text[];
  v_now text; v_today_key text; v_blocks jsonb; v_st jsonb;
  v_t text; v_cnt int; v_overlap boolean; v_adjacent boolean;
  v_dow text; v_date_s text; v_end_t text; v_msg text; v_reason text;
begin
  v_name := public.norm_name(p_payload->>'name');
  v_last4 := public.norm_last4(p_payload->>'last4');
  v_pro := public.pro_id_of(p_payload->>'pro');
  v_date := public.norm_date(p_payload->>'date');
  v_time := public.norm_time(p_payload->>'time');
  v_duration := case when (p_payload->>'duration') = '2' then 2 else 1 end;

  if v_name = '' then return public.fail_json('INVALID_NAME', '회원 이름을 입력해 주세요.'); end if;
  if char_length(v_name) > 20 then return public.fail_json('INVALID_NAME', '이름은 20자 이내로 입력해 주세요.'); end if;
  if v_last4 !~ '^\d{4}$' then return public.fail_json('INVALID_PHONE', '연락처 뒷 4자리를 숫자 4자리로 입력해 주세요.'); end if;
  if v_pro = '' then return public.fail_json('INVALID_PRO', '담당 프로를 선택해 주세요.'); end if;
  if v_date is null then return public.fail_json('INVALID_DATE', '날짜를 선택해 주세요.'); end if;
  if v_time = '' then return public.fail_json('INVALID_TIME', '시간을 선택해 주세요.'); end if;

  v_type := public.day_type(v_pro, v_date);
  if v_type = 'closed' then
    return public.fail_json('CLOSED_DAY',
      case when public.holiday_name(v_date) <> ''
        then to_char(v_date, 'YYYY-MM-DD') || '(' || public.holiday_name(v_date) || ')은 ' || public.pro_name(v_pro) || ' 프로 레슨이 없습니다.'
        else '일요일·월요일은 휴무입니다.' end);
  end if;

  v_slots := public.slots_for_type(v_pro, v_type);
  v_idx := array_position(v_slots, v_time) - 1;
  if v_idx is null or v_idx < 0 then
    return public.fail_json('INVALID_TIME', '선택한 시간은 ' || public.pro_name(v_pro) || ' 프로의 레슨 시간이 아닙니다.');
  end if;

  v_date_s := to_char(v_date, 'YYYY-MM-DD');
  perform pg_advisory_xact_lock(hashtext('book|' || v_date_s || '|' || public.name_key(v_name) || '|' || v_last4));

  v_now := public.kr_now_key();
  v_today_key := public.kr_today_key();

  v_times := array[v_time];
  if v_duration = 2 then
    if not public.is_two_start(v_pro, v_type, v_idx) then
      return public.fail_json('INVALID_DURATION',
        '이 시간은 2타임 연속 예약이 불가합니다. 휴게시간 직전이거나 그날 마지막 타임입니다. 1타임으로 예약해 주세요.');
    end if;
    v_times := array[v_time, v_slots[v_idx + 2]];
  end if;

  -- 하루 예약 횟수 제한 (두 프로 합산) — MAX_DAILY_BOOKINGS = 1
  select count(*), coalesce(bool_or(b.time = any(v_times)), false)
    into v_cnt, v_overlap
  from public.bookings b
  where b.date = v_date and b.last4 = v_last4
    and public.name_key(b.name) = public.name_key(v_name)
    and not public.is_admin_label(b.name);

  if v_cnt > 0 and not v_overlap then
    select exists(
      select 1 from public.bookings b
      where b.date = v_date and b.pro_id = v_pro and b.last4 = v_last4
        and public.name_key(b.name) = public.name_key(v_name)
        and not public.is_admin_label(b.name)
        and (b.time::time + interval '20 minutes' = v_times[1]::time
             or (v_times[array_length(v_times, 1)]::time + interval '20 minutes') = b.time::time)
    ) into v_adjacent;
    if v_adjacent then
      return public.fail_json('ADJACENT_BOOKING',
        '같은 날에는 떨어뜨려 두 번 예약할 수 없습니다. 2타임을 이어서 하려면 [내 예약]에서 기존 예약을 취소한 뒤 [2타임 연속]으로 다시 예약해 주세요.');
    end if;
    return public.fail_json('DAILY_LIMIT',
      '하루에 한 번(붙여서 최대 2타임·40분)만 예약할 수 있습니다. (해당 날짜에 이미 예약이 있습니다.)');
  end if;

  v_blocks := public.blocks_json(null, null);

  foreach v_t in array v_times loop
    if (v_date_s || ' ' || v_t) <= v_now then
      return public.fail_json('PAST_SLOT', '이미 지난 시간입니다. 새로고침 후 다시 선택해 주세요.');
    end if;
    if exists(select 1 from public.bookings b where b.pro_id = v_pro and b.date = v_date and b.time = v_t) then
      return public.fail_json('SLOT_TAKEN', v_t || ' 시간은 방금 다른 회원이 예약했습니다. 새로고침 후 다시 선택해 주세요.');
    end if;
    v_st := public.slot_state(v_blocks, v_pro, v_date_s, v_t);
    if (v_st->>'blocked')::boolean then
      v_reason := coalesce(v_st->>'reason', '');
      v_msg := v_t || ' 시간은 예약을 받지 않습니다.'
        || case when v_reason <> '' then ' (' || v_reason || ')' else '' end
        || ' 새로고침 후 다른 시간을 선택해 주세요.';
      return public.fail_json('BLOCKED', v_msg);
    end if;
    if public.is_regular_closed(v_date) and not coalesce((v_st->>'opened')::boolean, false) then
      return public.fail_json('CLOSED_DAY', public.dow_label(v_date) || '요일은 정기휴무입니다. 프로가 임시로 연 시간만 예약할 수 있습니다.');
    end if;
  end loop;

  begin
    foreach v_t in array v_times loop
      insert into public.bookings(date, dow, pro_id, time, name, last4, booked_at, status)
      values (v_date, public.dow_label(v_date), v_pro, v_t, v_name, v_last4, now(), '예약');
    end loop;
  exception when unique_violation then
    return public.fail_json('SLOT_TAKEN', '방금 다른 회원이 예약했습니다. 새로고침 후 다시 선택해 주세요.');
  end;

  v_dow := public.dow_label(v_date);
  v_end_t := left((v_times[array_length(v_times, 1)]::time + interval '20 minutes')::text, 5);

  return jsonb_build_object(
    'ok', true,
    'message', '예약이 완료되었습니다.',
    'booked', jsonb_build_object(
      'pro', v_pro, 'proName', public.pro_name(v_pro), 'period', public.pro_period(v_pro),
      'date', v_date_s, 'dow', v_dow, 'dateLabel', public.short_date(v_date),
      'start', v_times[1], 'end', v_end_t, 'duration', v_duration,
      'slots', to_jsonb(v_times), 'name', public.display_name(v_name)
    )
  );
end $$;

-- ── 회원 취소 ───────────────────────────────────────────────────────────────
create or replace function public.cancel_lesson(p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_name text; v_last4 text; v_pro text; v_date date; v_date_s text; v_time text;
  v_now text; v_today_key text; v_same_day boolean;
  v_times text[]; v_names text[];
  v_i int; v_n int; v_lo int; v_hi int;
  v_start text; v_last text; v_end text; v_first_name text; v_cnt int;
begin
  v_name := public.norm_name(p_payload->>'name');
  v_last4 := public.norm_last4(p_payload->>'last4');
  v_pro := public.pro_id_of(p_payload->>'pro');
  v_date := public.norm_date(p_payload->>'date');
  v_time := public.norm_time(p_payload->>'time');

  if v_name = '' or v_last4 !~ '^\d{4}$' then
    return public.fail_json('AUTH_FAIL', '이름과 연락처 뒷 4자리를 정확히 입력해 주세요.');
  end if;
  if v_pro = '' or v_date is null or v_time = '' then
    return public.fail_json('INVALID_INPUT', '취소할 예약을 선택해 주세요.');
  end if;

  v_date_s := to_char(v_date, 'YYYY-MM-DD');
  perform pg_advisory_xact_lock(hashtext('book|' || v_date_s || '|' || public.name_key(v_name) || '|' || v_last4));

  select array_agg(b.time order by b.time), array_agg(b.name order by b.time)
    into v_times, v_names
  from public.bookings b
  where b.pro_id = v_pro and b.date = v_date and b.last4 = v_last4
    and public.name_key(b.name) = public.name_key(v_name)
    and not public.is_admin_label(b.name);

  if v_times is null then
    return public.fail_json('NOT_FOUND', '해당 예약을 찾지 못했습니다. 이름과 연락처 뒷 4자리를 확인해 주세요.');
  end if;

  v_n := array_length(v_times, 1);
  v_i := array_position(v_times, v_time);
  if v_i is null then
    return public.fail_json('NOT_FOUND', '해당 예약을 찾지 못했습니다. 이름과 연락처 뒷 4자리를 확인해 주세요.');
  end if;

  -- 연속된 칸을 한 건으로 묶기
  v_lo := v_i;
  while v_lo > 1 and (v_times[v_lo - 1])::time + interval '20 minutes' = (v_times[v_lo])::time loop
    v_lo := v_lo - 1;
  end loop;
  v_hi := v_i;
  while v_hi < v_n and (v_times[v_hi])::time + interval '20 minutes' = (v_times[v_hi + 1])::time loop
    v_hi := v_hi + 1;
  end loop;

  v_start := v_times[v_lo];
  v_last := v_times[v_hi];
  v_end := left((v_last::time + interval '20 minutes')::text, 5);
  v_now := public.kr_now_key();
  v_today_key := public.kr_today_key();

  if (v_date_s || ' ' || v_end) <= v_now then
    return public.fail_json('PAST_SLOT', '이미 지난 수업은 앱에서 취소할 수 없습니다. 프로에게 직접 연락해 주세요.');
  end if;

  v_same_day := (v_date_s = v_today_key);
  v_first_name := v_names[v_lo];
  v_cnt := v_hi - v_lo + 1;

  delete from public.bookings b
  where b.pro_id = v_pro and b.date = v_date
    and b.time = any(v_times[v_lo:v_hi])
    and b.last4 = v_last4
    and public.name_key(b.name) = public.name_key(v_name);

  insert into public.cancellations(date, dow, pro_id, time, slot_count, name, last4, cancelled_at, same_day)
  values (v_date, public.dow_label(v_date), v_pro, v_start || '~' || v_end, v_cnt,
          v_first_name, v_last4, now(), v_same_day);

  return jsonb_build_object(
    'ok', true,
    'sameDay', v_same_day,
    'message', case when v_same_day
      then '당일 취소로 처리되었습니다. 안내드린 대로 당일 취소는 ' || v_cnt || '회 차감됩니다.'
      else '예약이 취소되었습니다. 비워진 시간은 다른 회원이 예약할 수 있습니다.' end,
    'cancelled', jsonb_build_object(
      'pro', v_pro, 'proName', public.pro_name(v_pro),
      'date', v_date_s, 'dow', public.dow_label(v_date), 'dateLabel', public.short_date(v_date),
      'start', v_start, 'end', v_end, 'duration', v_cnt
    )
  );
end $$;

-- ── 회원: 내 예약 조회 ──────────────────────────────────────────────────────
create or replace function public.get_my_bookings(p_payload jsonb)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_name text; v_last4 text; v_now text; v_today_key text;
  v_list jsonb; v_cancel_count int; v_cur_month text;
begin
  v_name := public.norm_name(p_payload->>'name');
  v_last4 := public.norm_last4(p_payload->>'last4');
  if v_name = '' then return public.fail_json('INVALID_NAME', '이름을 입력해 주세요.'); end if;
  if v_last4 !~ '^\d{4}$' then return public.fail_json('INVALID_PHONE', '연락처 뒷 4자리를 숫자 4자리로 입력해 주세요.'); end if;

  v_now := public.kr_now_key();
  v_today_key := public.kr_today_key();

  with mine as (
    select b.pro_id, b.date, b.time
    from public.bookings b
    where b.last4 = v_last4
      and public.name_key(b.name) = public.name_key(v_name)
      and not public.is_admin_label(b.name)
  ),
  ordered as (
    select m.*,
      lag(m.time) over (partition by m.pro_id, m.date order by m.time) as prev_t
    from mine m
  ),
  grp as (
    select o.*,
      sum(case when o.prev_t is null or (o.time::time <> o.prev_t::time + interval '20 minutes') then 1 else 0 end)
        over (partition by o.pro_id, o.date order by o.time) as gid
    from ordered o
  ),
  grouped as (
    select g.pro_id, g.date, min(g.time) as start_t, max(g.time) as last_t, count(*)::int as duration
    from grp g
    group by g.pro_id, g.date, g.gid
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'pro', x.pro_id,
      'proName', public.pro_name(x.pro_id),
      'period', public.pro_period(x.pro_id),
      'date', to_char(x.date, 'YYYY-MM-DD'),
      'dow', public.dow_label(x.date),
      'dateLabel', public.short_date(x.date),
      'start', x.start_t,
      'end', x.end_t,
      'duration', x.duration,
      'sameDay', (to_char(x.date, 'YYYY-MM-DD') = v_today_key)
    ) order by x.date, x.start_t), '[]'::jsonb)
    into v_list
  from (
    select g.*, left((g.last_t::time + interval '20 minutes')::text, 5) as end_t
    from grouped g
    where (to_char(g.date, 'YYYY-MM-DD') || ' ' || left((g.last_t::time + interval '20 minutes')::text, 5)) > v_now
  ) x;

  v_cur_month := to_char(now() at time zone 'Asia/Seoul', 'YYYY-MM');
  select count(*) into v_cancel_count
  from public.cancellations c
  where c.same_day and c.last4 = v_last4
    and public.name_key(c.name) = public.name_key(v_name)
    and to_char(c.cancelled_at at time zone 'Asia/Seoul', 'YYYY-MM') = v_cur_month;

  return jsonb_build_object(
    'ok', true, 'name', v_name, 'bookings', v_list, 'sameDayCancelCount', v_cancel_count
  );
end $$;

-- ── 관리자: PIN 확인 ────────────────────────────────────────────────────────
create or replace function public.admin_check_pin(p_pin text) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists(select 1 from public.admin_config c where c.key = 'admin_pin' and c.value = coalesce(p_pin, ''))
$$;

-- ── 관리자: 레슨 횟수 집계 (프로별 · 월별 · 일별) ──────────────────────────
create or replace function public.lesson_stats(p_today date)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_days jsonb;
  v_months jsonb := '{}'::jsonb;
  v_totals jsonb := jsonb_build_object('choi',0,'won',0,'choiCancel',0,'wonCancel',0,
                                       'choiTotal',0,'wonTotal',0,'total',0,'choiCount',0,'wonCount',0);
  r jsonb; mo jsonb; mk text; k text;
  v_keys text[] := array['choi','won','choiCancel','wonCancel','choiTotal','wonTotal','total','choiCount','wonCount'];
begin
  with valid as (
    select b.date as d, b.pro_id as pro, b.name as nm, b.last4 as l4, b.time as t
    from public.bookings b
    where b.pro_id in ('choi','won') and not public.is_admin_label(b.name)
  ),
  seq as (
    select d, pro, nm, l4, t,
      case when lag(t) over (partition by pro, d, nm, l4 order by t) is null
             or t::time <> (lag(t) over (partition by pro, d, nm, l4 order by t))::time + interval '20 minutes'
           then 1 else 0 end as newgrp
    from valid
  ),
  cnt as (
    select d, pro, count(*)::int as slots, sum(newgrp)::int as groups from seq group by d, pro
  ),
  sdc as (
    select c.date as d, c.pro_id as pro, sum(c.slot_count)::int as slots
    from public.cancellations c
    where c.same_day and c.pro_id in ('choi','won')
    group by c.date, c.pro_id
  ),
  keys as (
    select d, pro from cnt
    union
    select d, pro from sdc
  ),
  merged as (
    select k.d, k.pro,
      coalesce(cn.slots, 0) as lesson, coalesce(cn.groups, 0) as groups, coalesce(sc.slots, 0) as cancel
    from keys k
    left join cnt cn on cn.d = k.d and cn.pro = k.pro
    left join sdc sc on sc.d = k.d and sc.pro = k.pro
  ),
  days as (
    select d,
      coalesce(sum(case when pro = 'choi' then lesson end), 0)::int as choi,
      coalesce(sum(case when pro = 'won'  then lesson end), 0)::int as won,
      coalesce(sum(case when pro = 'choi' then cancel end), 0)::int as choi_cancel,
      coalesce(sum(case when pro = 'won'  then cancel end), 0)::int as won_cancel,
      coalesce(sum(case when pro = 'choi' then groups end), 0)::int as choi_count,
      coalesce(sum(case when pro = 'won'  then groups end), 0)::int as won_count
    from merged group by d
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'date', to_char(d, 'YYYY-MM-DD'),
      'dow', public.dow_label(d),
      'choi', choi, 'won', won,
      'choiCancel', choi_cancel, 'wonCancel', won_cancel,
      'choiTotal', choi + choi_cancel, 'wonTotal', won + won_cancel,
      'total', choi + won + choi_cancel + won_cancel,
      'choiCount', choi_count, 'wonCount', won_count
    ) order by d), '[]'::jsonb)
    into v_days
  from days;

  for r in select value from jsonb_array_elements(v_days) loop
    mk := left(r->>'date', 7);
    mo := coalesce(v_months->mk, jsonb_build_object('month', mk, 'choi',0,'won',0,'choiCancel',0,'wonCancel',0,
      'choiTotal',0,'wonTotal',0,'total',0,'choiCount',0,'wonCount',0,'days',0));
    foreach k in array v_keys loop
      mo := jsonb_set(mo, array[k], to_jsonb((mo->>k)::int + (r->>k)::int));
      v_totals := jsonb_set(v_totals, array[k], to_jsonb((v_totals->>k)::int + (r->>k)::int));
    end loop;
    mo := jsonb_set(mo, '{days}', to_jsonb((mo->>'days')::int + 1));
    v_months := jsonb_set(v_months, array[mk], mo);
  end loop;

  select coalesce(jsonb_agg(value order by key), '[]'::jsonb) into v_months from jsonb_each(v_months);

  return jsonb_build_object(
    'unit', 'slot', 'slotMinutes', 20, 'today', to_char(p_today, 'YYYY-MM-DD'),
    'days', v_days, 'months', v_months, 'totals', v_totals
  );
end $$;

-- ── 관리자: 한 주 + 예약불가 + 취소기록 + 레슨횟수 ──────────────────────────
create or replace function public.admin_get_data(p_pin text, p_week_start text)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_today date := public.kr_today();
  v_ws date; v_we date;
  v_bookings jsonb; v_blocks jsonb; v_cancels jsonb;
  v_total int; v_same int; v_bypro jsonb; v_stats jsonb;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;

  v_ws := public.resolve_week_start(p_week_start, v_today);
  v_we := v_ws + 6;

  select coalesce(jsonb_agg(jsonb_build_object(
      'pro', b.pro_id,
      'date', to_char(b.date, 'YYYY-MM-DD'),
      'time', b.time,
      'name', b.name,
      'last4', b.last4,
      'bookedAt', to_char(b.booked_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')
    ) order by b.date, b.time), '[]'::jsonb)
    into v_bookings
  from public.bookings b
  where b.date between v_ws and v_we;

  v_blocks := public.blocks_json(null, null);

  select coalesce(jsonb_agg(x.obj order by x.id desc), '[]'::jsonb)
    into v_cancels
  from (
    select c.id, jsonb_build_object(
      'row', c.id,
      'date', to_char(c.date, 'YYYY-MM-DD'),
      'dateLabel', public.short_date(c.date),
      'dow', public.dow_label(c.date),
      'proId', c.pro_id,
      'proName', public.pro_name(c.pro_id),
      'time', c.time,
      'slots', c.slot_count,
      'name', c.name,
      'last4', c.last4,
      'cancelledAt', to_char(c.cancelled_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI'),
      'sameDay', c.same_day
    ) as obj
    from public.cancellations c
    order by c.id desc
    limit 400
  ) x;

  select count(*), count(*) filter (where same_day) into v_total, v_same from public.cancellations;

  select jsonb_object_agg(t.pro_id, jsonb_build_object('total', t.total, 'sameDay', t.sm))
    into v_bypro
  from (
    select c.pro_id, count(*)::int as total, (count(*) filter (where c.same_day))::int as sm
    from public.cancellations c group by c.pro_id
  ) t;
  v_bypro := coalesce(v_bypro, '{}'::jsonb);

  v_stats := public.lesson_stats(v_today);

  return jsonb_build_object(
    'ok', true, 'admin', true,
    'today', public.kr_today_key(),
    'now', public.kr_now_key(),
    'weekStart', to_char(v_ws, 'YYYY-MM-DD'),
    'bookings', v_bookings,
    'blocks', v_blocks,
    'cancels', v_cancels,
    'cancelsTotal', v_total,
    'cancelsSameDay', v_same,
    'cancelsByPro', v_bypro,
    'lessonStats', v_stats
  );
end $$;

-- ── 관리자: 엑셀 백업 — 전체 예약 · 취소 · 차단 내역 (주/건수 제한 없음) ────────
create or replace function public.admin_export_all(p_pin text)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_bookings jsonb; v_cancels jsonb; v_blocks jsonb;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', b.id,
      'date', to_char(b.date, 'YYYY-MM-DD'),
      'dow', public.dow_label(b.date),
      'pro', b.pro_id,
      'proName', public.pro_name(b.pro_id),
      'time', b.time,
      'name', b.name,
      'last4', b.last4,
      'status', b.status,
      'bookedAt', to_char(b.booked_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')
    ) order by b.date, b.time, b.pro_id, b.id), '[]'::jsonb)
    into v_bookings
  from public.bookings b;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id,
      'date', to_char(c.date, 'YYYY-MM-DD'),
      'dow', public.dow_label(c.date),
      'pro', c.pro_id,
      'proName', public.pro_name(c.pro_id),
      'time', c.time,
      'slots', c.slot_count,
      'name', c.name,
      'last4', c.last4,
      'sameDay', c.same_day,
      'cancelledAt', to_char(c.cancelled_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')
    ) order by c.date, c.time, c.pro_id, c.id), '[]'::jsonb)
    into v_cancels
  from public.cancellations c;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', b.id,
      'date', to_char(b.date, 'YYYY-MM-DD'),
      'dow', public.dow_label(b.date),
      'pro', coalesce(b.pro_id, ''),
      'proName', coalesce(public.pro_name(b.pro_id), ''),
      'allDay', b.all_day,
      'start', b.start_time,
      'end', b.end_time,
      'reason', b.reason,
      'open', public.is_open_reason(b.reason),
      'createdAt', to_char(b.created_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')
    ) order by b.date, b.start_time, b.id), '[]'::jsonb)
    into v_blocks
  from public.blocked_slots b;

  return jsonb_build_object(
    'ok', true,
    'exportedAt', public.kr_now_key(),
    'today', public.kr_today_key(),
    'bookings', v_bookings,
    'cancels', v_cancels,
    'blocks', v_blocks
  );
end $$;

-- ── 관리자: 대리 예약 (하루 1회 제한 없음, 정기휴무 시간도 저장) ────────────
create or replace function public.admin_book_lesson(p_pin text, p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_name text; v_raw4 text; v_last4 text; v_pro text; v_date date; v_time text; v_duration int;
  v_type text; v_slots text[]; v_idx int; v_times text[];
  v_now text; v_blocks jsonb; v_st jsonb; v_t text; v_date_s text;
  v_dow text; v_end_t text; v_msg text; v_reason text; v_reg_note text; v_st0 jsonb;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;

  v_name := public.norm_name(p_payload->>'name');
  v_raw4 := regexp_replace(coalesce(p_payload->>'last4', ''), '\D', '', 'g');
  v_last4 := case when v_raw4 = '' then '0000' else public.norm_last4(v_raw4) end;
  v_pro := public.pro_id_of(p_payload->>'pro');
  v_date := public.norm_date(p_payload->>'date');
  v_time := public.norm_time(p_payload->>'time');
  v_duration := case when (p_payload->>'duration') = '2' then 2 else 1 end;

  if v_name = '' then return public.fail_json('INVALID_NAME', '회원 이름을 입력해 주세요.'); end if;
  if char_length(v_name) > 20 then return public.fail_json('INVALID_NAME', '이름은 20자 이내로 입력해 주세요.'); end if;
  if v_raw4 <> '' and v_last4 !~ '^\d{4}$' then return public.fail_json('INVALID_PHONE', '연락처 뒷 4자리는 숫자 4자리로 입력해 주세요.'); end if;
  if v_pro = '' then return public.fail_json('INVALID_PRO', '담당 프로를 선택해 주세요.'); end if;
  if v_date is null then return public.fail_json('INVALID_DATE', '날짜를 선택해 주세요.'); end if;
  if v_time = '' then return public.fail_json('INVALID_TIME', '시간을 선택해 주세요.'); end if;

  v_type := public.day_type(v_pro, v_date);
  if v_type = 'closed' then
    return public.fail_json('CLOSED_DAY',
      case when public.holiday_name(v_date) <> ''
        then to_char(v_date, 'YYYY-MM-DD') || '(' || public.holiday_name(v_date) || ')은 ' || public.pro_name(v_pro) || ' 프로 레슨이 없습니다.'
        else '일요일·월요일은 휴무입니다.' end);
  end if;

  v_slots := public.slots_for_type(v_pro, v_type);
  v_idx := array_position(v_slots, v_time) - 1;
  if v_idx is null or v_idx < 0 then
    return public.fail_json('INVALID_TIME', '선택한 시간은 ' || public.pro_name(v_pro) || ' 프로의 레슨 시간이 아닙니다.');
  end if;

  v_date_s := to_char(v_date, 'YYYY-MM-DD');
  perform pg_advisory_xact_lock(hashtext('book|' || v_date_s || '|admin'));

  v_now := public.kr_now_key();
  v_times := array[v_time];
  if v_duration = 2 then
    if not public.is_two_start(v_pro, v_type, v_idx) then
      return public.fail_json('INVALID_DURATION', '이 시간은 2타임 연속 예약이 불가합니다. 1타임으로 예약해 주세요.');
    end if;
    v_times := array[v_time, v_slots[v_idx + 2]];
  end if;

  v_blocks := public.blocks_json(null, null);
  foreach v_t in array v_times loop
    if (v_date_s || ' ' || v_t) <= v_now then
      return public.fail_json('PAST_SLOT', '이미 지난 시간입니다. 새로고침 후 다시 선택해 주세요.');
    end if;
    if exists(select 1 from public.bookings b where b.pro_id = v_pro and b.date = v_date and b.time = v_t) then
      return public.fail_json('SLOT_TAKEN', v_t || ' 시간은 이미 예약이 있습니다. 새로고침 후 다시 선택해 주세요.');
    end if;
    v_st := public.slot_state(v_blocks, v_pro, v_date_s, v_t);
    if (v_st->>'blocked')::boolean then
      v_reason := coalesce(v_st->>'reason', '');
      v_msg := v_t || ' 시간은 예약불가로 막혀 있습니다.'
        || case when v_reason <> '' then ' (' || v_reason || ')' else '' end
        || ' [예약불가 관리]에서 해제한 뒤 예약해 주세요.';
      return public.fail_json('BLOCKED', v_msg);
    end if;
    -- 정기휴무는 관리자 대리예약이면 그대로 저장
  end loop;

  v_st0 := public.slot_state(v_blocks, v_pro, v_date_s, v_times[1]);
  v_reg_note := case when public.is_regular_closed(v_date) and not coalesce((v_st0->>'opened')::boolean, false)
    then ' (정기휴무 시간에 넣은 대리 예약)' else '' end;

  begin
    foreach v_t in array v_times loop
      insert into public.bookings(date, dow, pro_id, time, name, last4, booked_at, status)
      values (v_date, public.dow_label(v_date), v_pro, v_t, v_name, v_last4, now(), '예약');
    end loop;
  exception when unique_violation then
    return public.fail_json('SLOT_TAKEN', '방금 예약이 들어왔습니다. 새로고침 후 다시 선택해 주세요.');
  end;

  v_dow := public.dow_label(v_date);
  v_end_t := left((v_times[array_length(v_times, 1)]::time + interval '20 minutes')::text, 5);

  return jsonb_build_object(
    'ok', true,
    'message', v_name || '님 ' || public.short_date(v_date) || ' ' || v_times[1] || ' 대리 예약을 저장했습니다.' || v_reg_note,
    'booked', jsonb_build_object(
      'pro', v_pro, 'proName', public.pro_name(v_pro), 'period', public.pro_period(v_pro),
      'date', v_date_s, 'dow', v_dow, 'dateLabel', public.short_date(v_date),
      'start', v_times[1], 'end', v_end_t, 'duration', v_duration,
      'slots', to_jsonb(v_times), 'name', v_name, 'last4', v_last4
    )
  );
end $$;

-- ── 관리자: 취소 ────────────────────────────────────────────────────────────
create or replace function public.admin_cancel_lesson(p_pin text, p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_pro text; v_date date; v_date_s text; v_time text;
  v_times text[]; v_names text[]; v_last4s text[];
  v_i int; v_n int; v_lo int; v_hi int; v_start text; v_last text; v_end text;
  v_same_day boolean; v_cnt int; v_name text; v_last4 text;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;

  v_pro := public.pro_id_of(p_payload->>'pro');
  v_date := public.norm_date(p_payload->>'date');
  v_time := public.norm_time(p_payload->>'time');
  if v_pro = '' or v_date is null or v_time = '' then
    return public.fail_json('INVALID_INPUT', '취소할 예약을 선택해 주세요.');
  end if;

  v_date_s := to_char(v_date, 'YYYY-MM-DD');
  perform pg_advisory_xact_lock(hashtext('book|' || v_date_s || '|admin'));

  -- 그 시간의 예약자 (이름+뒷자리) 찾기
  select b.name, b.last4 into v_name, v_last4
  from public.bookings b
  where b.pro_id = v_pro and b.date = v_date and b.time = v_time
    and not public.is_admin_label(b.name)
  limit 1;
  if v_name is null then
    return public.fail_json('NOT_FOUND', '해당 시간에 예약이 없습니다. 새로고침 후 다시 시도해 주세요.');
  end if;

  select array_agg(b.time order by b.time), array_agg(b.name order by b.time)
    into v_times, v_names
  from public.bookings b
  where b.pro_id = v_pro and b.date = v_date and b.last4 = v_last4
    and public.name_key(b.name) = public.name_key(v_name)
    and not public.is_admin_label(b.name);

  v_n := array_length(v_times, 1);
  v_i := array_position(v_times, v_time);
  v_lo := v_i;
  while v_lo > 1 and (v_times[v_lo - 1])::time + interval '20 minutes' = (v_times[v_lo])::time loop
    v_lo := v_lo - 1;
  end loop;
  v_hi := v_i;
  while v_hi < v_n and (v_times[v_hi])::time + interval '20 minutes' = (v_times[v_hi + 1])::time loop
    v_hi := v_hi + 1;
  end loop;

  v_start := v_times[v_lo];
  v_last := v_times[v_hi];
  v_end := left((v_last::time + interval '20 minutes')::text, 5);
  v_cnt := v_hi - v_lo + 1;
  v_same_day := (v_date_s = public.kr_today_key());

  delete from public.bookings b
  where b.pro_id = v_pro and b.date = v_date
    and b.time = any(v_times[v_lo:v_hi])
    and b.last4 = v_last4
    and public.name_key(b.name) = public.name_key(v_name);

  insert into public.cancellations(date, dow, pro_id, time, slot_count, name, last4, cancelled_at, same_day)
  values (v_date, public.dow_label(v_date), v_pro, v_start || '~' || v_end, v_cnt,
          v_names[v_lo], v_last4, now(), v_same_day);

  return jsonb_build_object(
    'ok', true,
    'message', case when v_same_day
      then '당일 취소로 처리되었습니다. 안내드린 대로 당일 취소는 ' || v_cnt || '회 차감됩니다.'
      else '예약이 취소되었습니다. 비워진 시간은 다른 회원이 예약할 수 있습니다.' end,
    'cancelled', jsonb_build_object(
      'pro', v_pro, 'proName', public.pro_name(v_pro),
      'date', v_date_s, 'dow', public.dow_label(v_date), 'dateLabel', public.short_date(v_date),
      'start', v_start, 'end', v_end, 'duration', v_cnt
    )
  );
end $$;

-- ── 관리자: 예약불가 / 임시 오픈 추가 ──────────────────────────────────────
create or replace function public.admin_add_block(p_pin text, p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_is_open boolean; v_date date; v_date_s text;
  v_pro_raw text; v_pro_key text; v_all boolean; v_pro text;
  v_all_day boolean; v_start text; v_end text; v_end_raw text;
  v_reason text; v_sheet_reason text; v_label text; v_span text; v_id bigint;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;

  v_is_open := coalesce((p_payload->>'open')::boolean, false);
  v_date := public.norm_date(p_payload->>'date');
  if v_date is null then return public.fail_json('INVALID_DATE', '날짜를 선택해 주세요.'); end if;

  v_pro_raw := btrim(coalesce(p_payload->>'pro', ''));
  v_pro_key := regexp_replace(v_pro_raw, '\s+', '', 'g');
  v_all := (v_pro_key = '' or lower(v_pro_key) = 'all' or v_pro_key = '전체');
  v_pro := case when v_all then null else public.pro_id_of(v_pro_key) end;
  if not v_all and (v_pro is null or v_pro = '') then
    return public.fail_json('INVALID_PRO', '담당 프로를 선택해 주세요.');
  end if;

  v_all_day := coalesce((p_payload->>'allDay')::boolean, false);
  v_start := ''; v_end := '';
  if not v_all_day then
    v_start := public.norm_time(p_payload->>'start');
    if v_start = '' then return public.fail_json('INVALID_TIME', '시작 시간을 입력해 주세요. (종일이면 [종일]을 선택)'); end if;
    v_end_raw := btrim(coalesce(p_payload->>'end', ''));
    v_end := public.norm_time(v_end_raw);
    if v_end_raw <> '' and v_end = '' then
      return public.fail_json('INVALID_TIME', '종료 시간을 HH:MM 형식으로 입력해 주세요.');
    end if;
    if v_end <> '' and v_end < v_start then
      return public.fail_json('INVALID_TIME', '종료 시간은 시작 시간보다 빠를 수 없습니다.');
    end if;
  end if;

  v_reason := btrim(regexp_replace(coalesce(p_payload->>'reason', ''), '\s+', ' ', 'g'));
  if char_length(v_reason) > 60 then return public.fail_json('INVALID_REASON', '사유는 60자 이내로 입력해 주세요.'); end if;

  v_sheet_reason := v_reason;
  if v_is_open then
    v_sheet_reason := case when v_reason <> '' and not public.is_open_reason(v_reason) then '임시오픈: ' || v_reason
                           when v_reason = '' then '임시오픈' else v_reason end;
    if char_length(v_sheet_reason) > 60 then
      return public.fail_json('INVALID_REASON', '사유는 60자 이내로 입력해 주세요. ("임시오픈"이 앞에 붙습니다)');
    end if;
  end if;

  insert into public.blocked_slots(date, pro_id, all_day, start_time, end_time, reason)
  values (v_date, v_pro, v_all_day, case when v_all_day then '' else v_start end, case when v_all_day then '' else v_end end, v_sheet_reason)
  returning id into v_id;

  v_date_s := to_char(v_date, 'YYYY-MM-DD');
  v_label := coalesce(public.pro_name(v_pro), '전체');
  v_span := case when v_all_day then '종일'
                 else v_start || case when v_end <> '' and v_end <> v_start then ' ~ ' || v_end
                                      when v_end <> '' then ' 한 칸'
                                      else ' ~ 종일' end end;

  return jsonb_build_object(
    'ok', true,
    'message', public.short_date(v_date) || ' ' || v_label || ' ' || v_span
      || case when v_is_open then ' 시간을 임시 오픈했습니다. 회원 화면에 바로 예약 가능으로 보입니다.'
              else ' 예약을 막았습니다.' end,
    'block', jsonb_build_object(
      'id', v_id, 'date', v_date_s, 'proLabel', v_label, 'allDay', v_all_day,
      'start', v_start, 'end', v_end, 'reason', v_reason, 'open', v_is_open, 'sheetReason', v_sheet_reason
    )
  );
end $$;

-- ── 관리자: 예약불가 삭제 (row = blocked_slots.id) ──────────────────────────
create or replace function public.admin_remove_block(p_pin text, p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_id bigint; v_row_date date; v_expect date; v_reason text; v_was_open boolean;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;

  begin
    v_id := (p_payload->>'row')::bigint;
  exception when others then
    v_id := null;
  end;

  select b.date, b.reason into v_row_date, v_reason from public.blocked_slots b where b.id = v_id;
  v_expect := public.norm_date(p_payload->>'date');
  if v_row_date is null or (v_expect is not null and v_row_date <> v_expect) then
    return public.fail_json('NOT_FOUND', '이미 삭제되었거나 목록이 바뀌었습니다. 새로고침 후 다시 시도해 주세요.');
  end if;

  v_was_open := public.is_open_reason(v_reason);
  delete from public.blocked_slots where id = v_id;

  return jsonb_build_object('ok', true,
    'message', case when v_was_open
      then '임시 오픈을 취소했습니다. (그 시간은 다시 정기휴무/예약불가)'
      else '차단을 해제했습니다.' end);
end $$;

-- ── 관리자: 취소기록 삭제 (당일취소면 회원관리 앱의 차감도 자동 복구) ───────
create or replace function public.admin_delete_cancellation(p_pin text, p_id bigint)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_row public.cancellations;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '비밀번호가 올바르지 않습니다.');
  end if;

  delete from public.cancellations c where c.id = p_id returning c.* into v_row;
  if v_row.id is null then
    return public.fail_json('NOT_FOUND', '이미 삭제되었거나 없는 취소 기록입니다. 새로고침 후 다시 시도해 주세요.');
  end if;

  return jsonb_build_object(
    'ok', true,
    'message', case when v_row.same_day
      then '당일 취소 기록을 삭제했습니다. 회원관리의 레슨 차감도 함께 복구됩니다.'
      else '취소 기록을 삭제했습니다.' end,
    'deleted', jsonb_build_object(
      'id', v_row.id,
      'date', to_char(v_row.date, 'YYYY-MM-DD'),
      'proId', v_row.pro_id,
      'proName', public.pro_name(v_row.pro_id),
      'time', v_row.time,
      'slots', v_row.slot_count,
      'name', v_row.name,
      'last4', v_row.last4,
      'sameDay', v_row.same_day,
      'cancelledAt', to_char(v_row.cancelled_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')
    )
  );
end $$;

-- ── 연동: 회원관리 앱(Apps Script) 자동 출석·즉시 차감 피드 ───────────────────
-- · admin_config.sync_key 와 같은 p_secret 을 보내야만 읽을 수 있습니다.
--   (키 값은 공개 저장소에 적지 않습니다. DB 관리자만 아래처럼 한 번 넣습니다.)
--   insert into public.admin_config(key, value) values ('sync_key', '<임의의 긴 문자열>')
--   on conflict (key) do update set value = excluded.value;
create or replace function public.lesson_sync_feed(p_secret text, p_from_date date default null)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_key text;
  v_from date := coalesce(p_from_date, public.kr_today() - 7);
  v_bookings jsonb;
  v_cancels jsonb;
begin
  select c.value into v_key from public.admin_config c where c.key = 'sync_key';
  if coalesce(v_key, '') = '' or v_key <> coalesce(p_secret, '') then
    return public.fail_json('UNAUTHORIZED', '연동 키가 올바르지 않습니다.');
  end if;

  -- 예약: 붙어 있는 20분 칸은 한 건(1~2타임)으로 묶습니다. id = 그 묶음의 가장 작은 bookings.id
  with valid as (
    select b.id, b.pro_id, b.date, b.time, b.name, b.last4, b.booked_at
    from public.bookings b
    where b.date >= v_from
      and not public.is_admin_label(b.name)
  ),
  seq as (
    select v.*,
      case when lag(v.time) over (partition by v.pro_id, v.date, public.name_key(v.name), v.last4 order by v.time) is null
             or v.time::time <> (lag(v.time) over (partition by v.pro_id, v.date, public.name_key(v.name), v.last4 order by v.time))::time + interval '20 minutes'
           then 1 else 0 end as newgrp
    from valid v
  ),
  grp as (
    select s.*,
      sum(s.newgrp) over (partition by s.pro_id, s.date, public.name_key(s.name), s.last4 order by s.time) as gid
    from seq s
  ),
  grouped as (
    select min(g.id) as id,
           g.pro_id,
           g.date,
           min(g.time) as slot_time,
           least(count(*), 2)::int as duration_slots,
           min(g.name) as name,
           g.last4,
           min(g.booked_at) as booked_at
    from grp g
    group by g.pro_id, g.date, public.name_key(g.name), g.last4, g.gid
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', x.id,
      'pro', x.pro_id,
      'pro_name', public.pro_name(x.pro_id),
      'lesson_date', to_char(x.date, 'YYYY-MM-DD'),
      'slot_time', x.slot_time,
      'duration_slots', x.duration_slots,
      'member_name', x.name,
      'phone4', x.last4,
      'booked_at', to_char(x.booked_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')
    ) order by x.date, x.pro_id, x.slot_time, x.id), '[]'::jsonb)
    into v_bookings
  from grouped x;

  -- 당일취소: same_day = true 이고 수업일(date)이 v_from 이후인 것
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id,
      'pro', c.pro_id,
      'pro_name', public.pro_name(c.pro_id),
      'lesson_date', to_char(c.date, 'YYYY-MM-DD'),
      'slot_time', split_part(c.time, '~', 1),
      'time_label', c.time,
      'slots', greatest(1, least(coalesce(c.slot_count, 1), 2)),
      'member_name', c.name,
      'phone4', c.last4,
      'cancelled_at', to_char(c.cancelled_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')
    ) order by c.date, c.id), '[]'::jsonb)
    into v_cancels
  from public.cancellations c
  where c.same_day and c.date >= v_from
    and not public.is_admin_label(c.name);

  return jsonb_build_object(
    'ok', true,
    'fromDate', to_char(v_from, 'YYYY-MM-DD'),
    'today', public.kr_today_key(),
    'now', public.kr_now_key(),
    'bookings', v_bookings,
    'same_day_cancellations', v_cancels
  );
end $$;

-- ── 권한: 아래 RPC 만 anon 에게 실행 허용 ────────────────────────────────────
revoke all on function public.member_week(text) from public;
revoke all on function public.book_lesson(jsonb) from public;
revoke all on function public.cancel_lesson(jsonb) from public;
revoke all on function public.get_my_bookings(jsonb) from public;
revoke all on function public.admin_get_data(text, text) from public;
revoke all on function public.admin_export_all(text) from public;
revoke all on function public.admin_book_lesson(text, jsonb) from public;
revoke all on function public.admin_cancel_lesson(text, jsonb) from public;
revoke all on function public.admin_add_block(text, jsonb) from public;
revoke all on function public.admin_remove_block(text, jsonb) from public;
revoke all on function public.admin_delete_cancellation(text, bigint) from public;
revoke all on function public.lesson_sync_feed(text, date) from public;

grant execute on function public.member_week(text) to anon, authenticated;
grant execute on function public.book_lesson(jsonb) to anon, authenticated;
grant execute on function public.cancel_lesson(jsonb) to anon, authenticated;
grant execute on function public.get_my_bookings(jsonb) to anon, authenticated;
grant execute on function public.admin_get_data(text, text) to anon, authenticated;
grant execute on function public.admin_export_all(text) to anon, authenticated;
grant execute on function public.admin_book_lesson(text, jsonb) to anon, authenticated;
grant execute on function public.admin_cancel_lesson(text, jsonb) to anon, authenticated;
grant execute on function public.admin_add_block(text, jsonb) to anon, authenticated;
grant execute on function public.admin_remove_block(text, jsonb) to anon, authenticated;
grant execute on function public.admin_delete_cancellation(text, bigint) to anon, authenticated;
grant execute on function public.lesson_sync_feed(text, date) to anon, authenticated;
