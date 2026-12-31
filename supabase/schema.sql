-- ============================================================================
--  ⛳ 골프 레슨 예약 (최서인·이원 프로) — Supabase 스키마 / RPC
-- ----------------------------------------------------------------------------
--  · 테이블: bookings(예약내역) · cancellations(취소기록) · blocked_slots(예약불가)
--            closures(휴장일) · holidays(음력·대체·임시 공휴일) · admin_config(관리자 PIN·연동 키, 비공개)
--  · 모든 접근은 security definer RPC 로만. 테이블은 RLS 켜고 정책 없음(직접 접근 차단).
--  · 앱(Code.gs)의 규칙을 그대로 옮겼습니다.
--  · v2(2026-12-20): 회원관리 앱 자동 출석·차감 연동용 lesson_sync_feed,
--    관리자 취소기록 삭제 admin_delete_cancellation 추가.
--    (연동 키 admin_config.sync_key 값은 공개 저장소에 적지 않고 DB에만 저장합니다.)
--  · v3(2026-12-20): 프로 관리(public.pros) 추가 — 프로 추가·수정·숨김·삭제(PIN 확인).
--    시간표·예약·통계·차단이 pros 테이블을 동적으로 읽습니다.
--  · v4(2026-12-20): 프로별 휴무 요일 public.pros.off_days (0=일 … 6=토, 기본 [0,1] = 일·월 휴무).
--    정기휴무 판정이 프로마다 달라집니다(is_pro_off_day). 관리자 임시 오픈은 그대로 가능.
--  · v5(2026-12-21): 회원 같은 날·같은 프로 안에서 시간 변경 reschedule_lesson 추가.
--    (p_new_date 없음 → 날짜·프로 변경 불가. bookings.time 만 바꾸고 취소기록은 만들지 않음)
--    get_my_bookings 가 예약 묶음 id(문자열)를 함께 돌려줍니다.
--  · v6(2026-12-21): 회원 셀프 시간 변경 비활성화 — reschedule_lesson 은 DISABLED 만 반환.
--    관리자 수동 시간 변경 admin_reschedule_lesson(p_pin, p_pro, p_date, p_time, p_new_time) 추가
--    (같은 날·같은 프로 안에서 1~2칸 묶음을 통째로 이동, 취소기록 없음 → 당일취소 차감 없음).
--  · v7(2026-12-21): 자동 새로고침 — public.sync_state(rev) + 변경 트리거 + lesson_rev().
--    bookings·cancellations·blocked_slots·pros·holidays 가 바뀌면 rev 가 1 올라가고,
--    realtime 공개 채널 lesson-sync 로 {rev} 브로드캐스트를 보냅니다(실패해도 저장은 그대로).
--    member_week·admin_get_data 응답에도 현재 rev 를 함께 넣습니다(데이터와 같은 스냅샷).
--  · v8(2026-12-22): 휴장일 public.closures + 관리자 `휴장일 설정` 탭.
--    repeat_type 'once'(그 날 하루, date 필수) | 'monthly'(매달 반복, day_of_month 1~31 필수).
--    매달 반복은 그 달에 없는 날(예: 2월 31일)이면 건너뜁니다(말일로 옮기지 않음).
--    휴장일은 모든 프로 공통으로 막히고(이미 잡힌 예약은 유지), book_lesson·admin_book_lesson·
--    admin_reschedule_lesson 은 HOLIDAY 로 거절합니다. admin_add_closure·admin_delete_closure 추가,
--    member_week·admin_get_data·admin_export_all 응답에 closures 를 포함합니다.
--  · v9(2026-12-22): 휴장일 'monthly_weekday'(매월 N번째/마지막 주 ○요일) 추가.
--    closures.week_of_month (1~4 | -1=마지막 주) · day_of_week (0=일 … 6=토, EXTRACT(DOW)·JS getDay() 기준)
--    열과 제약·유니크 인덱스를 추가하고, closure_for 우선순위를 once → monthly → monthly_weekday 로 확장합니다.
--    admin_add_closure 가 repeat='monthly_weekday' 를 받아 week_of_month·day_of_week 를 검증·중복 확인합니다.
--  · v10(2026-12-22): GDR 타석 실시간 현황 public.gdr_status (1행 덮어쓰기) + get_gdr_status() ·
--    update_gdr_status(p_pin, p_bays). 매장 PC 크롬 확장이 타석 번호·상태·남은시간·예상종료시간
--    4개 값만 올리고(다른 키는 폐기), 회원 화면 `타석 현황` 모달이 읽습니다. PIN 필수.
--  · v11(2026-12-22): 회원 레슨권(레슨횟수·유효기간) public.lesson_passes + 자동 차감·복구(유연형).
--    레슨권 없는 회원은 기존처럼 예약 가능. 등록된 회원(정규화 이름 + 회원번호 4자리)만
--    유효기간·잔여 횟수를 확인하고, 예약 시 차감(bookings.pass_id·pass_deducted 기록),
--    회원 사전 취소·관리자 취소는 복구(회원 당일 취소는 차감 유지, 관리자 취소는 당일도 복구).
--    get_member_pass · admin_list_passes · admin_upsert_pass · admin_adjust_pass · admin_delete_pass,
--    admin_book_lesson 에 p_deduct_pass(기본 true) 추가, admin_reschedule_lesson 은 차감 변화 없음.
--  · v12(2026-12-22): 취소기록 삭제 시 레슨권 자동 복구 — public.cancellations 에
--    pass_id bigint references public.lesson_passes(id) on delete set null · pass_deducted integer(기본 0) 추가.
--    회원 당일 취소(cancel_lesson, same_day=true)는 차감이 그대로 남으므로 취소기록에 pass_id·pass_deducted
--    (합계 차감 1·2회)를 기록하고, 회원 사전 취소·관리자 취소는 즉시 복구하므로 pass_id=null·pass_deducted=0 으로
--    남겨 나중에 기록을 삭제해도 이중 복구되지 않습니다.
--    admin_delete_cancellation 은 당일 취소 기록을 지우는 같은 트랜잭션에서 pass_id 가 있고 pass_deducted>0 이면
--    pg_advisory_xact_lock('pass|'||pass_id) 안에서 lesson_passes.remaining_count 를 pass_deducted 만큼 복구하고
--    passRefunded 를 돌려줍니다. trg_sync_lesson_passes 가 자동으로 rev 를 올려 화면도 갱신됩니다.
--    레슨예약 앱 단독 동작입니다(회원관리 앱과 연동 없음).
--  · v13(2026-12-22): 회원당 레슨권 다중 등록 + 만료 임박 순(FIFO) 자동 차감.
--    lesson_passes 의 회원 유니크 인덱스(lesson_passes_member_uidx)를 지우고 비유니크 인덱스
--    lesson_passes_member_idx((lower(name_key(name)), phone4, end_date, id)) 로 교체 — 같은 회원(이름+회원번호 4자리)이
--    만료·소진·이용중·시작전 레슨권을 여러 장 가질 수 있습니다.
--    pick_member_pass(p_name, p_last4, p_date, p_needed): 회원의 레슨권 중 이 예약에 쓸 수 있는
--    (p_date between start_date and end_date and remaining_count >= p_needed) 레슨권을
--    end_date asc, start_date asc, id asc(만료 임박 순)로 고릅니다. 쓸 수 있는 게 없으면 이유를
--    PASS_INSUFFICIENT(그 날짜 포함·잔여 부족) → PASS_NOT_STARTED(시작 전·잔여 있음) → PASS_EXPIRED(만료) 순으로 고릅니다.
--    get_member_pass 에 p_needed(기본 1) 추가 + state·needed·totalPasses·activeRemainingTotal 반환
--    (기존 registered·date·pass 필드는 그대로).
--    book_lesson·admin_book_lesson 은 회원 단위 잠금(pg_advisory_xact_lock('pass_member|이름|회원번호4'))을 잡고
--    같은 FIFO 규칙으로 고른 그 레슨권 한 장에서만 차감합니다(bookings.pass_id·pass_deducted 그대로 → 취소·복구는 항상
--    차감된 그 레슨권으로 돌아갑니다). get_my_bookings 도 오늘 기준 가장 잘 맞는 레슨권 1장 + totalPasses·activeRemainingTotal.
--    admin_upsert_pass 는 같은 회원의 레슨권이 이미 있어도 새 레슨권을 추가 등록합니다(중복 거부 제거).
--  · v14(2026-12-22): '시작전' 레슨권 미리 쓰기(땡겨 쓰기) 허용 — 막는 기준은 '만료됨'(p_date > end_date)과
--    '횟수 부족'(remaining_count < p_needed) 뿐입니다. pick_member_pass 는 p_date <= end_date 이면 시작일 전이라도
--    쓸 수 있는 레슨권으로 고르고(만료 임박 순 end_date asc, start_date asc, id asc), 남은 횟수가 모자라면
--    PASS_INSUFFICIENT, 모든 레슨권이 만료됐을 때만 PASS_EXPIRED 를 돌려줍니다. PASS_NOT_STARTED 차단은 없앴습니다.
--    book_lesson·admin_book_lesson 의 v_date < start_date 차단도 제거(같은 트랜잭션 안에서 p_date <= end_date 와
--    remaining_count >= duration 을 그대로 잠금 확인). 회원 화면 최종 확인 모달도 시작전 레슨권을 허용하고
--    '(시작일 전 미리 사용)' 안내를 작게 표시합니다.
--  · v15(2026-12-24): 좌타 표시 — public.lesson_passes.is_left_handed boolean not null default false 추가.
--    admin_upsert_pass 에 p_is_left_handed(기본 false) 를 추가해 레슨권 등록·수정 시 저장합니다.
--    회원의 레슨권 중 is_left_handed = true 가 하나라도 있으면 그 회원은 좌타(member_is_left_handed).
--    member_week·get_my_bookings·admin_get_data·admin_export_all 의 예약·취소 항목과
--    pass_to_json(레슨권)에 boolean is_left_handed 를 함께 돌려줍니다(추가 개인정보 없음, 기존 마스킹 유지).
--    예약·취소·레슨권 차감·횟수 규칙은 그대로입니다.
--  · v16(2026-12-30): 당일 예약 허용/차단 — public.admin_config(key='allow_same_day', value 'true'|'false', 기본 'false' = 차단).
--    관리자 토글 admin_set_allow_same_day(p_pin, p_allow) 로 저장하고, 값이 바뀌면 trg_sync_admin_config 가
--    sync_state.rev 를 올려 lesson-sync 로 브로드캐스트합니다(member_week·admin_get_data 응답에 allow_same_day 포함).
--    allow_same_day() 가 false(또는 값 없음)면 회원 book_lesson 은 오늘 날짜(KST)를 SAME_DAY_BLOCKED 로 거절하고,
--    관리자 대리 예약 admin_book_lesson 은 차단 중에도 오늘 날짜를 그대로 저장합니다. 기존 예약·취소·레슨권 규칙은 그대로.
--  · v17(2026-12-31): 예약 오픈 주기 설정 — public.admin_config(key='max_weeks_ahead', value '1'·'2'·'3'·'4'·'5'·'6'·'7'·'8'·'12', 기본 '8').
--    관리자 드롭다운 admin_set_max_weeks_ahead(p_pin, p_weeks) 로 저장하고, 값이 바뀌면 trg_sync_admin_config 가
--    sync_state.rev 를 올려 lesson-sync 로 브로드캐스트합니다(member_week·admin_get_data 응답에 max_weeks_ahead 포함).
--    max_weeks_ahead() 는 위 9개 값 중 하나일 때만 그 값을, 값이 없거나 그 밖이면 기본 8을 돌려줍니다.
--    회원 주 이동·조회(resolve_week_start)는 이 값까지만 열리고, book_lesson 은 오픈 기간(이번 주 + max_weeks_ahead주) 밖
--    날짜를 WEEK_LIMIT 로 거절합니다. 이미 들어온 먼 날짜 예약은 삭제·변경하지 않고 그대로 보존하며,
--    관리자 화면(admin_get_data)은 오픈 기간을 줄여도 그 예약을 볼 수 있도록 주 이동 상한을 항상 12주로 둡니다.
--    관리자 대리 예약(admin_book_lesson)은 오픈 기간 제한을 받지 않습니다. 기존 예약·취소·레슨권·당일 예약 규칙은 그대로.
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

-- v8: 휴장일 — 모든 프로 공통. 'once' 는 date 하루, 'monthly' 는 매달 day_of_month 일.
-- (monthly 의 date 는 참고용 시작일로 남길 수 있습니다.)
-- v9: 'monthly_weekday' — 매월 week_of_month(1~4 | -1=마지막 주)번째 day_of_week(0=일 … 6=토) 요일.
create table if not exists public.closures (
  id bigint generated always as identity primary key,
  repeat_type text not null check (repeat_type in ('once','monthly','monthly_weekday')),
  date date,
  day_of_month int check (day_of_month between 1 and 31),
  week_of_month int check (week_of_month in (1,2,3,4,-1)),
  day_of_week int check (day_of_week between 0 and 6),
  reason text not null default '',
  created_at timestamptz not null default now(),
  constraint closures_target_chk check (
    (repeat_type = 'once' and date is not null and day_of_month is null and week_of_month is null and day_of_week is null)
    or (repeat_type = 'monthly' and day_of_month is not null and week_of_month is null and day_of_week is null)
    or (repeat_type = 'monthly_weekday' and week_of_month in (1,2,3,4,-1) and day_of_week between 0 and 6 and day_of_month is null)
  )
);
-- v9 마이그레이션: 이미 있는 closures 테이블에 week_of_month · day_of_week 열과 새 제약을 반영합니다.
-- (열 추가를 인덱스보다 먼저 해야 기존 테이블에서도 아래 유니크 인덱스가 만들어집니다.)
alter table public.closures add column if not exists week_of_month int;
alter table public.closures add column if not exists day_of_week int;
create unique index if not exists closures_once_date_uidx on public.closures (date) where repeat_type = 'once';
create unique index if not exists closures_monthly_day_uidx on public.closures (day_of_month) where repeat_type = 'monthly';
create unique index if not exists closures_monthly_weekday_uidx on public.closures (week_of_month, day_of_week) where repeat_type = 'monthly_weekday';

alter table public.closures drop constraint if exists closures_repeat_type_check;
alter table public.closures add constraint closures_repeat_type_check
  check (repeat_type in ('once','monthly','monthly_weekday'));
alter table public.closures drop constraint if exists closures_week_of_month_check;
alter table public.closures add constraint closures_week_of_month_check check (week_of_month in (1,2,3,4,-1));
alter table public.closures drop constraint if exists closures_day_of_week_check;
alter table public.closures add constraint closures_day_of_week_check check (day_of_week between 0 and 6);
alter table public.closures drop constraint if exists closures_target_chk;
alter table public.closures add constraint closures_target_chk check (
  (repeat_type = 'once' and date is not null and day_of_month is null and week_of_month is null and day_of_week is null)
  or (repeat_type = 'monthly' and day_of_month is not null and week_of_month is null and day_of_week is null)
  or (repeat_type = 'monthly_weekday' and week_of_month in (1,2,3,4,-1) and day_of_week between 0 and 6 and day_of_month is null)
);

create table if not exists public.holidays (
  date date primary key,
  name text not null
);

create table if not exists public.admin_config (
  key text primary key,
  value text not null
);

-- 프로 관리: 프로 목록과 기본 시간표(평일/토요일 블록). 관리자 RPC 로만 수정합니다.
create table if not exists public.pros (
  id text primary key,
  name text not null,
  badge text not null default '',
  active boolean not null default true,
  sort_order int not null default 0,
  weekday_blocks jsonb not null default '[]'::jsonb,
  saturday_blocks jsonb not null default '[]'::jsonb,
  off_days jsonb not null default '[0,1]'::jsonb,
  created_at timestamptz not null default now()
);

-- v4 마이그레이션: 이미 있는 테이블에 off_days 열 추가 (기존 행은 기본값 [0,1] = 일·월 휴무)
alter table public.pros add column if not exists off_days jsonb not null default '[0,1]'::jsonb;
update public.pros set off_days = '[0,1]'::jsonb
 where off_days is null or jsonb_typeof(off_days) <> 'array';

alter table public.bookings      enable row level security;
alter table public.cancellations enable row level security;
alter table public.blocked_slots enable row level security;
alter table public.closures      enable row level security;
alter table public.holidays      enable row level security;
alter table public.admin_config  enable row level security;
alter table public.pros          enable row level security;
-- (정책을 만들지 않음 → anon/authenticated 직접 읽기·쓰기 불가. RPC 로만 접근)

-- ── v11: 회원 레슨권 (레슨횟수 · 유효기간) public.lesson_passes ─────────────
--  · 회원(정규화 이름 + 회원번호 4자리)에게 여러 장 등록 가능(v13). RLS 켜고 정책 없음 → RPC 로만 접근.
--  · 유연형: 레슨권이 없는 회원은 기존처럼 예약할 수 있습니다.
--  · 예약하면 그 날짜에 유효하고 잔여가 충분한 레슨권 중 만료일이 가장 빠른 것부터 차감합니다(FIFO).
create table if not exists public.lesson_passes (
  id bigserial primary key,
  name text not null,
  phone4 text not null check (phone4 ~ '^[0-9]{4}$'),
  start_date date not null,
  end_date date not null check (end_date >= start_date),
  total_count integer not null check (total_count >= 0),
  remaining_count integer not null default 0 check (remaining_count >= 0),
  memo text not null default '',
  is_left_handed boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
-- v15: 이미 있는 테이블에 좌타 여부 열 추가 (기존 행은 false)
alter table public.lesson_passes add column if not exists is_left_handed boolean not null default false;
-- v13: 회원당 여러 장 허용 — 회원 유니크 인덱스를 지우고 비유니크 인덱스(end_date, id 포함)로 교체
-- (같은 회원의 레슨권을 만료 임박 순으로 빠르게 찾기 위한 인덱스)
drop index if exists public.lesson_passes_member_uidx;
create index if not exists lesson_passes_member_idx
  on public.lesson_passes ((lower(public.name_key(name))), phone4, end_date, id);
alter table public.lesson_passes enable row level security;
-- (정책을 만들지 않음 → anon/authenticated 직접 읽기·쓰기 불가. RPC 로만 접근)

-- v11: 예약이 어느 레슨권에서 몇 회 차감했는지 기록 (기존 행은 null / 0 → 차감 없음)
alter table public.bookings add column if not exists pass_id bigint references public.lesson_passes(id) on delete set null;
alter table public.bookings add column if not exists pass_deducted integer not null default 0;

-- v12: 취소기록이 어느 레슨권에서 몇 회 차감(유지)되었는지 기록 — 당일 취소 기록 삭제 시 자동 복구용
-- (기존 행과 사전 취소·관리자 취소 행은 null / 0 → 삭제해도 복구 없음)
alter table public.cancellations add column if not exists pass_id bigint references public.lesson_passes(id) on delete set null;
alter table public.cancellations add column if not exists pass_deducted integer not null default 0;

-- 프로 관리(public.pros)로 프로를 자유롭게 추가·수정할 수 있게 프로 ID 고정 체크를 풉니다.
alter table public.bookings drop constraint if exists bookings_pro_id_check;

-- ── 자동 새로고침(v7): 변경 번호(sync_state.rev) ─────────────────────────────
--  예약·취소·예약불가·프로·공휴일이 바뀔 때마다 rev 가 1씩 올라갑니다.
--  화면은 lesson_rev() 로 rev 를 가끔(3초) 확인하거나 realtime 브로드캐스트를 받아
--  rev 가 달라졌을 때만 시간표를 조용히 다시 불러옵니다.
create table if not exists public.sync_state (
  id int primary key default 1 check (id = 1),
  rev bigint not null default 0,
  changed_at timestamptz not null default now()
);
insert into public.sync_state(id, rev) values (1, 0) on conflict (id) do nothing;
alter table public.sync_state enable row level security;
-- (정책 없음 → anon 직접 접근 불가. lesson_rev() RPC 로만 읽습니다)

create or replace function public.bump_sync_rev()
returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_rev bigint;
begin
  update public.sync_state set rev = rev + 1, changed_at = now() where id = 1 returning rev into v_rev;
  if v_rev is null then
    insert into public.sync_state(id, rev, changed_at) values (1, 1, now())
    on conflict (id) do update set rev = public.sync_state.rev + 1, changed_at = now()
    returning rev into v_rev;
  end if;
  -- realtime 공개 채널(lesson-sync)로 {rev} 브로드캐스트 — 실패해도 원래 저장은 막지 않습니다.
  begin
    perform realtime.send(jsonb_build_object('rev', v_rev), 'lesson_changed', 'lesson-sync', false);
  exception when others then
    null;
  end;
  return null;
end $$;

drop trigger if exists trg_sync_bookings on public.bookings;
create trigger trg_sync_bookings after insert or update or delete on public.bookings
  for each statement execute function public.bump_sync_rev();

drop trigger if exists trg_sync_cancellations on public.cancellations;
create trigger trg_sync_cancellations after insert or update or delete on public.cancellations
  for each statement execute function public.bump_sync_rev();

drop trigger if exists trg_sync_blocked_slots on public.blocked_slots;
create trigger trg_sync_blocked_slots after insert or update or delete on public.blocked_slots
  for each statement execute function public.bump_sync_rev();

drop trigger if exists trg_sync_pros on public.pros;
create trigger trg_sync_pros after insert or update or delete on public.pros
  for each statement execute function public.bump_sync_rev();

drop trigger if exists trg_sync_holidays on public.holidays;
create trigger trg_sync_holidays after insert or update or delete on public.holidays
  for each statement execute function public.bump_sync_rev();

drop trigger if exists trg_sync_closures on public.closures;
create trigger trg_sync_closures after insert or update or delete on public.closures
  for each statement execute function public.bump_sync_rev();

drop trigger if exists trg_sync_lesson_passes on public.lesson_passes;
create trigger trg_sync_lesson_passes after insert or update or delete on public.lesson_passes
  for each statement execute function public.bump_sync_rev();

create or replace function public.lesson_rev()
returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('ok', true,
    'rev', coalesce((select rev from public.sync_state where id = 1), 0));
$$;

-- ── 기본 데이터 ─────────────────────────────────────────────────────────────
insert into public.admin_config(key, value) values ('admin_pin', '1004')
on conflict (key) do nothing;

-- ── v16: 당일 예약 허용/차단 설정 (admin_config.allow_same_day, 기본 'false' = 차단) ──
insert into public.admin_config(key, value) values ('allow_same_day', 'false')
on conflict (key) do nothing;

-- 현재 설정값: 'true' 일 때만 허용, 값이 없거나 그 밖이면 차단(false) — 회원 화면과 같은 fail-safe
create or replace function public.allow_same_day()
returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select lower(btrim(value)) in ('true', '1', 'on', 'yes')
                     from public.admin_config where key = 'allow_same_day'), false);
$$;

-- allow_same_day · max_weeks_ahead 값이 바뀌면 rev 를 올려 lesson-sync 로 브로드캐스트 (회원·다른 관리자 탭 자동 갱신)
drop trigger if exists trg_sync_admin_config on public.admin_config;
drop trigger if exists trg_sync_admin_config_del on public.admin_config;
create trigger trg_sync_admin_config after insert or update on public.admin_config
  for each row when (new.key in ('allow_same_day', 'max_weeks_ahead'))
  execute function public.bump_sync_rev();
create trigger trg_sync_admin_config_del after delete on public.admin_config
  for each row when (old.key in ('allow_same_day', 'max_weeks_ahead'))
  execute function public.bump_sync_rev();

-- 관리자: 당일 예약 허용/차단 토글 (PIN 확인) — 값이 바뀔 때만 update(같은 값이면 rev 변화 없음)
create or replace function public.admin_set_allow_same_day(p_pin text, p_allow boolean)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_allow boolean := coalesce(p_allow, false);
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;
  insert into public.admin_config(key, value)
    values ('allow_same_day', case when v_allow then 'true' else 'false' end)
  on conflict (key) do update set value = excluded.value
   where public.admin_config.value is distinct from excluded.value;
  return jsonb_build_object('ok', true,
    'allow_same_day', public.allow_same_day(),
    'message', case when v_allow
      then '당일 예약을 허용했습니다. 회원 화면에서 오늘 날짜를 바로 예약할 수 있습니다.'
      else '당일 예약을 차단했습니다. 회원 화면에서 오늘 날짜는 [당일 예약 안내] 로 안내합니다.' end);
end $$;

-- ── v17: 예약 오픈 주기 설정 (admin_config.max_weeks_ahead, 기본 '8' = 이번 주 + 8주 앞까지) ──
insert into public.admin_config(key, value) values ('max_weeks_ahead', '8')
on conflict (key) do nothing;

-- 현재 설정값: 1·2·3·4·5·6·7·8·12 중 하나일 때만 그 값, 값이 없거나 그 밖이면 기본 8
create or replace function public.max_weeks_ahead()
returns int
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select case when btrim(c.value) in ('1', '2', '3', '4', '5', '6', '7', '8', '12')
                                 then btrim(c.value)::int end
                     from public.admin_config c where c.key = 'max_weeks_ahead'), 8);
$$;

-- 관리자: 예약 오픈 주기 변경 (PIN 확인) — 값이 바뀔 때만 update(같은 값이면 rev 변화 없음)
create or replace function public.admin_set_max_weeks_ahead(p_pin text, p_weeks int)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_weeks int := p_weeks;
  v_saved int;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;
  if v_weeks is null or v_weeks not in (1, 2, 3, 4, 5, 6, 7, 8, 12) then
    return public.fail_json('INVALID_WEEKS', '예약 오픈 기간은 1·2·3·4·5·6·7·8·12주 중에서 선택해 주세요.');
  end if;
  insert into public.admin_config(key, value)
    values ('max_weeks_ahead', v_weeks::text)
  on conflict (key) do update set value = excluded.value
   where public.admin_config.value is distinct from excluded.value;
  v_saved := public.max_weeks_ahead();
  return jsonb_build_object('ok', true,
    'max_weeks_ahead', v_saved,
    'message', '예약 오픈 기간을 ' || v_saved || '주로 변경했습니다. (이미 들어온 먼 날짜 예약은 그대로 유지됩니다.)');
end $$;

-- 프로 기본값: 기존 Code.gs PRO_SCHEDULES(최서인·이원)와 같은 시간 블록
insert into public.pros(id, name, badge, active, sort_order, weekday_blocks, saturday_blocks, off_days) values
  ('choi', '최서인', '오전', true, 1,
   '[{"label":"오전","from_t":"07:00","to_t":"10:40"},{"label":"오후","from_t":"12:00","to_t":"14:40"},{"label":"저녁","from_t":"18:00","to_t":"21:40"}]'::jsonb,
   '[{"label":"오전","from_t":"09:00","to_t":"11:40"},{"label":"오후","from_t":"13:00","to_t":"16:40"}]'::jsonb,
   '[0,1]'::jsonb),
  ('won', '이원', '오후', true, 2,
   '[{"label":"오후","from_t":"15:00","to_t":"22:40"}]'::jsonb,
   '[{"label":"오후","from_t":"12:00","to_t":"18:40"}]'::jsonb,
   '[0,1]'::jsonb)
on conflict (id) do nothing;

-- 기존 프로(choi·won)는 일·월 휴무를 그대로 유지합니다. (값이 비정상일 때만 기본값으로 채움)
update public.pros set off_days = '[0,1]'::jsonb
 where id in ('choi', 'won') and (off_days is null or jsonb_typeof(off_days) <> 'array');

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

-- 프로 이름 · 배지(기간) · 프로 ID 찾기 — 모두 public.pros 에서 동적으로 읽습니다.
create or replace function public.pro_name(p text) returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select pr.name from public.pros pr where pr.id = coalesce(p, '')), '')
$$;

create or replace function public.pro_period(p text) returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select pr.badge from public.pros pr where pr.id = coalesce(p, '')), '')
$$;

-- 입력값(프로 ID, '이름', '오전 · 최서인 프로' 같은 문구)에서 프로 ID 를 찾습니다.
create or replace function public.pro_id_of(v text) returns text
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s text;
  r text;
begin
  s := lower(btrim(regexp_replace(coalesce(v, ''), '\s+', '', 'g')));
  if s = '' then return ''; end if;
  select pr.id into r from public.pros pr
   where lower(pr.id) = s
   order by pr.sort_order, pr.id limit 1;
  if r is not null then return r; end if;
  select pr.id into r from public.pros pr
   where position(lower(pr.name) in s) > 0
      or (coalesce(pr.badge, '') <> '' and position(lower(pr.badge) in s) > 0)
   order by (case when position(lower(pr.name) in s) > 0 then 0 else 1 end), pr.sort_order, pr.id
   limit 1;
  return coalesce(r, '');
end $$;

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

-- v15: 회원이 좌타인지 — 이름(정규화) + 회원번호 4자리가 모두 맞는 레슨권 중 is_left_handed = true 가 하나라도 있으면 true.
--   레슨권 수정에서 그 회원의 유일한 좌타 레슨권을 false 로 끄면 즉시 false 가 되어 시간표 배지도 사라집니다.
create or replace function public.member_is_left_handed(p_name text, p_last4 text)
returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (
    select 1 from public.lesson_passes lp
    where lp.is_left_handed
      and lp.phone4 = public.norm_last4(p_last4)
      and lower(public.name_key(lp.name)) = lower(public.name_key(public.norm_name(p_name)))
  )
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

-- 프로별 시간표 블록 — public.pros 의 weekday_blocks / saturday_blocks 를 그대로 읽습니다.
create or replace function public.pro_blocks(p_pro text, p_type text)
returns table(block_idx int, label text, from_t text, to_t text)
language sql stable security definer set search_path = public, pg_temp as $$
  select t.ord::int as block_idx,
         coalesce(t.b->>'label', '') as label,
         coalesce(t.b->>'from_t', '') as from_t,
         coalesce(t.b->>'to_t', '') as to_t
  from public.pros pr
  cross join lateral jsonb_array_elements(
    case when p_type = 'saturday' then pr.saturday_blocks
         when p_type = 'weekday' then pr.weekday_blocks
         else '[]'::jsonb end) with ordinality as t(b, ord)
  where pr.id = p_pro
    and coalesce(t.b->>'from_t', '') ~ '^[0-2][0-9]:[0-5][0-9]$'
    and coalesce(t.b->>'to_t', '') ~ '^[0-2][0-9]:[0-5][0-9]$'
    and (t.b->>'from_t') <= (t.b->>'to_t')
  order by t.ord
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

-- 프로별 정기휴무 여부 — public.pros.off_days 에 그 요일(0=일 … 6=토)이 들어 있으면 true.
create or replace function public.is_pro_off_day(p_pro text, p_date date) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((
    select exists(
      select 1
      from jsonb_array_elements_text(
        case when jsonb_typeof(pr.off_days) = 'array' then pr.off_days else '[0,1]'::jsonb end
      ) e
      where e ~ '^[0-6]$' and e::int = extract(dow from p_date)::int
    )
    from public.pros pr
    where pr.id = coalesce(p_pro, '')
  ), extract(dow from p_date)::int in (0, 1))
$$;

-- 휴무 요일 입력 정리·검증: int 0..6 만 허용, 중복 제거·오름차순 정렬. 잘못되면 null.
-- (null / JSON null → 기본 '[0,1]', 빈 배열 [] → 휴무 없음(연중무휴))
create or replace function public.pro_off_days_norm(p_days jsonb) returns jsonb
language plpgsql immutable as $$
declare
  v_nums int[] := '{}';
  v_elem jsonb;
  v_txt text;
begin
  if p_days is null or jsonb_typeof(p_days) = 'null' then return '[0,1]'::jsonb; end if;
  if jsonb_typeof(p_days) <> 'array' then return null; end if;
  for v_elem in select value from jsonb_array_elements(p_days) loop
    if jsonb_typeof(v_elem) <> 'number' then return null; end if;
    v_txt := v_elem #>> '{}';
    if v_txt !~ '^[0-6]$' then return null; end if;
    v_nums := array_append(v_nums, v_txt::int);
  end loop;
  select coalesce(array_agg(x order by x), '{}'::int[]) into v_nums
    from (select distinct unnest(v_nums) as x) t;
  if coalesce(array_length(v_nums, 1), 0) = 0 then return '[]'::jsonb; end if;
  return (select jsonb_agg(x order by x) from unnest(v_nums) x);
end $$;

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

-- 주 시작일을 이번 주 기준 p_max_idx주 앞 범위 안으로 맞춥니다(0 = 이번 주). v17: 상한을 인자로 받습니다.
create or replace function public.resolve_week_start_limit(p_input text, p_today date, p_max_idx int) returns date
language plpgsql stable as $$
declare
  base date := public.week_start_for(p_today);
  d date; ws date; idx int; v_max int := greatest(coalesce(p_max_idx, 0), 0);
begin
  d := public.norm_date(p_input);
  if d is null then return base; end if;
  ws := public.week_start_for(d);
  idx := (ws - base) / 7;
  if idx < 0 then idx := 0; end if;
  if idx > v_max then idx := v_max; end if;
  return base + idx * 7;
end $$;

-- 회원 쪽 주 범위: 이번 주 + 예약 오픈 기간(max_weeks_ahead)주. (관리자 화면은 admin_get_data 가 12주 상한을 직접 넘깁니다)
create or replace function public.resolve_week_start(p_input text, p_today date) returns date
language plpgsql stable as $$
begin
  return public.resolve_week_start_limit(p_input, p_today, public.max_weeks_ahead());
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

-- ── 휴장일 (v8) ─────────────────────────────────────────────────────────────
-- 전체 목록 (매달 반복이 있어 주간과 무관하게 전체를 돌려줍니다 — 매달 반복 0, 한번만 1 순)
create or replace function public.closures_json()
returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id,
      'repeat', c.repeat_type,
      'date', to_char(c.date, 'YYYY-MM-DD'),
      'day_of_month', c.day_of_month,
      'week_of_month', c.week_of_month,
      'day_of_week', c.day_of_week,
      'reason', c.reason,
      'createdAt', to_char(c.created_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')
    ) order by case when c.repeat_type in ('monthly','monthly_weekday') then 0 else 1 end,
             c.repeat_type, c.week_of_month nulls last, c.day_of_week nulls last,
             c.day_of_month nulls last, c.date nulls last, c.id), '[]'::jsonb)
  from public.closures c
$$;

-- 그 날짜의 휴장일 → {id, repeat, date, day_of_month, week_of_month, day_of_week, reason} 또는 null.
-- 우선순위 1) 한번만(once) 날짜  2) 매달 날짜(monthly) day_of_month
--          3) 매월 요일(monthly_weekday) — 그 날짜의 요일이 day_of_week 와 같고,
--             week_of_month=-1 이면 그 달의 마지막 해당 요일(p_date+7 이 다음 달),
--             week_of_month=1~4 이면 그 달의 N번째 해당 요일.
-- (31일 반복은 31일이 있는 달에만 일치 — 2월에는 말일로 옮기지 않고 건너뜁니다.)
create or replace function public.closure_for(p_date date)
returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(
    (select jsonb_build_object('id', c.id, 'repeat', c.repeat_type,
        'date', to_char(c.date, 'YYYY-MM-DD'), 'day_of_month', c.day_of_month,
        'week_of_month', c.week_of_month, 'day_of_week', c.day_of_week, 'reason', c.reason)
       from public.closures c
      where c.repeat_type = 'once' and c.date = p_date
      order by c.id limit 1),
    (select jsonb_build_object('id', c.id, 'repeat', c.repeat_type,
        'date', to_char(c.date, 'YYYY-MM-DD'), 'day_of_month', c.day_of_month,
        'week_of_month', c.week_of_month, 'day_of_week', c.day_of_week, 'reason', c.reason)
       from public.closures c
      where c.repeat_type = 'monthly' and c.day_of_month = extract(day from p_date)::int
      order by c.id limit 1),
    (select jsonb_build_object('id', c.id, 'repeat', c.repeat_type,
        'date', to_char(c.date, 'YYYY-MM-DD'), 'day_of_month', c.day_of_month,
        'week_of_month', c.week_of_month, 'day_of_week', c.day_of_week, 'reason', c.reason)
       from public.closures c
      where c.repeat_type = 'monthly_weekday'
        and c.day_of_week = extract(dow from p_date)::int
        and (
          (c.week_of_month = -1
             and extract(month from (p_date + 7)) <> extract(month from p_date))
          or (c.week_of_month in (1,2,3,4)
             and (((extract(day from p_date)::int - 1) / 7) + 1) = c.week_of_month)
        )
      order by c.id limit 1)
  )
$$;

create or replace function public.is_closure_date(p_date date) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select p_date is not null and public.closure_for(p_date) is not null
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
  v_ws date; v_we date; v_bookings jsonb; v_blocks jsonb; v_pros jsonb; v_closures jsonb;
begin
  v_ws := public.resolve_week_start(p_week_start, v_today);
  v_we := v_ws + 6;

  select coalesce(jsonb_agg(jsonb_build_object(
      'pro', b.pro_id,
      'date', to_char(b.date, 'YYYY-MM-DD'),
      'time', b.time,
      'name', public.display_name(b.name),
      'is_left_handed', public.member_is_left_handed(b.name, b.last4)
    ) order by b.date, b.time), '[]'::jsonb)
    into v_bookings
  from public.bookings b
  where b.date between v_ws and v_we;

  v_blocks := public.blocks_json(v_ws, v_we);
  v_closures := public.closures_json();

  -- 회원 화면 프로 탭: 활성(active) 프로만, 정렬 순서대로
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id, 'name', p.name, 'badge', p.badge,
      'weekday_blocks', p.weekday_blocks,
      'saturday_blocks', p.saturday_blocks,
      'off_days', coalesce(p.off_days, '[0,1]'::jsonb)
    ) order by p.sort_order, p.id), '[]'::jsonb)
    into v_pros
  from public.pros p
  where p.active;

  return jsonb_build_object(
    'ok', true,
    'today', public.kr_today_key(),
    'now', public.kr_now_key(),
    'rev', coalesce((select rev from public.sync_state where id = 1), 0),
    'allow_same_day', public.allow_same_day(),
    'max_weeks_ahead', public.max_weeks_ahead(),
    'weekStart', to_char(v_ws, 'YYYY-MM-DD'),
    'bookings', v_bookings,
    'blocks', v_blocks,
    'closures', v_closures,
    'pros', v_pros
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
  v_dow text; v_date_s text; v_end_t text; v_msg text; v_reason text; v_cl jsonb;
  v_pass public.lesson_passes%rowtype; v_pass_id bigint; v_pass_remaining int;
  v_pick jsonb; v_ppass jsonb; v_pstart text; v_pend text;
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
  if v_pro = '' or not exists(select 1 from public.pros pr where pr.id = v_pro) then
    return public.fail_json('INVALID_PRO', '담당 프로를 선택해 주세요.');
  end if;
  if not exists(select 1 from public.pros pr where pr.id = v_pro and pr.active) then
    return public.fail_json('INVALID_PRO', public.pro_name(v_pro) || ' 프로는 지금 예약을 받지 않습니다.');
  end if;
  if v_date is null then return public.fail_json('INVALID_DATE', '날짜를 선택해 주세요.'); end if;
  if v_time = '' then return public.fail_json('INVALID_TIME', '시간을 선택해 주세요.'); end if;

  -- v16: 당일 예약 차단(allow_same_day=false, 기본값) — 회원은 오늘(KST) 날짜를 예약할 수 없습니다.
  --      관리자 대리 예약(admin_book_lesson)은 이 검사를 하지 않으므로 차단 중에도 오늘 날짜를 저장합니다.
  if v_date = public.kr_today() and not public.allow_same_day() then
    return public.fail_json('SAME_DAY_BLOCKED', '당일 예약은 매장으로 문의해 주세요.');
  end if;

  -- v17: 예약 오픈 기간(이번 주 + max_weeks_ahead주) 밖 날짜는 회원 예약을 받지 않습니다. (관리자 대리 예약은 제한 없음)
  if v_date > public.week_start_for(public.kr_today()) + public.max_weeks_ahead() * 7 + 6 then
    return public.fail_json('WEEK_LIMIT',
      '아직 예약할 수 없는 날짜입니다. 지금은 ' || public.max_weeks_ahead() || '주 앞까지만 예약을 받고 있습니다.');
  end if;

  -- 휴장일이면 거절 (모든 프로 공통 · 한번만·매달 반복 모두)
  v_cl := public.closure_for(v_date);
  if v_cl is not null then
    return public.fail_json('HOLIDAY',
      '휴장일입니다.' || case when coalesce(v_cl->>'reason', '') <> '' then ' (' || (v_cl->>'reason') || ')' else '' end
      || ' 다른 날짜를 선택해 주세요.');
  end if;

  v_type := public.day_type(v_pro, v_date);
  if v_type = 'closed' then
    return public.fail_json('CLOSED_DAY',
      case when public.holiday_name(v_date) <> ''
        then to_char(v_date, 'YYYY-MM-DD') || '(' || public.holiday_name(v_date) || ')은 ' || public.pro_name(v_pro) || ' 프로 레슨이 없습니다.'
        else public.pro_name(v_pro) || ' 프로 레슨이 없습니다.' end);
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
    if public.is_pro_off_day(v_pro, v_date) and not coalesce((v_st->>'opened')::boolean, false) then
      return public.fail_json('CLOSED_DAY', public.dow_label(v_date) || '요일은 ' || public.pro_name(v_pro) || ' 프로 정기휴무입니다. 프로가 임시로 연 시간만 예약할 수 있습니다.');
    end if;
  end loop;

  -- v11: 회원 레슨권(유연형) — 등록된 회원은 유효기간·잔여 횟수를 확인하고 예약과 같은 트랜잭션에서 차감합니다.
  --      레슨권이 없는 회원은 기존처럼 그대로 예약됩니다.
  -- v13: 회원당 여러 장 — 회원 단위 잠금 안에서 만료 임박 순(FIFO)으로 이 예약에 쓸 수 있는 레슨권 한 장을
  --      고르고(pick_member_pass) 그 레슨권에서만 차감합니다. 쓸 수 있는 레슨권이 없으면 이유를 정확히 알려 줍니다.
  perform pg_advisory_xact_lock(hashtext('pass_member|' || lower(public.name_key(v_name)) || '|' || v_last4));
  v_pick := public.pick_member_pass(v_name, v_last4, v_date, v_duration);
  if coalesce((v_pick->>'registered')::boolean, false) then
    if coalesce(v_pick->>'state', '') <> 'PASS' then
      v_ppass := coalesce(v_pick->'pass', '{}'::jsonb);
      v_pstart := replace(coalesce(v_ppass->>'start_date', ''), '-', '.');
      v_pend := replace(coalesce(v_ppass->>'end_date', ''), '-', '.');
      -- v14: 시작전(PASS_NOT_STARTED) 차단 없음 — 미리 쓰기 허용, 잔여 부족·만료만 막습니다
      if coalesce(v_pick->>'state', '') = 'PASS_INSUFFICIENT' then
        return public.fail_json('PASS_INSUFFICIENT',
          '잔여 횟수가 부족합니다. (남은 횟수 ' || coalesce((v_ppass->>'remaining_count')::int, 0) || '회 · 필요 ' || v_duration || '회)');
      end if;
      return public.fail_json('PASS_EXPIRED',
        '레슨권 유효기간이 지났습니다. (' || v_pstart || ' ~ ' || v_pend || ')');
    end if;
    v_pass_id := (v_pick->>'passId')::bigint;
    perform pg_advisory_xact_lock(hashtext('pass|' || v_pass_id));
    select lp.* into v_pass from public.lesson_passes lp where lp.id = v_pass_id;
    if not found then
      -- 그 사이 관리자가 이 레슨권을 삭제한 경우 — 한 번 더 고릅니다(남은 레슨권도 없으면 유연형으로 진행).
      v_pass_id := null;
      v_pick := public.pick_member_pass(v_name, v_last4, v_date, v_duration);
      if coalesce((v_pick->>'registered')::boolean, false) then
        return public.fail_json('PASS_INSUFFICIENT', '레슨권 정보가 방금 바뀌었습니다. 새로고침 후 다시 시도해 주세요.');
      end if;
    else
      -- 잠금 후 한 번 더 확인(그 사이 관리자가 횟수·기간을 바꿨을 수 있음)
      -- v14: 시작일 전(v_date < start_date)은 막지 않습니다(땡겨 쓰기). 만료와 잔여만 확인합니다.
      if v_date > v_pass.end_date then
        return public.fail_json('PASS_EXPIRED',
          '레슨권 유효기간이 지났습니다. (' || to_char(v_pass.start_date, 'YYYY.MM.DD') || ' ~ ' || to_char(v_pass.end_date, 'YYYY.MM.DD') || ')');
      end if;
      if v_pass.remaining_count < v_duration then
        return public.fail_json('PASS_INSUFFICIENT',
          '잔여 횟수가 부족합니다. (남은 횟수 ' || v_pass.remaining_count || '회 · 필요 ' || v_duration || '회)');
      end if;
    end if;
  end if;

  begin
    foreach v_t in array v_times loop
      insert into public.bookings(date, dow, pro_id, time, name, last4, booked_at, status, pass_id, pass_deducted)
      values (v_date, public.dow_label(v_date), v_pro, v_t, v_name, v_last4, now(), '예약',
              v_pass_id,
              case when v_pass_id is not null and v_t = v_times[1] then v_duration else 0 end);
    end loop;
    if v_pass_id is not null then
      update public.lesson_passes lp
         set remaining_count = lp.remaining_count - v_duration, updated_at = now()
       where lp.id = v_pass_id and lp.remaining_count >= v_duration
       returning lp.remaining_count into v_pass_remaining;
      if v_pass_remaining is null then
        raise exception 'PASS_INSUFFICIENT' using errcode = 'P0001';
      end if;
    end if;
  exception when unique_violation then
    return public.fail_json('SLOT_TAKEN', '방금 다른 회원이 예약했습니다. 새로고침 후 다시 선택해 주세요.');
  when sqlstate 'P0001' then
    return public.fail_json('PASS_INSUFFICIENT', '잔여 횟수가 부족합니다. 새로고침 후 다시 시도해 주세요.');
  end;

  v_dow := public.dow_label(v_date);
  v_end_t := left((v_times[array_length(v_times, 1)]::time + interval '20 minutes')::text, 5);

  return jsonb_build_object(
    'ok', true,
    'message', '예약이 완료되었습니다.',
    'pass', case when v_pass_id is not null then jsonb_build_object(
        'id', v_pass_id, 'total_count', v_pass.total_count, 'remaining_count', v_pass_remaining,
        'start_date', to_char(v_pass.start_date, 'YYYY-MM-DD'), 'end_date', to_char(v_pass.end_date, 'YYYY-MM-DD')
      ) else null end,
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
  v_refund_row record; v_refund_total int := 0;
  v_pass_id bigint; v_pass_deducted int := 0;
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

  -- v11: 회원 사전 취소(전날 자정 전)는 레슨권 차감분을 복구하고, 당일 취소는 차감을 그대로 둡니다.
  -- v12: 당일 취소는 나중에 취소기록을 삭제할 때 복구할 수 있도록 차감이 남은 pass_id·pass_deducted(합계)를
  --      취소기록에 적어 둡니다. 사전 취소는 이미 복구했으므로 pass_id=null·pass_deducted=0 으로 남기고,
  --      기록을 나중에 삭제해도 이중 복구되지 않습니다.
  if not v_same_day then
    for v_refund_row in
      select b.pass_id, sum(b.pass_deducted)::int as amt
      from public.bookings b
      where b.pro_id = v_pro and b.date = v_date
        and b.time = any(v_times[v_lo:v_hi])
        and b.last4 = v_last4
        and public.name_key(b.name) = public.name_key(v_name)
        and b.pass_id is not null and b.pass_deducted > 0
      group by b.pass_id
    loop
      update public.lesson_passes lp
         set remaining_count = least(lp.total_count, lp.remaining_count + v_refund_row.amt),
             updated_at = now()
       where lp.id = v_refund_row.pass_id;
      if found then v_refund_total := v_refund_total + v_refund_row.amt; end if;
    end loop;
  else
    select b.pass_id, coalesce(sum(b.pass_deducted), 0)::int
      into v_pass_id, v_pass_deducted
    from public.bookings b
    where b.pro_id = v_pro and b.date = v_date
      and b.time = any(v_times[v_lo:v_hi])
      and b.last4 = v_last4
      and public.name_key(b.name) = public.name_key(v_name)
      and b.pass_id is not null and b.pass_deducted > 0
    group by b.pass_id
    order by sum(b.pass_deducted) desc
    limit 1;
    v_pass_deducted := coalesce(v_pass_deducted, 0);
  end if;

  delete from public.bookings b
  where b.pro_id = v_pro and b.date = v_date
    and b.time = any(v_times[v_lo:v_hi])
    and b.last4 = v_last4
    and public.name_key(b.name) = public.name_key(v_name);

  insert into public.cancellations(date, dow, pro_id, time, slot_count, name, last4, cancelled_at, same_day, pass_id, pass_deducted)
  values (v_date, public.dow_label(v_date), v_pro, v_start || '~' || v_end, v_cnt,
          v_first_name, v_last4, now(), v_same_day,
          case when v_same_day then v_pass_id else null end,
          case when v_same_day then v_pass_deducted else 0 end);

  return jsonb_build_object(
    'ok', true,
    'sameDay', v_same_day,
    'passRefunded', v_refund_total,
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

-- ── 회원: 시간 변경 비활성화 (2026-12-21) ───────────────────────────────────
-- · 회원이 스스로 시간을 바꾸면 담당 프로가 알 수 없어서 회원 셀프 시간 변경을 닫았습니다.
-- · 회원 화면(내 예약)에서 버튼·패널을 없앴고, 남아 있는 호출도 여기서 DISABLED 로 거절합니다.
-- · 같은 날 시간 변경은 관리자 화면(admin_reschedule_lesson)에서 수동으로 합니다.
create or replace function public.reschedule_lesson(
  p_booking_id text, p_name text, p_phone text, p_new_time text
)
returns jsonb
language sql immutable security definer set search_path = public, pg_temp as $$
  select public.fail_json('DISABLED', '시간 변경은 담당 프로에게 직접 문의해 주세요.')
$$;

-- ── 회원: 내 예약 조회 ──────────────────────────────────────────────────────
create or replace function public.get_my_bookings(p_payload jsonb)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_name text; v_last4 text; v_now text; v_today_key text;
  v_list jsonb; v_cancel_count int; v_cur_month text;
  v_pass_json jsonb; v_pick jsonb;
  v_left boolean;
begin
  v_name := public.norm_name(p_payload->>'name');
  v_last4 := public.norm_last4(p_payload->>'last4');
  if v_name = '' then return public.fail_json('INVALID_NAME', '이름을 입력해 주세요.'); end if;
  if v_last4 !~ '^\d{4}$' then return public.fail_json('INVALID_PHONE', '연락처 뒷 4자리를 숫자 4자리로 입력해 주세요.'); end if;

  v_now := public.kr_now_key();
  v_today_key := public.kr_today_key();
  -- v15: 좌타 표시 (이 회원의 레슨권 중 is_left_handed = true 가 하나라도 있는지)
  v_left := public.member_is_left_handed(v_name, v_last4);

  with mine as (
    select b.id, b.pro_id, b.date, b.time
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
    select g.pro_id, g.date, min(g.time) as start_t, max(g.time) as last_t, count(*)::int as duration,
           min(g.id)::text as id
    from grp g
    group by g.pro_id, g.date, g.gid
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', x.id,
      'pro', x.pro_id,
      'proName', public.pro_name(x.pro_id),
      'period', public.pro_period(x.pro_id),
      'date', to_char(x.date, 'YYYY-MM-DD'),
      'dow', public.dow_label(x.date),
      'dateLabel', public.short_date(x.date),
      'start', x.start_t,
      'end', x.end_t,
      'duration', x.duration,
      'sameDay', (to_char(x.date, 'YYYY-MM-DD') = v_today_key),
      'is_left_handed', v_left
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

  -- v11: 회원 본인 레슨권(있는 경우) — `내 예약` 에 유효기간·잔여 횟수 표시용
  -- v13: 여러 장 중 오늘 기준 가장 잘 맞는 한 장(이용중·만료 임박 순 → 없으면 이유에 맞는 한 장)을 고르고,
  --      전체 장 수(totalPasses)와 오늘 유효한 레슨권들의 잔여 합계(activeRemainingTotal)를 함께 돌려 줍니다.
  v_pick := public.pick_member_pass(v_name, v_last4, public.kr_today(), 1);
  if coalesce((v_pick->>'registered')::boolean, false) then
    v_pass_json := v_pick->'pass';
  end if;

  return jsonb_build_object(
    'ok', true, 'name', v_name, 'bookings', v_list, 'sameDayCancelCount', v_cancel_count,
    'pass', v_pass_json,
    'passState', v_pick->>'state',
    'totalPasses', coalesce((v_pick->>'totalPasses')::int, 0),
    'activeRemainingTotal', coalesce((v_pick->>'activeRemainingTotal')::int, 0)
  );
end $$;

-- ── 관리자: PIN 확인 ────────────────────────────────────────────────────────
create or replace function public.admin_check_pin(p_pin text) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists(select 1 from public.admin_config c where c.key = 'admin_pin' and c.value = coalesce(p_pin, ''))
$$;

-- ── 관리자: 레슨 횟수 집계 (프로별 · 월별 · 일별) ──────────────────────────
-- public.pros 의 모든 프로(활성·숨김)를 프로 ID 별 키로 집계합니다.
--  예: { "choi": 레슨, "choiCancel": 당일취소, "choiTotal": 합, "choiCount": 예약건수, "total": 전체 }
create or replace function public.lesson_stats(p_today date)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_pro_ids text[];
  v_keys text[] := array['total'];
  v_days jsonb;
  v_months jsonb := '{}'::jsonb;
  v_totals jsonb := jsonb_build_object('total', 0);
  r jsonb; mo jsonb; mk text; v_key text; pid text;
begin
  select coalesce(array_agg(p.id order by p.sort_order, p.id), '{}'::text[]) into v_pro_ids from public.pros p;
  foreach pid in array v_pro_ids loop
    v_keys := v_keys || array[pid, pid || 'Cancel', pid || 'Total', pid || 'Count'];
    v_totals := v_totals || jsonb_build_object(pid, 0, pid || 'Cancel', 0, pid || 'Total', 0, pid || 'Count', 0);
  end loop;

  with valid as (
    select b.date as d, b.pro_id as pro, b.name as nm, b.last4 as l4, b.time as t
    from public.bookings b
    where not public.is_admin_label(b.name)
      and b.pro_id = any(v_pro_ids)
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
    where c.same_day and c.pro_id = any(v_pro_ids)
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
  day_vals as (
    select m.d, jsonb_object_agg(kv.kk, kv.vv) as vals
    from merged m
    cross join lateral (values
      (m.pro, to_jsonb(m.lesson)),
      (m.pro || 'Cancel', to_jsonb(m.cancel)),
      (m.pro || 'Total', to_jsonb(m.lesson + m.cancel)),
      (m.pro || 'Count', to_jsonb(m.groups))
    ) kv(kk, vv)
    group by m.d
  ),
  day_tot as (
    select m.d, sum(m.lesson + m.cancel)::int as tot from merged m group by m.d
  )
  select coalesce(jsonb_agg(
      jsonb_build_object('date', to_char(day_tot.d, 'YYYY-MM-DD'), 'dow', public.dow_label(day_tot.d), 'total', day_tot.tot)
        || day_vals.vals
      order by day_tot.d), '[]'::jsonb)
    into v_days
  from day_tot
  join day_vals on day_vals.d = day_tot.d;

  for r in select value from jsonb_array_elements(v_days) loop
    mk := left(r->>'date', 7);
    mo := coalesce(v_months->mk, jsonb_build_object('month', mk, 'days', 0));
    foreach v_key in array v_keys loop
      mo := jsonb_set(mo, array[v_key], to_jsonb(coalesce((mo->>v_key)::int, 0) + coalesce((r->>v_key)::int, 0)));
      v_totals := jsonb_set(v_totals, array[v_key], to_jsonb(coalesce((v_totals->>v_key)::int, 0) + coalesce((r->>v_key)::int, 0)));
    end loop;
    mo := jsonb_set(mo, '{days}', to_jsonb(coalesce((mo->>'days')::int, 0) + 1));
    v_months := jsonb_set(v_months, array[mk], mo);
  end loop;

  select coalesce(jsonb_agg(value order by key), '[]'::jsonb) into v_months from jsonb_each(v_months);

  return jsonb_build_object(
    'unit', 'slot', 'slotMinutes', 20, 'today', to_char(p_today, 'YYYY-MM-DD'),
    'proIds', to_jsonb(v_pro_ids),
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
  v_bookings jsonb; v_blocks jsonb; v_cancels jsonb; v_pros jsonb;
  v_total int; v_same int; v_bypro jsonb; v_stats jsonb; v_passes jsonb;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;

  -- v17: 관리자 화면은 오픈 기간을 줄여도 이미 들어온 먼 날짜 예약을 볼 수 있도록 항상 최대 12주까지 이동합니다.
  v_ws := public.resolve_week_start_limit(p_week_start, v_today, 12);
  v_we := v_ws + 6;

  select coalesce(jsonb_agg(jsonb_build_object(
      'pro', b.pro_id,
      'date', to_char(b.date, 'YYYY-MM-DD'),
      'time', b.time,
      'name', b.name,
      'last4', b.last4,
      'is_left_handed', public.member_is_left_handed(b.name, b.last4),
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
      'is_left_handed', public.member_is_left_handed(c.name, c.last4),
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

  -- 프로 관리 탭: 숨김(active=false) 프로까지 모두 + 예약·취소 기록 수
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id,
      'name', p.name,
      'badge', p.badge,
      'active', p.active,
      'sort_order', p.sort_order,
      'weekday_blocks', p.weekday_blocks,
      'saturday_blocks', p.saturday_blocks,
      'off_days', coalesce(p.off_days, '[0,1]'::jsonb),
      'bookingCount', (select count(*) from public.bookings b where b.pro_id = p.id and not public.is_admin_label(b.name)),
      'cancelCount', (select count(*) from public.cancellations c where c.pro_id = p.id)
    ) order by p.sort_order, p.id), '[]'::jsonb)
    into v_pros
  from public.pros p;

  v_stats := public.lesson_stats(v_today);

  -- v11: 회원 레슨권 전체 목록 (관리자 `레슨횟수 → 회원 레슨권 관리` 탭)
  select coalesce(jsonb_agg(public.pass_to_json(lp, v_today) order by lp.id desc), '[]'::jsonb)
    into v_passes
  from public.lesson_passes lp;

  return jsonb_build_object(
    'ok', true, 'admin', true,
    'today', public.kr_today_key(),
    'now', public.kr_now_key(),
    'rev', coalesce((select rev from public.sync_state where id = 1), 0),
    'allow_same_day', public.allow_same_day(),
    'max_weeks_ahead', public.max_weeks_ahead(),
    'weekStart', to_char(v_ws, 'YYYY-MM-DD'),
    'bookings', v_bookings,
    'blocks', v_blocks,
    'cancels', v_cancels,
    'cancelsTotal', v_total,
    'cancelsSameDay', v_same,
    'cancelsByPro', v_bypro,
    'lessonStats', v_stats,
    'closures', public.closures_json(),
    'passes', v_passes,
    'pros', v_pros
  );
end $$;

-- ── 관리자: 엑셀 백업 — 전체 예약 · 취소 · 차단 내역 (주/건수 제한 없음) ────────
create or replace function public.admin_export_all(p_pin text)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_bookings jsonb; v_cancels jsonb; v_blocks jsonb; v_passes jsonb;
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
      'is_left_handed', public.member_is_left_handed(b.name, b.last4),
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
      'is_left_handed', public.member_is_left_handed(c.name, c.last4),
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

  select coalesce(jsonb_agg(public.pass_to_json(lp, public.kr_today()) order by lp.id desc), '[]'::jsonb)
    into v_passes
  from public.lesson_passes lp;

  return jsonb_build_object(
    'ok', true,
    'exportedAt', public.kr_now_key(),
    'today', public.kr_today_key(),
    'bookings', v_bookings,
    'cancels', v_cancels,
    'blocks', v_blocks,
    'closures', public.closures_json(),
    'passes', v_passes
  );
end $$;

-- ── 관리자: 대리 예약 (하루 1회 제한 없음, 정기휴무 시간도 저장) ────────────
--  v11: p_deduct_pass(기본 true) — 같은 이름·회원번호의 레슨권이 있으면 유효기간·잔여 횟수를 확인하고
--  차감합니다(true). false 면 차감 없이 저장합니다. 레슨권이 없으면 그대로 저장됩니다.
--  반환형이 바뀌었으므로 이전 2인자 버전은 먼저 지웁니다.
drop function if exists public.admin_book_lesson(text, jsonb);
create or replace function public.admin_book_lesson(p_pin text, p_payload jsonb, p_deduct_pass boolean default true)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_name text; v_raw4 text; v_last4 text; v_pro text; v_date date; v_time text; v_duration int;
  v_type text; v_slots text[]; v_idx int; v_times text[];
  v_now text; v_blocks jsonb; v_st jsonb; v_t text; v_date_s text;
  v_dow text; v_end_t text; v_msg text; v_reason text; v_reg_note text; v_st0 jsonb;
  v_cl jsonb;
  v_deduct boolean; v_pass public.lesson_passes%rowtype; v_pass_id bigint; v_pass_remaining int;
  v_pick jsonb; v_ppass jsonb; v_pstart text; v_pend text;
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
  if v_pro = '' or not exists(select 1 from public.pros pr where pr.id = v_pro) then
    return public.fail_json('INVALID_PRO', '담당 프로를 선택해 주세요.');
  end if;
  if v_date is null then return public.fail_json('INVALID_DATE', '날짜를 선택해 주세요.'); end if;
  if v_time = '' then return public.fail_json('INVALID_TIME', '시간을 선택해 주세요.'); end if;

  -- 휴장일이면 대리 예약도 거졀 (휴장일 설정에서 삭제한 뒤 예약)
  v_cl := public.closure_for(v_date);
  if v_cl is not null then
    return public.fail_json('HOLIDAY',
      '휴장일입니다.' || case when coalesce(v_cl->>'reason', '') <> '' then ' (' || (v_cl->>'reason') || ')' else '' end
      || ' [휴장일 설정]에서 해제한 뒤 예약해 주세요.');
  end if;

  v_type := public.day_type(v_pro, v_date);
  if v_type = 'closed' then
    return public.fail_json('CLOSED_DAY',
      case when public.holiday_name(v_date) <> ''
        then to_char(v_date, 'YYYY-MM-DD') || '(' || public.holiday_name(v_date) || ')은 ' || public.pro_name(v_pro) || ' 프로 레슨이 없습니다.'
        else public.pro_name(v_pro) || ' 프로 레슨이 없습니다.' end);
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
  v_reg_note := case when public.is_pro_off_day(v_pro, v_date) and not coalesce((v_st0->>'opened')::boolean, false)
    then ' (정기휴무 시간에 넣은 대리 예약)' else '' end;

  -- v11: 관리자 대리 예약 레슨권 차감(p_deduct_pass, 기본 true)
  -- v13: 회원당 여러 장 — 회원 단위 잠금 안에서 만료 임박 순(FIFO)으로 고른 레슨권 한 장에서만 차감합니다.
  v_deduct := coalesce(p_deduct_pass, true);
  if v_deduct then
    perform pg_advisory_xact_lock(hashtext('pass_member|' || lower(public.name_key(v_name)) || '|' || v_last4));
    v_pick := public.pick_member_pass(v_name, v_last4, v_date, v_duration);
    if coalesce((v_pick->>'registered')::boolean, false) then
      if coalesce(v_pick->>'state', '') <> 'PASS' then
        v_ppass := coalesce(v_pick->'pass', '{}'::jsonb);
        v_pstart := replace(coalesce(v_ppass->>'start_date', ''), '-', '.');
        v_pend := replace(coalesce(v_ppass->>'end_date', ''), '-', '.');
        -- v14: 시작전(PASS_NOT_STARTED) 차단 없음 — 미리 쓰기 허용, 잔여 부족·만료만 막습니다
        if coalesce(v_pick->>'state', '') = 'PASS_INSUFFICIENT' then
          return public.fail_json('PASS_INSUFFICIENT',
            '잔여 횟수가 부족합니다. (남은 횟수 ' || coalesce((v_ppass->>'remaining_count')::int, 0) || '회 · 필요 ' || v_duration || '회) [레슨권 차감]을 해제하고 저장할 수 있습니다.');
        end if;
        return public.fail_json('PASS_EXPIRED',
          '레슨권 유효기간이 지났습니다. (' || v_pstart || ' ~ ' || v_pend || ') [레슨권 차감]을 해제하고 저장해 주세요.');
      end if;
      v_pass_id := (v_pick->>'passId')::bigint;
      perform pg_advisory_xact_lock(hashtext('pass|' || v_pass_id));
      select lp.* into v_pass from public.lesson_passes lp where lp.id = v_pass_id;
      if not found then
        v_pass_id := null;
        v_pick := public.pick_member_pass(v_name, v_last4, v_date, v_duration);
        if coalesce((v_pick->>'registered')::boolean, false) then
          return public.fail_json('PASS_INSUFFICIENT', '레슨권 정보가 방금 바뀌었습니다. 새로고침 후 다시 시도해 주세요.');
        end if;
      else
        -- v14: 시작일 전(v_date < start_date)은 막지 않습니다(땡겨 쓰기). 만료와 잔여만 확인합니다.
        if v_date > v_pass.end_date then
          return public.fail_json('PASS_EXPIRED',
            '레슨권 유효기간이 지났습니다. (' || to_char(v_pass.start_date, 'YYYY.MM.DD') || ' ~ ' || to_char(v_pass.end_date, 'YYYY.MM.DD') || ') [레슨권 차감]을 해제하고 저장해 주세요.');
        end if;
        if v_pass.remaining_count < v_duration then
          return public.fail_json('PASS_INSUFFICIENT',
            '잔여 횟수가 부족합니다. (남은 횟수 ' || v_pass.remaining_count || '회 · 필요 ' || v_duration || '회) [레슨권 차감]을 해제하고 저장할 수 있습니다.');
        end if;
      end if;
    end if;
  end if;

  begin
    foreach v_t in array v_times loop
      insert into public.bookings(date, dow, pro_id, time, name, last4, booked_at, status, pass_id, pass_deducted)
      values (v_date, public.dow_label(v_date), v_pro, v_t, v_name, v_last4, now(), '예약',
              v_pass_id,
              case when v_pass_id is not null and v_t = v_times[1] then v_duration else 0 end);
    end loop;
    if v_pass_id is not null then
      update public.lesson_passes lp
         set remaining_count = lp.remaining_count - v_duration, updated_at = now()
       where lp.id = v_pass_id and lp.remaining_count >= v_duration
       returning lp.remaining_count into v_pass_remaining;
      if v_pass_remaining is null then
        raise exception 'PASS_INSUFFICIENT' using errcode = 'P0001';
      end if;
    end if;
  exception when unique_violation then
    return public.fail_json('SLOT_TAKEN', '방금 예약이 들어왔습니다. 새로고침 후 다시 선택해 주세요.');
  when sqlstate 'P0001' then
    return public.fail_json('PASS_INSUFFICIENT', '잔여 횟수가 부족합니다. 새로고침 후 다시 시도해 주세요.');
  end;

  v_dow := public.dow_label(v_date);
  v_end_t := left((v_times[array_length(v_times, 1)]::time + interval '20 minutes')::text, 5);

  return jsonb_build_object(
    'ok', true,
    'message', v_name || '님 ' || public.short_date(v_date) || ' ' || v_times[1] || ' 대리 예약을 저장했습니다.' || v_reg_note
      || case when v_pass_id is not null then ' (레슨권 ' || v_duration || '회 차감 · 남은 ' || v_pass_remaining || '회)' else '' end,
    'pass', case when v_pass_id is not null then jsonb_build_object(
        'id', v_pass_id, 'total_count', v_pass.total_count, 'remaining_count', v_pass_remaining,
        'start_date', to_char(v_pass.start_date, 'YYYY-MM-DD'), 'end_date', to_char(v_pass.end_date, 'YYYY-MM-DD')
      ) else null end,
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
  v_refund_row record; v_refund_total int := 0;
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

  -- v11: 관리자 취소는 당일 취소여도 레슨권 차감분을 항상 복구합니다.
  for v_refund_row in
    select b.pass_id, sum(b.pass_deducted)::int as amt
    from public.bookings b
    where b.pro_id = v_pro and b.date = v_date
      and b.time = any(v_times[v_lo:v_hi])
      and b.last4 = v_last4
      and public.name_key(b.name) = public.name_key(v_name)
      and b.pass_id is not null and b.pass_deducted > 0
    group by b.pass_id
  loop
    update public.lesson_passes lp
       set remaining_count = least(lp.total_count, lp.remaining_count + v_refund_row.amt),
           updated_at = now()
     where lp.id = v_refund_row.pass_id;
    if found then v_refund_total := v_refund_total + v_refund_row.amt; end if;
  end loop;

  delete from public.bookings b
  where b.pro_id = v_pro and b.date = v_date
    and b.time = any(v_times[v_lo:v_hi])
    and b.last4 = v_last4
    and public.name_key(b.name) = public.name_key(v_name);

  -- v12: 관리자 취소는 위에서 이미 복구했으므로 pass_id=null·pass_deducted=0 으로 남깁니다
  --      (나중에 이 취소기록을 삭제해도 레슨권이 다시 복구되지 않습니다).
  insert into public.cancellations(date, dow, pro_id, time, slot_count, name, last4, cancelled_at, same_day, pass_id, pass_deducted)
  values (v_date, public.dow_label(v_date), v_pro, v_start || '~' || v_end, v_cnt,
          v_names[v_lo], v_last4, now(), v_same_day, null, 0);

  return jsonb_build_object(
    'ok', true,
    'passRefunded', v_refund_total,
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

-- ── 관리자: 같은 날 · 같은 프로 안에서 예약 시간 수동 변경 ──────────────────
-- · p_time = 지금 예약된 칸의 시작 시각(1타임이면 그 칸, 2타임이면 앞 칸).
-- · 같은 날 · 같은 프로 안에서만 옮깁니다(날짜·프로 인자 없음).
-- · 예약 묶음(연속 1~2칸)을 통째로 옮기며, 옮길 칸이 그 프로 시간표에 있고
--   예약불가가 아니며 다른 예약과 겹치지 않아야 합니다(자기 묶음과 겹치는 것은 허용).
-- · bookings.time 만 바꾸고 취소기록(cancellations)은 만들지 않습니다(당일취소 차감 없음).
create or replace function public.admin_reschedule_lesson(
  p_pin text, p_pro text, p_date date, p_time text, p_new_time text
)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_pro text; v_date date; v_date_s text; v_dow text;
  v_time text; v_new_time text;
  v_name text; v_last4 text;
  v_times text[]; v_ids bigint[]; v_n int; v_i int; v_lo int; v_hi int; v_cnt int;
  v_old_start text; v_old_last text; v_old_end text;
  v_now text; v_type text; v_slots text[]; v_idx int;
  v_new_times text[]; v_t text; v_k int;
  v_blocks jsonb; v_st jsonb; v_reason text; v_msg text;
  v_end_t text; v_cl jsonb;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;

  v_pro := public.pro_id_of(p_pro);
  v_date := p_date;
  v_time := public.norm_time(p_time);
  v_new_time := public.norm_time(p_new_time);

  if v_pro = '' or not exists(select 1 from public.pros pr where pr.id = v_pro) then
    return public.fail_json('INVALID_PRO', '담당 프로를 선택해 주세요.');
  end if;
  if v_date is null then
    return public.fail_json('INVALID_DATE', '날짜를 선택해 주세요.');
  end if;
  if v_time = '' then
    return public.fail_json('INVALID_INPUT', '시간을 변경할 예약을 선택해 주세요.');
  end if;
  if v_new_time !~ '^[0-2][0-9]:[0-5][0-9]$' then
    return public.fail_json('INVALID_TIME', '변경할 시간을 선택해 주세요.');
  end if;

  -- 휴장일에는 시간을 옮길 수 없음
  v_cl := public.closure_for(v_date);
  if v_cl is not null then
    return public.fail_json('HOLIDAY',
      '휴장일입니다.' || case when coalesce(v_cl->>'reason', '') <> '' then ' (' || (v_cl->>'reason') || ')' else '' end
      || ' 시간을 변경할 수 없습니다.');
  end if;

  v_date_s := to_char(v_date, 'YYYY-MM-DD');
  perform pg_advisory_xact_lock(hashtext('book|' || v_date_s || '|admin'));

  -- 그 시간에 예약된 회원 찾기 (관리자 라벨 제외)
  select b.name, b.last4 into v_name, v_last4
  from public.bookings b
  where b.pro_id = v_pro and b.date = v_date and b.time = v_time
    and not public.is_admin_label(b.name)
  limit 1;
  if v_name is null then
    return public.fail_json('NOT_FOUND', '해당 시간에 예약이 없습니다. 새로고침 후 다시 시도해 주세요.');
  end if;

  -- 같은 회원 · 같은 날 · 같은 프로의 예약 중 이 칸이 속한 연속 묶음 (1~2칸)
  select array_agg(b.id order by b.time), array_agg(b.time order by b.time)
    into v_ids, v_times
  from public.bookings b
  where b.pro_id = v_pro and b.date = v_date and b.last4 = v_last4
    and public.name_key(b.name) = public.name_key(v_name)
    and not public.is_admin_label(b.name);

  v_n := array_length(v_times, 1);
  v_i := array_position(v_times, v_time);
  if v_i is null then
    return public.fail_json('NOT_FOUND', '해당 시간에 예약이 없습니다. 새로고침 후 다시 시도해 주세요.');
  end if;

  v_lo := v_i;
  while v_lo > 1 and (v_times[v_lo - 1])::time + interval '20 minutes' = (v_times[v_lo])::time loop
    v_lo := v_lo - 1;
  end loop;
  v_hi := v_i;
  while v_hi < v_n and (v_times[v_hi])::time + interval '20 minutes' = (v_times[v_hi + 1])::time loop
    v_hi := v_hi + 1;
  end loop;

  v_cnt := v_hi - v_lo + 1;
  if v_cnt > 2 then
    return public.fail_json('INVALID_DURATION', '3칸 이상 이어진 예약은 시간 변경할 수 없습니다. 먼저 예약을 정리해 주세요.');
  end if;

  v_old_start := v_times[v_lo];
  v_old_last := v_times[v_hi];
  v_old_end := left((v_old_last::time + interval '20 minutes')::text, 5);

  if v_new_time = v_old_start then
    return public.fail_json('SAME_TIME', '이미 예약된 시간입니다. 다른 시간을 선택해 주세요.');
  end if;

  v_now := public.kr_now_key();
  if (v_date_s || ' ' || v_old_start) <= v_now then
    return public.fail_json('PAST_SLOT', '이미 시작한 수업은 시간을 변경할 수 없습니다.');
  end if;

  v_type := public.day_type(v_pro, v_date);
  v_slots := public.slots_for_type(v_pro, v_type);
  v_idx := array_position(v_slots, v_new_time) - 1;
  if v_idx is null or v_idx < 0 then
    return public.fail_json('INVALID_TIME', '선택한 시간은 ' || public.pro_name(v_pro) || ' 프로의 레슨 시간이 아닙니다.');
  end if;

  v_new_times := array[v_new_time];
  if v_cnt = 2 then
    if not public.is_two_start(v_pro, v_type, v_idx) then
      return public.fail_json('INVALID_DURATION',
        '이 시간은 2타임 연속 예약이 불가합니다. 휴게시간 직전이거나 그날 마지막 타임입니다. 다른 시간을 선택해 주세요.');
    end if;
    v_new_times := array[v_new_time, v_slots[v_idx + 2]];
  end if;

  v_blocks := public.blocks_json(null, null);
  foreach v_t in array v_new_times loop
    if (v_date_s || ' ' || v_t) <= v_now then
      return public.fail_json('PAST_SLOT', '이미 지난 시간으로는 변경할 수 없습니다. 새로고침 후 다시 선택해 주세요.');
    end if;
    if exists(select 1 from public.bookings b
               where b.pro_id = v_pro and b.date = v_date and b.time = v_t
                 and not (b.id = any(v_ids[v_lo:v_hi]))) then
      return public.fail_json('SLOT_TAKEN', v_t || ' 시간은 이미 예약되어 있습니다. 다른 시간을 선택해 주세요.');
    end if;
    v_st := public.slot_state(v_blocks, v_pro, v_date_s, v_t);
    if (v_st->>'blocked')::boolean then
      v_reason := coalesce(v_st->>'reason', '');
      v_msg := v_t || ' 시간은 예약을 받지 않습니다.'
        || case when v_reason <> '' then ' (' || v_reason || ')' else '' end
        || ' 다른 시간을 선택해 주세요.';
      return public.fail_json('BLOCKED', v_msg);
    end if;
  end loop;

  -- bookings.time 만 원자적으로 변경 (새 묶음이 옛 묶음과 겹칠 수 있어 이동 방향에 따라 순서를 정합니다)
  begin
    if v_new_time > v_old_start then
      for v_k in reverse v_cnt..1 loop
        update public.bookings b set time = v_new_times[v_k] where b.id = v_ids[v_lo + v_k - 1];
      end loop;
    else
      for v_k in 1..v_cnt loop
        update public.bookings b set time = v_new_times[v_k] where b.id = v_ids[v_lo + v_k - 1];
      end loop;
    end if;
  exception when unique_violation then
    return public.fail_json('SLOT_TAKEN', '방금 다른 예약이 들어왔습니다. 새로고침 후 다른 시간을 선택해 주세요.');
  end;

  v_dow := public.dow_label(v_date);
  v_end_t := left((v_new_times[array_length(v_new_times, 1)]::time + interval '20 minutes')::text, 5);

  return jsonb_build_object(
    'ok', true,
    'message', v_name || '님 예약 시간을 ' || v_old_start || ' ~ ' || v_old_end
      || ' → ' || v_new_times[1] || ' ~ ' || v_end_t || '(으)로 변경했습니다.',
    'rescheduled', jsonb_build_object(
      'id', v_ids[v_lo]::text,
      'pro', v_pro, 'proName', public.pro_name(v_pro), 'period', public.pro_period(v_pro),
      'date', v_date_s, 'dow', v_dow, 'dateLabel', public.short_date(v_date),
      'oldStart', v_old_start, 'oldEnd', v_old_end,
      'start', v_new_times[1], 'end', v_end_t, 'duration', v_cnt,
      'slots', to_jsonb(v_new_times), 'name', v_name, 'last4', v_last4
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

-- ── 관리자: 휴장일 추가 (한번만 · 매월 날짜 · 매월 요일) ──────────────────
-- p_payload: {date:'YYYY-MM-DD', repeat:'once'|'monthly'|'monthly_weekday', reason:'',
--             week_of_month: 1~4 | -1(마지막 주), day_of_week: 0(일)~6(토)}
--  · once: 그 날짜 하루 휴장. 같은 날짜가 이미 있으면 DUPLICATE.
--  · monthly: date 의 일(day)을 day_of_month 로 저장해 매달 그 일마다 휴장. 이미 있으면 DUPLICATE.
--  · monthly_weekday: 매월 week_of_month 번째 day_of_week 요일. (week_of_month, day_of_week) 중복이면 DUPLICATE.
create or replace function public.admin_add_closure(p_pin text, p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_date date; v_date_s text; v_repeat text; v_reason text;
  v_day int; v_wom int; v_dow int; v_id bigint; v_dup boolean;
  v_wom_txt text; v_dow_txt text; v_wom_label text; v_dow_label text;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;

  v_repeat := lower(btrim(coalesce(p_payload->>'repeat', '')));
  if v_repeat = '' then v_repeat := 'once'; end if;
  if v_repeat not in ('once', 'monthly', 'monthly_weekday') then
    return public.fail_json('INVALID_REPEAT', '반복은 한번만 · 매월 날짜 · 매월 요일 중에서 선택해 주세요.');
  end if;

  v_reason := btrim(regexp_replace(coalesce(p_payload->>'reason', ''), '\s+', ' ', 'g'));
  if char_length(v_reason) > 60 then return public.fail_json('INVALID_REASON', '사유는 60자 이내로 입력해 주세요.'); end if;

  if v_repeat = 'monthly_weekday' then
    -- 주차: 1~4 또는 -1(마지막 주)
    v_wom_txt := btrim(coalesce(p_payload->>'week_of_month', ''));
    if v_wom_txt = '' then
      return public.fail_json('INVALID_WEEK', '몇 번째 주인지 선택해 주세요. (1~4 또는 -1=마지막 주)');
    end if;
    if v_wom_txt !~ '^-?[0-9]{1,2}$' then
      return public.fail_json('INVALID_WEEK', '주차는 1~4 또는 -1(마지막 주)만 선택할 수 있습니다.');
    end if;
    v_wom := v_wom_txt::int;
    if v_wom not in (1, 2, 3, 4, -1) then
      return public.fail_json('INVALID_WEEK', '주차는 1~4 또는 -1(마지막 주)만 선택할 수 있습니다.');
    end if;
    -- 요일: 0=일 … 6=토 (Postgres EXTRACT(DOW) · JS getDay() 와 같은 기준)
    v_dow_txt := btrim(coalesce(p_payload->>'day_of_week', ''));
    if v_dow_txt = '' then
      return public.fail_json('INVALID_DOW', '요일을 선택해 주세요. (0=일 … 6=토)');
    end if;
    if v_dow_txt !~ '^[0-6]$' then
      return public.fail_json('INVALID_DOW', '요일은 0(일)~6(토) 중에서 선택해 주세요.');
    end if;
    v_dow := v_dow_txt::int;

    v_wom_label := case v_wom when -1 then '마지막 주' when 1 then '첫째 주' when 2 then '둘째 주' when 3 then '셋째 주' when 4 then '넷째 주' end;
    v_dow_label := (array['일','월','화','수','목','금','토'])[v_dow + 1];

    select exists(select 1 from public.closures c
      where c.repeat_type = 'monthly_weekday' and c.week_of_month = v_wom and c.day_of_week = v_dow) into v_dup;
    if v_dup then
      return public.fail_json('DUPLICATE', '매월 ' || v_wom_label || ' ' || v_dow_label || '요일은 이미 휴장일로 등록되어 있습니다.');
    end if;
    begin
      insert into public.closures(repeat_type, date, day_of_month, week_of_month, day_of_week, reason)
      values ('monthly_weekday', null, null, v_wom, v_dow, v_reason) returning id into v_id;
    exception when unique_violation then
      return public.fail_json('DUPLICATE', '매월 ' || v_wom_label || ' ' || v_dow_label || '요일은 이미 휴장일로 등록되어 있습니다.');
    end;

    return jsonb_build_object(
      'ok', true,
      'message', '매월 ' || v_wom_label || ' ' || v_dow_label || '요일을 휴장일로 추가했습니다.',
      'closure', jsonb_build_object(
        'id', v_id, 'repeat', 'monthly_weekday', 'date', null,
        'day_of_month', null, 'week_of_month', v_wom, 'day_of_week', v_dow, 'reason', v_reason
      )
    );
  end if;

  v_date := public.norm_date(p_payload->>'date');
  if v_date is null then return public.fail_json('INVALID_DATE', '날짜를 선택해 주세요.'); end if;

  v_date_s := to_char(v_date, 'YYYY-MM-DD');
  v_day := extract(day from v_date)::int;

  if v_repeat = 'once' then
    select exists(select 1 from public.closures c where c.repeat_type = 'once' and c.date = v_date) into v_dup;
    if v_dup then
      return public.fail_json('DUPLICATE', v_date_s || ' 날짜는 이미 휴장일로 등록되어 있습니다.');
    end if;
    begin
      insert into public.closures(repeat_type, date, day_of_month, reason)
      values ('once', v_date, null, v_reason) returning id into v_id;
    exception when unique_violation then
      return public.fail_json('DUPLICATE', v_date_s || ' 날짜는 이미 휴장일로 등록되어 있습니다.');
    end;
  else
    select exists(select 1 from public.closures c where c.repeat_type = 'monthly' and c.day_of_month = v_day) into v_dup;
    if v_dup then
      return public.fail_json('DUPLICATE', '매월 ' || v_day || '일은 이미 휴장일로 등록되어 있습니다.');
    end if;
    begin
      insert into public.closures(repeat_type, date, day_of_month, reason)
      values ('monthly', v_date, v_day, v_reason) returning id into v_id;
    exception when unique_violation then
      return public.fail_json('DUPLICATE', '매월 ' || v_day || '일은 이미 휴장일로 등록되어 있습니다.');
    end;
  end if;

  return jsonb_build_object(
    'ok', true,
    'message', case when v_repeat = 'monthly'
      then '매월 ' || v_day || '일을 휴장일로 추가했습니다.'
      else public.short_date(v_date) || '(' || public.dow_label(v_date) || ')을 휴장일로 추가했습니다.' end,
    'closure', jsonb_build_object(
      'id', v_id, 'repeat', v_repeat, 'date', v_date_s,
      'day_of_month', case when v_repeat = 'monthly' then v_day else null end,
      'week_of_month', null, 'day_of_week', null,
      'reason', v_reason
    )
  );
end $$;

-- ── 관리자: 휴장일 삭제 ───────────────────────────────────────────────────
create or replace function public.admin_delete_closure(p_pin text, p_id bigint)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_row public.closures;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;

  delete from public.closures c where c.id = p_id returning c.* into v_row;
  if v_row.id is null then
    return public.fail_json('NOT_FOUND', '이미 삭제되었거나 없는 휴장일입니다. 새로고침 후 다시 시도해 주세요.');
  end if;

  return jsonb_build_object(
    'ok', true,
    'message', case v_row.repeat_type
      when 'monthly' then '매월 ' || v_row.day_of_month || '일 휴장일을 삭제했습니다.'
      when 'monthly_weekday' then '매월 '
        || case v_row.week_of_month when -1 then '마지막 주' when 1 then '첫째 주' when 2 then '둘째 주' when 3 then '셋째 주' when 4 then '넷째 주' else v_row.week_of_month::text || '째 주' end
        || ' ' || (array['일','월','화','수','목','금','토'])[coalesce(v_row.day_of_week, 0) + 1] || '요일 휴장일을 삭제했습니다.'
      else public.short_date(v_row.date) || ' 휴장일을 삭제했습니다.' end,
    'deleted', jsonb_build_object(
      'id', v_row.id, 'repeat', v_row.repeat_type,
      'date', to_char(v_row.date, 'YYYY-MM-DD'), 'day_of_month', v_row.day_of_month,
      'week_of_month', v_row.week_of_month, 'day_of_week', v_row.day_of_week, 'reason', v_row.reason
    )
  );
end $$;

-- ── 관리자: 취소기록 삭제 (당일취소면 차감된 레슨권을 자동 복구) ─────────────
-- · v12: 회원 당일 취소 기록(same_day=true)이 레슨권 차감(pass_id·pass_deducted)을 들고 있으면
--   기록을 지우는 같은 트랜잭션에서 lesson_passes.remaining_count 를 pass_deducted 만큼 복구합니다.
--   (레슨권 잠금 pass|id 안에서 total_count 를 넘지 않게 복구, trg_sync_lesson_passes 가 자동으로 rev 증가)
-- · 회원 사전 취소·관리자 취소 기록은 pass_id=null·pass_deducted=0 이라 삭제해도 이중 복구되지 않습니다.
-- · 레슨예약 앱 단독으로 동작합니다(회원관리 앱과 연동 없음).
create or replace function public.admin_delete_cancellation(p_pin text, p_id bigint)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_row public.cancellations;
  v_refunded int := 0;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '비밀번호가 올바르지 않습니다.');
  end if;

  delete from public.cancellations c where c.id = p_id returning c.* into v_row;
  if v_row.id is null then
    return public.fail_json('NOT_FOUND', '이미 삭제되었거나 없는 취소 기록입니다. 새로고침 후 다시 시도해 주세요.');
  end if;

  -- v12: 당일 취소로 차감이 남아 있는 레슨권이 있으면 삭제와 함께 원자적으로 복구
  if v_row.same_day and v_row.pass_id is not null and coalesce(v_row.pass_deducted, 0) > 0 then
    perform pg_advisory_xact_lock(hashtext('pass|' || v_row.pass_id::text));
    update public.lesson_passes lp
       set remaining_count = least(lp.total_count, lp.remaining_count + v_row.pass_deducted),
           updated_at = now()
     where lp.id = v_row.pass_id;
    if found then
      v_refunded := v_row.pass_deducted;
    end if;
  end if;

  return jsonb_build_object(
    'ok', true,
    'passRefunded', v_refunded,
    'message', case
      when v_refunded > 0 then '당일 취소 기록을 삭제하고 레슨권 ' || v_refunded || '회를 자동 복구했습니다.'
      when v_row.same_day then '당일 취소 기록을 삭제했습니다. (연결된 차감 레슨권 없음)'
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
      'passId', v_row.pass_id,
      'passDeducted', v_row.pass_deducted,
      'cancelledAt', to_char(v_row.cancelled_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')
    )
  );
end $$;

-- ── 프로 관리: 시간 블록 정리·검증 ([{label, from_t, to_t}] → 정리된 jsonb, 잘못되면 null) ──
create or replace function public.pro_blocks_norm(p_blocks jsonb) returns jsonb
language plpgsql immutable as $$
declare
  v_out jsonb := '[]'::jsonb;
  v_item jsonb; v_label text; v_from text; v_to text; v_prev_to text := null;
begin
  if p_blocks is null or jsonb_typeof(p_blocks) = 'null' then return '[]'::jsonb; end if;
  if jsonb_typeof(p_blocks) <> 'array' then return null; end if;
  for v_item in select value from jsonb_array_elements(p_blocks) loop
    if jsonb_typeof(v_item) <> 'object' then return null; end if;
    v_label := btrim(regexp_replace(coalesce(v_item->>'label', ''), '\s+', ' ', 'g'));
    if char_length(v_label) > 20 then return null; end if;
    v_from := public.norm_time(v_item->>'from_t');
    v_to := public.norm_time(v_item->>'to_t');
    if v_from = '' or v_to = '' then return null; end if;
    if v_to < v_from then return null; end if;
    if (extract(epoch from (v_to::time - v_from::time))::int % 1200) <> 0 then return null; end if;
    if v_prev_to is not null and v_from <= v_prev_to then return null; end if;
    v_prev_to := v_to;
    v_out := v_out || jsonb_build_array(jsonb_build_object('label', v_label, 'from_t', v_from, 'to_t', v_to));
  end loop;
  return v_out;
end $$;

-- ── 관리자: 프로 추가·수정 (프로 관리) ───────────────────────────────────────
-- v4: p_off_days 추가(기본 '[0,1]' = 일·월 휴무). 이전 8인자 버전은 시그니처가 달라 먼저 지웁니다.
drop function if exists public.admin_save_pro(text, text, text, text, boolean, int, jsonb, jsonb);
create or replace function public.admin_save_pro(
  p_pin text, p_id text, p_name text, p_badge text, p_active boolean,
  p_sort_order int, p_weekday_blocks jsonb, p_saturday_blocks jsonb,
  p_off_days jsonb default '[0,1]'::jsonb
)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_id text; v_name text; v_badge text; v_sort int;
  v_wb jsonb; v_sb jsonb; v_od jsonb; v_created boolean;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '비밀번호가 올바르지 않습니다.');
  end if;

  v_name := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  if v_name = '' then return public.fail_json('INVALID_NAME', '프로 이름을 입력해 주세요.'); end if;
  if char_length(v_name) > 20 then return public.fail_json('INVALID_NAME', '프로 이름은 20자 이내로 입력해 주세요.'); end if;

  v_badge := btrim(coalesce(p_badge, ''));
  if char_length(v_badge) > 10 then return public.fail_json('INVALID_BADGE', '배지는 10자 이내로 입력해 주세요.'); end if;

  v_id := lower(btrim(coalesce(p_id, '')));
  if v_id <> '' and v_id !~ '^[a-z0-9_]{1,32}$' then
    return public.fail_json('INVALID_ID', '프로 ID는 영문 소문자·숫자·밑줄(_) 1~32자여야 합니다.');
  end if;
  if v_id = '' then
    loop
      v_id := 'pro_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 8);
      exit when not exists(select 1 from public.pros pr where pr.id = v_id);
    end loop;
    v_created := true;
  else
    v_created := not exists(select 1 from public.pros pr where pr.id = v_id);
  end if;

  v_wb := public.pro_blocks_norm(coalesce(p_weekday_blocks, '[]'::jsonb));
  if v_wb is null then
    return public.fail_json('INVALID_BLOCKS', '평일 시간 블록을 확인해 주세요. 시각은 HH:MM·20분 단위이고, 종료가 시작보다 빠르거나 블록이 겹칠 수 없습니다.');
  end if;
  v_sb := public.pro_blocks_norm(coalesce(p_saturday_blocks, '[]'::jsonb));
  if v_sb is null then
    return public.fail_json('INVALID_BLOCKS', '토요일 시간 블록을 확인해 주세요. 시각은 HH:MM·20분 단위이고, 종료가 시작보다 빠르거나 블록이 겹칠 수 없습니다.');
  end if;

  v_od := public.pro_off_days_norm(coalesce(p_off_days, '[0,1]'::jsonb));
  if v_od is null then
    return public.fail_json('INVALID_OFF_DAYS', '휴무 요일은 월~일 중 해당하는 요일(0=일 … 6=토)만 보낼 수 있습니다.');
  end if;

  v_sort := coalesce(p_sort_order, 0);

  insert into public.pros(id, name, badge, active, sort_order, weekday_blocks, saturday_blocks, off_days)
  values (v_id, v_name, v_badge, coalesce(p_active, true), v_sort, v_wb, v_sb, v_od)
  on conflict (id) do update set
    name = excluded.name,
    badge = excluded.badge,
    active = excluded.active,
    sort_order = excluded.sort_order,
    weekday_blocks = excluded.weekday_blocks,
    saturday_blocks = excluded.saturday_blocks,
    off_days = excluded.off_days;

  return jsonb_build_object(
    'ok', true,
    'created', v_created,
    'message', case when v_created
      then '「' || v_name || '」 프로를 추가했습니다.'
      else '「' || v_name || '」 프로 정보를 저장했습니다.' end,
    'pro', jsonb_build_object(
      'id', v_id, 'name', v_name, 'badge', v_badge, 'active', coalesce(p_active, true),
      'sort_order', v_sort, 'weekday_blocks', v_wb, 'saturday_blocks', v_sb, 'off_days', v_od
    )
  );
end $$;

-- ── 관리자: 프로 삭제 (관리자 PIN 확인 · 프로 관리) ──────────────────────────
create or replace function public.admin_delete_pro(p_pin text, p_id text)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_id text; v_pro public.pros;
  v_rest int; v_bookings int; v_future int; v_cancels int; v_blocks int;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '비밀번호가 올바르지 않습니다.');
  end if;

  v_id := btrim(coalesce(p_id, ''));
  select * into v_pro from public.pros pr where pr.id = v_id;
  if v_pro.id is null then
    return public.fail_json('NOT_FOUND', '이미 삭제되었거나 없는 프로입니다. 새로고침 후 다시 시도해 주세요.');
  end if;

  select count(*) into v_rest from public.pros pr where pr.id <> v_id;
  if v_rest = 0 then
    return public.fail_json('LAST_PRO', '마지막 남은 프로는 삭제할 수 없습니다. 최소 한 명의 프로는 필요합니다.');
  end if;

  select count(*) into v_bookings from public.bookings b where b.pro_id = v_id and not public.is_admin_label(b.name);
  select count(*) into v_future from public.bookings b where b.pro_id = v_id and b.date >= public.kr_today() and not public.is_admin_label(b.name);
  select count(*) into v_cancels from public.cancellations c where c.pro_id = v_id;

  delete from public.blocked_slots bs where bs.pro_id = v_id;
  get diagnostics v_blocks = row_count;
  delete from public.pros pr where pr.id = v_id;

  return jsonb_build_object(
    'ok', true,
    'message', '「' || v_pro.name || '」 프로를 삭제했습니다.'
      || case when (v_bookings + v_cancels) > 0
           then ' (예약 기록 ' || v_bookings || '건·취소 기록 ' || v_cancels || '건은 통계에서 빠집니다)'
           else '' end,
    'deleted', jsonb_build_object(
      'id', v_id, 'name', v_pro.name, 'badge', v_pro.badge,
      'bookings', v_bookings, 'futureBookings', v_future, 'cancels', v_cancels, 'blocks', v_blocks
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

-- ── v10(2026-12-22): GDR 16타석 실시간 현황 (public.gdr_status) ──────────────
--  · 항상 1행(id=1)만 덮어쓰기. RLS 켜고 정책 없음 → RPC 로만 접근.
--  · update_gdr_status 는 PIN(admin_check_pin)이 맞아야 하고, 각 타석 항목에서
--    허용된 키(no·state·remain·end_time)만 정제해 저장합니다(회원명 등 다른 키는 폐기).
create table if not exists public.gdr_status (
  id int primary key check (id = 1),
  bays jsonb not null default '[]'::jsonb,
  updated_at timestamptz,
  updated_by text not null default ''
);
insert into public.gdr_status(id, bays, updated_at, updated_by) values (1, '[]'::jsonb, null, '')
  on conflict (id) do nothing;
alter table public.gdr_status enable row level security;
-- (정책 없음 → anon 직접 접근 불가. get_gdr_status·update_gdr_status RPC 로만)

create or replace function public.get_gdr_status()
returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'ok', true,
    'updated_at', (select updated_at from public.gdr_status where id = 1),
    'bays', coalesce((select bays from public.gdr_status where id = 1), '[]'::jsonb)
  );
$$;

create or replace function public.update_gdr_status(p_pin text, p_bays jsonb)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_clean jsonb;
  v_count int;
  v_now timestamptz := now();
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;
  if p_bays is null or jsonb_typeof(p_bays) <> 'array' then
    return public.fail_json('INVALID', '타석 목록 형식이 올바르지 않습니다.');
  end if;

  -- 허용 키(no·state·remain·end_time)만 뽑아 정제. 최대 64타석, 타석 번호 1~64만 유지.
  with raw as (
    select elem, ord
    from jsonb_array_elements(p_bays) with ordinality as t(elem, ord)
    where jsonb_typeof(elem) = 'object'
    order by ord
    limit 64
  ),
  cleaned as (
    select
      nullif(regexp_replace(coalesce(elem->>'no', ''), '[^0-9]', '', 'g'), '')::int as no,
      left(btrim(coalesce(elem->>'state', '')), 20) as state,
      left(btrim(coalesce(elem->>'remain', '')), 20) as remain,
      left(btrim(coalesce(elem->>'end_time', '')), 10) as end_time,
      ord
    from raw
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'no', no, 'state', state, 'remain', remain, 'end_time', end_time
    ) order by no, ord), '[]'::jsonb),
    count(*)::int
  into v_clean, v_count
  from cleaned
  where no is not null and no between 1 and 64;

  insert into public.gdr_status(id, bays, updated_at, updated_by)
  values (1, v_clean, v_now, 'relay')
  on conflict (id) do update
    set bays = excluded.bays, updated_at = excluded.updated_at, updated_by = excluded.updated_by;

  -- 기존 Realtime 공개 채널(lesson-sync)에 'gdr' 이벤트로 알림 — 실패해도 저장은 그대로.
  begin
    perform realtime.send(jsonb_build_object('updated_at', v_now, 'count', v_count), 'gdr', 'lesson-sync', false);
  exception when others then
    null;
  end;

  return jsonb_build_object('ok', true, 'updated_at', v_now, 'count', v_count);
end $$;

-- ── v11(2026-12-22): 회원 레슨권(레슨횟수 · 유효기간) RPC ─────────────────────
--  상태: active(이용중) · expired(만료됨) · exhausted(횟수소진) · upcoming(시작전)
create or replace function public.pass_status_of(p_start date, p_end date, p_remaining int, p_today date)
returns text language sql immutable as $$
  select case
    when p_start is null or p_end is null then 'expired'
    when p_today < p_start then 'upcoming'
    when p_today > p_end then 'expired'
    when coalesce(p_remaining, 0) <= 0 then 'exhausted'
    else 'active' end
$$;

create or replace function public.pass_to_json(p public.lesson_passes, p_today date)
returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'id', p.id,
    'name', p.name,
    'phone4', p.phone4,
    'start_date', to_char(p.start_date, 'YYYY-MM-DD'),
    'end_date', to_char(p.end_date, 'YYYY-MM-DD'),
    'total_count', p.total_count,
    'remaining_count', p.remaining_count,
    'memo', p.memo,
    'is_left_handed', p.is_left_handed,
    'status', public.pass_status_of(p.start_date, p.end_date, p.remaining_count, p_today),
    'in_range', (p_today >= p.start_date and p_today <= p.end_date),
    'created_at', p.created_at,
    'updated_at', p.updated_at
  )
$$;

-- 회원 1명의 레슨권 고르기 (v14) — 이름 + 회원번호가 모두 맞는 그 회원의 레슨권만 봅니다(다른 회원 정보 없음).
--   · 그 회원의 레슨권이 없으면 registered=false (유연형: 레슨권 없는 회원은 그대로 예약 가능).
--   · v14(2026-12-22): 시작전 레슨권도 미리 쓸 수 있습니다(땡겨 쓰기) — 막는 기준은 만료(p_date > end_date)와
--     잔여 부족(remaining_count < p_needed) 뿐입니다. start_date > p_date 여도 p_date <= end_date 이면 쓸 수 있습니다.
--   · 1순위 PASS: p_date <= end_date 이고 remaining_count >= p_needed 인 레슨권 중
--            end_date asc, start_date asc, id asc → 만료일이 가장 빨리 끝나는 것부터(FIFO).
--   · 쓸 수 있는 레슨권이 없으면 이유를 정확히 고릅니다:
--       PASS_INSUFFICIENT — p_date <= end_date 인 레슨권(시작전 포함)이 있지만 잔여가 부족(만료 임박 순으로 한 장)
--       PASS_EXPIRED      — 모든 레슨권이 p_date > end_date (만료) — 최근 만료일 순으로 한 장
--   · totalPasses: 이 회원의 전체 레슨권 장 수 · activeRemainingTotal: p_date 에 쓸 수 있는(p_date <= end_date) 레슨권들의 잔여 합계
create or replace function public.pick_member_pass(
  p_name text, p_last4 text, p_date date default null, p_needed int default 1
)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_name text := public.norm_name(p_name);
  v_last4 text := public.norm_last4(p_last4);
  v_date date := coalesce(p_date, public.kr_today());
  v_needed int := greatest(1, coalesce(p_needed, 1));
  v_total int := 0;
  v_active_remaining int := 0;
  v_row public.lesson_passes%rowtype;
  v_state text;
begin
  select count(*)::int,
         coalesce(sum(case when v_date <= lp.end_date then lp.remaining_count else 0 end), 0)::int
    into v_total, v_active_remaining
  from public.lesson_passes lp
  where lp.phone4 = v_last4
    and lower(public.name_key(lp.name)) = lower(public.name_key(v_name));

  if v_total = 0 then
    return jsonb_build_object('ok', true, 'registered', false, 'state', 'UNREGISTERED',
      'date', to_char(v_date, 'YYYY-MM-DD'), 'needed', v_needed,
      'totalPasses', 0, 'activeRemainingTotal', 0, 'passId', null, 'pass', null);
  end if;

  -- 1순위: 이 예약(필요 횟수)을 실제로 쓸 수 있는 레슨권 — 만료 임박 순(FIFO), 시작전 레슨권도 포함(땡겨 쓰기)
  select lp.* into v_row
  from public.lesson_passes lp
  where lp.phone4 = v_last4
    and lower(public.name_key(lp.name)) = lower(public.name_key(v_name))
    and v_date <= lp.end_date
    and lp.remaining_count >= v_needed
  order by lp.end_date asc, lp.start_date asc, lp.id asc
  limit 1;
  if found then
    v_state := 'PASS';
  else
    -- 2순위: 아직 만료되지 않았지만 잔여가 부족 — 만료 임박 순
    select lp.* into v_row
    from public.lesson_passes lp
    where lp.phone4 = v_last4
      and lower(public.name_key(lp.name)) = lower(public.name_key(v_name))
      and v_date <= lp.end_date
    order by lp.end_date asc, lp.start_date asc, lp.id asc
    limit 1;
    if found then
      v_state := 'PASS_INSUFFICIENT';
    else
      -- 3순위: 모든 레슨권이 만료됨 — 최근 만료일 순
      select lp.* into v_row
      from public.lesson_passes lp
      where lp.phone4 = v_last4
        and lower(public.name_key(lp.name)) = lower(public.name_key(v_name))
      order by lp.end_date desc, lp.start_date desc, lp.id desc
      limit 1;
      v_state := 'PASS_EXPIRED';
    end if;
  end if;

  return jsonb_build_object(
    'ok', true, 'registered', true,
    'state', v_state,
    'date', to_char(v_date, 'YYYY-MM-DD'),
    'needed', v_needed,
    'totalPasses', v_total,
    'activeRemainingTotal', v_active_remaining,
    'passId', v_row.id,
    'pass', public.pass_to_json(v_row, v_date)
  );
end $$;

-- 회원 1명의 레슨권 조회 — 이름 + 회원번호가 모두 맞는 그 회원 것만 돌려줍니다(다른 회원 정보 없음).
-- 레슨권이 없으면 registered=false (유연형: 레슨권 없는 회원은 그대로 예약 가능).
-- v13: p_needed(기본 1) 추가 — 2타임 예약이면 2를 넘겨 잔여가 2회 이상인 레슨권을 고릅니다.
--      반환: pick_member_pass 결과 그대로(ok·registered·state·date·needed·totalPasses·activeRemainingTotal·passId·pass).
--      인자가 늘어났으므로 이전 3인자 버전은 먼저 지웁니다(3인자 호출은 기본값으로 그대로 동작).
drop function if exists public.get_member_pass(text, text, date);
create or replace function public.get_member_pass(
  p_name text, p_last4 text, p_date date default null, p_needed int default 1
)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_name text := public.norm_name(p_name);
  v_last4 text := public.norm_last4(p_last4);
  v_date date := coalesce(p_date, public.kr_today());
begin
  if v_name = '' or v_last4 !~ '^\d{4}$' then
    return public.fail_json('INVALID_INPUT', '이름과 회원번호 4자리를 정확히 입력해 주세요.');
  end if;
  return public.pick_member_pass(v_name, v_last4, v_date, p_needed);
end $$;

-- 관리자: 레슨권 전체 목록 (PIN 확인)
create or replace function public.admin_list_passes(p_pin text)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_today date := public.kr_today();
  v_passes jsonb;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;
  select coalesce(jsonb_agg(public.pass_to_json(lp, v_today) order by lp.id desc), '[]'::jsonb)
    into v_passes
  from public.lesson_passes lp;
  return jsonb_build_object('ok', true, 'today', to_char(v_today, 'YYYY-MM-DD'), 'passes', v_passes);
end $$;

-- 관리자: 레슨권 등록(p_id null/0) · 수정(p_id > 0)
--  v11.1: p_link_existing(기본 false) — true 면 유효기간 안의 '아직 레슨권과 연결되지 않은(pass_id is null)'
--  기존 예약을 이 레슨권에 연결합니다(예약 묶음의 실제 타임 수만큼: 1타임=1회, 2타임=2회).
--  연결된 합계(v_linked_deducted)를 남은 횟수에서 빼고(0 미만 없음), linked_bookings(연결된 예약 행 수)와
--  linked_deducted(합계 횟수)를 돌려줍니다. 이미 pass_id 가 있는 예약은 제외해 두 번 차감되지 않으며,
--  연결된 예약은 나중에 회원 사전 취소·관리자 취소 때 자동으로 복구됩니다.
--  인자가 늘어났으므로 이전 9인자 버전은 먼저 지웁니다(기존 호출은 기본값으로 그대로 동작).
--  v13: 회원당 여러 장 허용 — 같은 이름·회원번호 4자리의 레슨권이 이미 있어도 새 레슨권을 추가 등록합니다
--       (기존 레슨권은 그대로 두고 새 행을 insert). 회원 단위 잠금 안에서 저장·연결합니다.
--  v15: p_is_left_handed(기본 false) — 좌타 여부를 레슨권에 저장합니다. 기존 10인자 호출은 기본값(false)으로 그대로 동작합니다.
--       인자가 늘어났으므로 이전 10인자 버전은 먼저 지웁니다.
drop function if exists public.admin_upsert_pass(text, bigint, text, text, date, date, integer, integer, text, boolean);
create or replace function public.admin_upsert_pass(
  p_pin text, p_id bigint, p_name text, p_phone4 text,
  p_start_date date, p_end_date date,
  p_total_count int, p_remaining_count int, p_memo text default '',
  p_link_existing boolean default false,
  p_is_left_handed boolean default false
)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_name text := public.norm_name(p_name);
  v_phone4 text := public.norm_last4(p_phone4);
  v_memo text := btrim(coalesce(p_memo, ''));
  v_left boolean := coalesce(p_is_left_handed, false);
  v_row public.lesson_passes%rowtype;
  v_today date := public.kr_today();
  v_remaining int := coalesce(p_remaining_count, p_total_count);
  v_link boolean := coalesce(p_link_existing, false);
  v_created boolean := false;
  v_linked_rows int := 0;
  v_linked_deducted int := 0;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;
  if v_name = '' then return public.fail_json('INVALID_NAME', '회원 이름을 입력해 주세요.'); end if;
  if char_length(v_name) > 20 then return public.fail_json('INVALID_NAME', '이름은 20자 이내로 입력해 주세요.'); end if;
  if v_phone4 !~ '^\d{4}$' then return public.fail_json('INVALID_PHONE', '회원번호는 숫자 4자리로 입력해 주세요.'); end if;
  if p_start_date is null or p_end_date is null then
    return public.fail_json('INVALID_DATE', '시작일과 만료일을 입력해 주세요.');
  end if;
  if p_end_date < p_start_date then
    return public.fail_json('INVALID_DATE', '만료일은 시작일보다 앞설 수 없습니다.');
  end if;
  if p_total_count is null or p_total_count < 0 then
    return public.fail_json('INVALID_COUNT', '총 횟수는 0 이상으로 입력해 주세요.');
  end if;
  if v_remaining < 0 or v_remaining > p_total_count then
    return public.fail_json('INVALID_COUNT', '남은 횟수는 0 ~ 총 횟수 사이로 입력해 주세요.');
  end if;
  if char_length(v_memo) > 200 then v_memo := left(v_memo, 200); end if;

  -- v13: 같은 회원의 레슨권이 여러 장일 수 있으므로 회원 단위 잠금 안에서 저장·연결합니다.
  perform pg_advisory_xact_lock(hashtext('pass_member|' || lower(public.name_key(v_name)) || '|' || v_phone4));

  if p_id is not null and p_id > 0 then
    update public.lesson_passes
       set name = v_name, phone4 = v_phone4,
           start_date = p_start_date, end_date = p_end_date,
           total_count = p_total_count, remaining_count = v_remaining,
           memo = v_memo, is_left_handed = v_left, updated_at = now()
     where id = p_id
     returning * into v_row;
    if not found then
      return public.fail_json('NOT_FOUND', '레슨권을 찾지 못했습니다. 새로고침 후 다시 시도해 주세요.');
    end if;
  else
    -- v13: 같은 회원의 기존 레슨권(만료·소진·이용중)은 건드리지 않고 새 레슨권을 한 장 더 추가합니다.
    insert into public.lesson_passes(name, phone4, start_date, end_date, total_count, remaining_count, memo, is_left_handed)
    values (v_name, v_phone4, p_start_date, p_end_date, p_total_count, v_remaining, v_memo, v_left)
    returning * into v_row;
    v_created := true;
  end if;

  -- v11.1: 유효기간 안의 기존 미연결 예약 자동 연결 (p_link_existing = true 일 때만)
  if v_link then
    with cand as (
      select b.id, b.pro_id, b.date, b.time,
             lag(b.time) over (partition by b.pro_id, b.date order by b.time) as prev_t
      from public.bookings b
      where b.last4 = v_phone4
        and lower(public.name_key(b.name)) = lower(public.name_key(v_name))
        and not public.is_admin_label(b.name)
        and b.pass_id is null
        and b.date between p_start_date and p_end_date
    ),
    grp as (
      select c.*,
        sum(case when c.prev_t is null or (c.time::time <> c.prev_t::time + interval '20 minutes') then 1 else 0 end)
          over (partition by c.pro_id, c.date order by c.time) as gid
      from cand c
    ),
    chain as (
      select g.id,
             row_number() over (partition by g.pro_id, g.date, g.gid order by g.time) as rn,
             count(*) over (partition by g.pro_id, g.date, g.gid)::int as dur
      from grp g
    ),
    upd as (
      update public.bookings b
         set pass_id = v_row.id,
             pass_deducted = case when ch.rn = 1 then ch.dur else 0 end
        from chain ch
       where b.id = ch.id and b.pass_id is null
      returning b.id, b.pass_deducted
    )
    select count(*)::int, coalesce(sum(upd.pass_deducted), 0)::int
      into v_linked_rows, v_linked_deducted
    from upd;

    if v_linked_deducted > 0 then
      update public.lesson_passes lp
         set remaining_count = greatest(0, lp.remaining_count - v_linked_deducted),
             updated_at = now()
       where lp.id = v_row.id
       returning * into v_row;
    end if;
  end if;

  return jsonb_build_object('ok', true,
    'message', v_name || ' 회원의 레슨권을 ' || case when v_created then '등록' else '수정' end || '했습니다.',
    'linked_bookings', v_linked_rows,
    'linked_deducted', v_linked_deducted,
    'pass', public.pass_to_json(v_row, v_today));
end $$;

-- 관리자: 레슨권 남은 횟수 빠른 +1 / -1 조정 (0 ~ 총 횟수 로 제한)
create or replace function public.admin_adjust_pass(p_pin text, p_id bigint, p_delta int)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_delta int := coalesce(p_delta, 0);
  v_row public.lesson_passes%rowtype;
  v_today date := public.kr_today();
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;
  if p_id is null or v_delta = 0 then
    return public.fail_json('INVALID_INPUT', '조정할 레슨권과 횟수를 확인해 주세요.');
  end if;
  if abs(v_delta) > 1000 then
    return public.fail_json('INVALID_INPUT', '한 번에 조정할 수 있는 횟수를 넘었습니다.');
  end if;
  update public.lesson_passes lp
     set remaining_count = greatest(0, least(lp.total_count, lp.remaining_count + v_delta)),
         updated_at = now()
   where lp.id = p_id
   returning * into v_row;
  if not found then
    return public.fail_json('NOT_FOUND', '레슨권을 찾지 못했습니다. 새로고침 후 다시 시도해 주세요.');
  end if;
  return jsonb_build_object('ok', true,
    'message', v_row.name || ' 회원 남은 횟수 ' || v_row.remaining_count || '회 (총 ' || v_row.total_count || '회)',
    'pass', public.pass_to_json(v_row, v_today));
end $$;

-- 관리자: 레슨권 삭제 (예약 행의 pass_id 는 on delete set null 로 남고, 기존 예약은 그대로)
create or replace function public.admin_delete_pass(p_pin text, p_id bigint)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_name text;
begin
  if not public.admin_check_pin(p_pin) then
    return public.fail_json('UNAUTHORIZED', '관리자 비밀번호가 올바르지 않습니다.');
  end if;
  if p_id is null then return public.fail_json('INVALID_INPUT', '삭제할 레슨권을 선택해 주세요.'); end if;
  delete from public.lesson_passes lp where lp.id = p_id returning lp.name into v_name;
  if not found then
    return public.fail_json('NOT_FOUND', '레슨권을 찾지 못했습니다. 새로고침 후 다시 시도해 주세요.');
  end if;
  return jsonb_build_object('ok', true, 'message', coalesce(v_name, '') || ' 회원의 레슨권을 삭제했습니다.');
end $$;

-- ── 권한: 아래 RPC 만 anon 에게 실행 허용 ────────────────────────────────────
revoke all on function public.allow_same_day() from public;
revoke all on function public.max_weeks_ahead() from public;
revoke all on function public.admin_set_max_weeks_ahead(text, integer) from public;
revoke all on function public.admin_set_allow_same_day(text, boolean) from public;
revoke all on function public.member_week(text) from public;
revoke all on function public.book_lesson(jsonb) from public;
revoke all on function public.cancel_lesson(jsonb) from public;
revoke all on function public.reschedule_lesson(text, text, text, text) from public;
revoke all on function public.get_my_bookings(jsonb) from public;
revoke all on function public.admin_get_data(text, text) from public;
revoke all on function public.admin_export_all(text) from public;
revoke all on function public.admin_book_lesson(text, jsonb, boolean) from public;
revoke all on function public.admin_cancel_lesson(text, jsonb) from public;
revoke all on function public.admin_add_block(text, jsonb) from public;
revoke all on function public.admin_remove_block(text, jsonb) from public;
revoke all on function public.admin_add_closure(text, jsonb) from public;
revoke all on function public.admin_delete_closure(text, bigint) from public;
revoke all on function public.admin_delete_cancellation(text, bigint) from public;
revoke all on function public.admin_save_pro(text, text, text, text, boolean, int, jsonb, jsonb, jsonb) from public;
revoke all on function public.admin_delete_pro(text, text) from public;
revoke all on function public.admin_reschedule_lesson(text, text, date, text, text) from public;
revoke all on function public.lesson_sync_feed(text, date) from public;
revoke all on function public.lesson_rev() from public;
revoke all on function public.get_gdr_status() from public;
revoke all on function public.update_gdr_status(text, jsonb) from public;
revoke all on function public.get_member_pass(text, text, date, integer) from public;
revoke all on function public.pick_member_pass(text, text, date, integer) from public;
revoke all on function public.admin_list_passes(text) from public;
revoke all on function public.admin_upsert_pass(text, bigint, text, text, date, date, integer, integer, text, boolean, boolean) from public;
revoke all on function public.admin_adjust_pass(text, bigint, integer) from public;
revoke all on function public.admin_delete_pass(text, bigint) from public;

grant execute on function public.admin_set_allow_same_day(text, boolean) to anon, authenticated;
grant execute on function public.admin_set_max_weeks_ahead(text, integer) to anon, authenticated;
grant execute on function public.member_week(text) to anon, authenticated;
grant execute on function public.book_lesson(jsonb) to anon, authenticated;
grant execute on function public.cancel_lesson(jsonb) to anon, authenticated;
grant execute on function public.reschedule_lesson(text, text, text, text) to anon, authenticated, service_role;
grant execute on function public.get_my_bookings(jsonb) to anon, authenticated;
grant execute on function public.admin_get_data(text, text) to anon, authenticated;
grant execute on function public.admin_export_all(text) to anon, authenticated;
grant execute on function public.admin_book_lesson(text, jsonb, boolean) to anon, authenticated;
grant execute on function public.admin_cancel_lesson(text, jsonb) to anon, authenticated;
grant execute on function public.admin_add_block(text, jsonb) to anon, authenticated;
grant execute on function public.admin_remove_block(text, jsonb) to anon, authenticated;
grant execute on function public.admin_add_closure(text, jsonb) to anon, authenticated;
grant execute on function public.admin_delete_closure(text, bigint) to anon, authenticated;
grant execute on function public.admin_delete_cancellation(text, bigint) to anon, authenticated;
grant execute on function public.admin_save_pro(text, text, text, text, boolean, int, jsonb, jsonb, jsonb) to anon, authenticated;
grant execute on function public.admin_delete_pro(text, text) to anon, authenticated;
grant execute on function public.admin_reschedule_lesson(text, text, date, text, text) to anon, authenticated;
grant execute on function public.lesson_sync_feed(text, date) to anon, authenticated;
grant execute on function public.lesson_rev() to anon, authenticated;
grant execute on function public.get_gdr_status() to anon, authenticated;
grant execute on function public.update_gdr_status(text, jsonb) to anon, authenticated;
grant execute on function public.get_member_pass(text, text, date, integer) to anon, authenticated;
grant execute on function public.admin_list_passes(text) to anon, authenticated;
grant execute on function public.admin_upsert_pass(text, bigint, text, text, date, date, integer, integer, text, boolean, boolean) to anon, authenticated;
grant execute on function public.admin_adjust_pass(text, bigint, integer) to anon, authenticated;
grant execute on function public.admin_delete_pass(text, bigint) to anon, authenticated;
