# ⛳ 골프 레슨 예약 — Supabase 버전

구글 시트 + Apps Script로 만들었던 **레슨 예약 앱(최서인·이원 프로)** 을 Supabase(무료 DB)로 옮긴 버전입니다.
화면·규칙·관리자 기능은 기존 앱(`../lesson-booking/`)과 100% 같게 유지했습니다.

## 라이브 주소 (GitHub Pages)

- **회원 예약**: https://chilpal7878-star.github.io/lake-golf-lesson/
- **관리자** (PIN `1004`): https://chilpal7878-star.github.io/lake-golf-lesson/?mode=admin
  (`index.html`이 `admin.html?mode=admin`으로 넘겨줍니다)
- **QR 코드**: `회원예약-QR-supabase.png` (회원 주소)
- **Supabase 프로젝트**: `ycwupnkpbkvjnzvpdnex` (ap-northeast-2 서울) · `https://ycwupnkpbkvjnzvpdnex.supabase.co`
- 호스팅: 이 레포 `main` 브랜치 → GitHub Pages (`.nojekyll`, 정적 서빙)

## 파일

| 파일 | 설명 |
|---|---|
| `index.html` | 회원용 예약 화면 (모바일 최적화) |
| `admin.html` | 관리자 화면 — 같은 주소에 `?mode=admin`, PIN `1004` · 하단 탭 `시간표 관리`·`예약불가 관리`·`휴장일`·`레슨횟수`·`취소기록`·`프로 관리` · 상단 `📥 엑셀 백업`(전체 예약·취소·차단·휴장일 CSV 내려받기) |
| `app-core.js` | 공용 코어 — 시간표·예약 규칙 계산(기존 `Code.gs` 이식) + Supabase RPC 연결 |
| `supabase/schema.sql` | 테이블 9개 · RPC 22개 · 권한 설정 (SQL Editor에 한 번에 붙여넣기) |

## 구조

- **테이블** (모두 RLS 켜고 정책 없음 → 앱에서 직접 읽기/쓰기 불가, RPC로만 접근)
  - `bookings` — 예약내역 (1칸=1줄, `(pro_id, date, time)` 유니크)
  - `cancellations` — 취소기록 (`same_day` = 당일취소)
  - `blocked_slots` — 예약불가 / 정기휴무 임시 오픈 (`pro_id` null = 전체)
  - `closures` — 휴장일 (`repeat_type` `once` | `monthly`, `date`, `day_of_month` 1~31, `reason`). 모든 프로 공통 — 그 날 전체가 막힙니다.
  - `holidays` — 음력·대체·임시 공휴일 (양력 8개는 함수에 내장)
  - `admin_config` — 관리자 PIN·연동 키 (비공개, `admin_check_pin`·`lesson_sync_feed`로만 확인)
  - `pros` — 프로 목록과 기본 시간표(`weekday_blocks`·`saturday_blocks` jsonb, `off_days` 휴무 요일 jsonb, `active`·`sort_order`). 회원·관리자 화면의 프로 탭·시간표·통계·차단이 모두 여기서 동적으로 읽습니다.
  - `sync_state` — 자동 새로고침용 변경 번호(`rev`). `bookings`·`cancellations`·`blocked_slots`·`closures`·`pros`·`holidays` 가 바뀔 때마다 트리거(`bump_sync_rev`)가 `rev` 를 1 올리고, Realtime 공개 채널 `lesson-sync` 로 `{rev}` 브로드캐스트를 보냅니다(실패해도 저장은 그대로).
  - `gdr_status` (2026-12-22 v10) — GDR 16타석 실시간 현황. `id=1` 1행만 덮어쓰기(`bays` jsonb, `updated_at`, `updated_by`). 항목은 `{no, state, remain, end_time}` 4개 값뿐. 매장 PC 크롬 확장(`gdr-relay-extension/`)이 GM 플러스 [타석 현황] 표에서 타석 번호·상태·남은시간·예상종료시간만 읽어 `update_gdr_status`(PIN 필수)로 올리고, 회원 화면의 `타석 현황` 모달이 `get_gdr_status`로 읽어 보여 줍니다. `gdr_status` 변경은 `sync_state.rev`를 올리지 않고 Realtime `lesson-sync` 채널의 `gdr` 이벤트만 보냅니다.
- **RPC** (security definer, anon 실행 허용은 아래 21개만)
  - 회원: `member_week`, `book_lesson`, `cancel_lesson`, `get_my_bookings` (`reschedule_lesson`은 비활성화 — 호출하면 `DISABLED`만 반환), `lesson_rev` (변경 번호), `get_gdr_status` (GDR 타석 현황)
  - 매장 PC 확장(PIN 확인): `update_gdr_status(p_pin, p_bays)` — PIN 확인 후 허용 키(`no`, `state`, `remain`, `end_time`)만 정제·저장(다른 키는 폐기), 최대 64타석
  - 관리자(PIN 확인): `admin_get_data`, `admin_export_all`, `admin_book_lesson`, `admin_cancel_lesson`, `admin_reschedule_lesson`, `admin_add_block`, `admin_remove_block`, `admin_add_closure`, `admin_delete_closure`, `admin_delete_cancellation`, `admin_save_pro`, `admin_delete_pro`, `admin_set_allow_same_day` (v16 당일 예약 허용/차단 토글)
  - 회원관리 연동(연동 키 확인): `lesson_sync_feed` — 예약(1~2타임)·당일취소 목록을 돌려줍니다. `admin_config.sync_key` 값은 공개 저장소에 적지 않고 DB에만 넣습니다.
- **시간 변경** (2026-12-21): **회원 셀프 시간 변경은 비활성화**했습니다 — 회원 `내 예약`은 조회·취소만 되고 `시간 변경` 버튼·패널은 없습니다. 모달 위쪽 안내 박스와 각 예약 카드의 `예약 취소` 버튼 왼쪽에 `당일 시간 변경은 매장으로 전화해 주세요.`가 붉은 글씨(`#DC2626`)로 보입니다. 남아 있는 호출도 `reschedule_lesson`이 `{ok:false, code:'DISABLED', message:'시간 변경은 담당 프로에게 직접 문의해 주세요.'}`를 반환합니다.
- **관리자 수동 시간 변경**: 관리자 시간표에서 예약된 칸을 누르면 나오는 시트의 `시간 변경` 버튼으로 **같은 날짜 · 같은 프로 안의 빈 시간**으로 옮깁니다(다른 날짜·다른 프로 변경 불가). RPC `admin_reschedule_lesson(p_pin, p_pro, p_date, p_time, p_new_time)` — PIN 확인 후 1~2칸 예약 묶음을 통째로 옮기며, 옮길 칸이 그 프로 시간표에 있고 예약불가·다른 예약과 겹치지 않아야 합니다(자기 묶음과 겹치는 한 칸 앞/뒤 이동은 허용). `bookings.time`만 바꾸고 **취소기록은 만들지 않습니다(당일 취소 차감 없음)**.
- **프로 관리**: 관리자 `프로 관리` 탭 — 프로 추가·수정(이름, 배지, **휴무 요일 체크박스(월~일)**, 평일/토요일 시간 블록(시간대 라벨은 오전/오후/저녁/종일 드롭다운), 정렬, 활성)·숨김/다시 보이기·삭제. 삭제는 관리자 비밀번호(4자리)를 먼저 확인하고, 틀리면 삭제하지 않습니다. 숨김은 회원 화면 탭에서만 빠지고 예약·취소 기록과 통계는 남습니다.
- **휴장일** (`public.closures`, 2026-12-22 v8): 관리자 하단 탭 `예약불가 관리` 옆의 **`휴장일`** 탭(`#tabClosures`)에서 날짜를 고르고 **한번만** | **매달 반복**, 사유(선택)를 적어 추가합니다. 등록된 휴장일은 목록 카드로 보이고 `삭제`로 지웁니다.
  - `once`: 그 날짜 하루만. `monthly`: 선택한 날짜의 일(1~31)을 `day_of_month` 로 저장해 매달 그 일마다. **그 달에 없는 날(예: 2월 31일)은 말일로 옮기지 않고 건너뜁니다.**
  - 휴장일은 모든 프로 공통 — 그 날 모든 프로의 모든 칸이 회원 화면에서 `휴장일`(사유가 있으면 `휴장일 · 사유`)로 보이고 예약할 수 없습니다. **이미 잡힌 예약은 숨기지 않고 그대로 유지**됩니다.
  - `book_lesson`·`admin_book_lesson`·`admin_reschedule_lesson` 은 휴장일 날짜를 `HOLIDAY` 로 거절합니다. 같은 once 날짜·같은 monthly 일은 `DUPLICATE`.
  - `member_week`·`admin_get_data`·`admin_export_all` 응답에 `closures` 배열이 함께 내려옵니다. `closures` 변경도 `sync_state.rev` 를 올려 열려 있는 화면이 자동으로 새로고침됩니다.
- **프로별 휴무 요일** (`public.pros.off_days`, 정수 배열 `0=일 … 6=토`): 새 프로 기본값은 `[0,1]`(일·월 휴무, 기존 최서인·이원과 동일). 체크한 요일은 그 프로만 정기휴무(`CLOSED_DAY`)가 되고, 프로마다 다르게 지정할 수 있습니다(예: 수요일 휴무 · 월·일 오픈). 모두 해제하면 연중무휴(`[]`). 일요일이 휴무가 아니면 토요일 시간 블록으로 운영하고, 관리자의 `[이 시간 열기]` 임시 오픈은 지금처럼 정기휴무 요일에도 예약할 수 있습니다.
- **취소기록 삭제**: 관리자 `취소기록` 탭 각 카드의 `삭제` → 관리자 비밀번호(4자리) 확인 후 `admin_delete_cancellation`이 취소 기록을 지웁니다. 당일취소를 지우면 회원관리 앱의 자동 차감도 다음 동기화에 복구됩니다.
- **엑셀 백업**: 관리자 화면 상단 `📥 엑셀 백업` → `골프레슨_백업_YYYY-MM-DD.csv` (UTF-8 BOM, 엑셀에서 한글 안 깨짐). `admin_export_all`이 `bookings`·`cancellations`·`blocked_slots` **전체**를 돌려줍니다.
- **접속 정보**: `app-core.js` 맨 위 `SUPABASE_URL` · `SUPABASE_ANON_KEY` (공개용 anon 키 — 비밀 아님)
  - `service_role` 키는 어디에도 넣지 않습니다.

## 자동 새로고침 (실시간, 2026-12-21)

회원 화면(`index.html`)과 관리자 화면(`admin.html`)을 열어 둔 채로, 다른 기기·관리자 화면에서 **예약·취소·시간 변경·예약불가/임시 오픈·프로 변경**을 하면 열려 있는 화면이 **저절로 조용히 갱신**됩니다.

- **방식**: `app-core.js`의 `LessonCore.Live`
  1. Supabase Realtime 공개 채널 `lesson-sync` 브로드캐스트(개인정보 없음, `{rev}` 만) → 보통 0.5초 안에 반영
  2. 브로드캐스트 연결이 안 되면 `lesson_rev()` 를 3초마다 확인(화면이 보일 때만), 연결되면 15초 간격으로만 확인
  3. 탭이 숨겨지면 확인을 멈추고, 다시 보이거나 창에 포커스가 오면 즉시 확인
- **화면을 방해하지 않음**: 전체 새로고침·로딩 스피너 없음. 배경 시간표 데이터만 바꾸고 다시 그림. 열려 있는 예약/내 예약/관리자 시트와 입력 중인 글자·포커스는 그대로 유지. `내 예약` 결과와 관리자 목록은 안에 보이는 내용만 조용히 바뀜.
- `member_week`·`admin_get_data` 응답에 들어 있는 `rev`(데이터와 같은 스냅샷)를 화면이 들고 있다가 `lesson_rev()`·브로드캐스트의 `rev` 와 다를 때만 다시 불러옵니다.
- 변경 트리거: `public.bookings`, `public.cancellations`, `public.blocked_slots`, `public.pros`, `public.holidays` 의 INSERT/UPDATE/DELETE (문장 단위).

## 규칙 (기존과 동일)

- 프로별 시간표 20분 단위, 토·일·공휴일은 토요일 시간표, **휴무 요일은 프로마다 다릅니다(기본 일·월, 관리자 임시 오픈 가능)**
- 하루 1회, 붙여서 최대 2타임(40분), 떨어뜨린 2회 불가, 휴게 경계 넘는 2타임 불가
- 당일 취소는 예약 타임 수(1타임 1회 · 2타임 2회)만큼 차감(취소기록 `당일`), 사전 취소는 횟수 집계 제외
- 시간 변경은 관리자만 수동으로: 같은 날짜·같은 프로 안의 빈 시간으로만 가능(취소가 아니므로 차감 없음, 이미 시작한 수업은 변경 불가). 회원 셀프 변경 없음 — 당일 시간 변경은 매장으로 전화
- 관리자 `∑ 레슨횟수` = 레슨 + 당일취소(20분 1회), 프로 탭 필터
- **좌타(v15, 2026-12-24)**: `public.lesson_passes.is_left_handed boolean not null default false` — 관리자 `레슨권 등록·수정` 시트의 빨간 **`좌타`** 버튼을 켜고 저장하면 그 회원(이름 정규화 + 회원번호 4자리)의 레슨권 중 `is_left_handed = true` 가 하나라도 있는 동안 **회원·관리자 시간표 이름 옆**, `내 예약`, 레슨권 목록, 예약 상세, 취소기록에 빨간 **`좌타`** 배지가 표시됩니다. 유일한 좌타 레슨권을 OFF 로 끄면 즉시 배지가 사라집니다. `admin_upsert_pass` 에 `p_is_left_handed boolean default false` 추가(기존 10인자 호출 호환), `member_week`·`get_my_bookings`·`admin_get_data`·`admin_export_all`·`pass_to_json` 응답에 `is_left_handed` 포함.
- **당일 예약 허용/차단(v16, 2026-12-30)**: `public.admin_config(key='allow_same_day', value 'true'|'false')` — **기본 `'false'` = 차단**. 관리자 화면 `🔔 당일 알람` 바로 옆 **`🚫 당일 예약 차단 중` / `✅ 당일 예약 허용 중`** 토글(붉은 계열 = 차단, 초록 계열 = 허용)을 누르면 `admin_set_allow_same_day(p_pin, p_allow)`(PIN 확인)가 바로 저장하고, 값이 바뀌면 트리거가 `sync_state.rev` 를 올려 `lesson-sync` 로 브로드캐스트합니다(회원·다른 관리자 탭 ~1초 안에 갱신). 저장 실패 시 낙관적 표시를 되돌리고 오류 토스트.
  - 회원 화면(`index.html`)은 서버가 `allow_same_day=true` 를 확인해 줄 때까지 **차단(false)** 으로 봅니다(fail-safe). KST(`Asia/Seoul`) 기준 오늘 날짜가 차단 중이면 기본 선택 날짜를 내일(가장 빠른 미래 날)으로 두고, 오늘 날짜 탭·`오늘` 버튼·오늘 칸 누르기·오늘 날짜 예약 제출(클라이언트 가드 + `book_lesson` 서버 가드 `SAME_DAY_BLOCKED`)은 **`당일 예약 안내`** 팝업(**`당일 예약은 매장으로 문의해 주세요.`**, `확인` 버튼 하나·전화번호/tel 링크 없음)으로 안내합니다. 초기 로드에서는 팝업이 자동으로 뜨지 않습니다. 허용 중이면 오늘 날짜도 전처럼 바로 예약됩니다.
  - **관리자 대리 예약(`admin_book_lesson`)은 차단 중에도 오늘 날짜를 그대로 저장**합니다. `member_week`·`admin_get_data` 응답에 `allow_same_day` 포함. 기존 예약·당일 취소(이미 잡힌 오늘 수업 취소) 규칙은 그대로입니다.
- **예약 오픈 주기(v17, 2026-12-31)**: `public.admin_config(key='max_weeks_ahead', value '1'·'2'·'3'·'4'·'5'·'6'·'7'·'8'·'12')` — **기본 `'8'`**. 관리자 화면 공통 헤더에서 `🚫 당일 예약 차단 중 · 🔔 당일 알람 켜짐 · 테스트` 줄 **바로 아래 별도 줄 오른쪽 끝**의 슬림 드롭다운 **`📅 오픈 8주 ▾`**(9개 옵션, 어느 탭에서도 같은 자리)을 바꾸면 `confirm`("예약 오픈 기간을 {N}주로 바꿀까요? (기존 먼 날짜 예약은 유지됩니다.)") → 확인 시 `admin_set_max_weeks_ahead(p_pin, p_weeks)`(PIN 확인)가 저장하고 토스트 + 즉시 반영, 취소 시 DB 쓰기 없이 원래 값으로 복귀. 값이 바뀌면 트리거가 `sync_state.rev` 를 올려 `lesson-sync` 로 브로드캐스트합니다.
  - 회원 화면은 `max_weeks_ahead` 를 이번 주 + N주까지의 주 이동·조회 상한으로 쓰고(서버 `resolve_week_start` 도 같은 값으로 제한), `book_lesson` 은 오픈 기간 밖 날짜를 `WEEK_LIMIT` 로 거절합니다. `member_week`·`admin_get_data` 응답에 `max_weeks_ahead` 포함.
  - **기간을 줄여도 이미 들어온 먼 날짜 예약은 삭제·변경하지 않고 그대로 보존**합니다. 관리자 화면은 그 예약을 볼 수 있도록 오픈 기간과 별개로 항상 최대 12주까지 이동할 수 있고, 관리자 대리 예약(`admin_book_lesson`)은 오픈 기간 제한을 받지 않습니다.

## 코드 고치기

1. 프로 시간표는 관리자 화면 `프로 관리` 탭(DB `public.pros`)에서 바꿉니다. (새로고침·재배포 없이 바로 반영)
   `app-core.js`의 `PRO_SCHEDULES`는 응답에 `pros`가 없을 때 쓰는 기본값입니다.
2. 공휴일은 `HOLIDAYS`·`public.holidays`,
3. 관리자 PIN은 SQL Editor에서 `update public.admin_config set value='XXXX' where key='admin_pin';`
4. 정적 호스팅(또는 Supabase Storage)에 세 파일을 다시 올립니다.
