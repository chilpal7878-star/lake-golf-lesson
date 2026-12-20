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
| `admin.html` | 관리자 화면 — 같은 주소에 `?mode=admin`, PIN `1004` · 상단 `📥 엑셀 백업`(전체 예약·취소·차단 CSV 내려받기) |
| `app-core.js` | 공용 코어 — 시간표·예약 규칙 계산(기존 `Code.gs` 이식) + Supabase RPC 연결 |
| `supabase/schema.sql` | 테이블 5개 · RPC 12개 · 권한 설정 (SQL Editor에 한 번에 붙여넣기) |

## 구조

- **테이블** (모두 RLS 켜고 정책 없음 → 앱에서 직접 읽기/쓰기 불가, RPC로만 접근)
  - `bookings` — 예약내역 (1칸=1줄, `(pro_id, date, time)` 유니크)
  - `cancellations` — 취소기록 (`same_day` = 당일취소)
  - `blocked_slots` — 예약불가 / 일·월 임시 오픈 (`pro_id` null = 전체)
  - `holidays` — 음력·대체·임시 공휴일 (양력 8개는 함수에 내장)
  - `admin_config` — 관리자 PIN·연동 키 (비공개, `admin_check_pin`·`lesson_sync_feed`로만 확인)
- **RPC** (security definer, anon 실행 허용은 아래 12개만)
  - 회원: `member_week`, `book_lesson`, `cancel_lesson`, `get_my_bookings`
  - 관리자(PIN 확인): `admin_get_data`, `admin_export_all`, `admin_book_lesson`, `admin_cancel_lesson`, `admin_add_block`, `admin_remove_block`, `admin_delete_cancellation`
  - 회원관리 연동(연동 키 확인): `lesson_sync_feed` — 예약(1~2타임)·당일취소 목록을 돌려줍니다. `admin_config.sync_key` 값은 공개 저장소에 적지 않고 DB에만 넣습니다.
- **취소기록 삭제**: 관리자 `취소기록` 탭 각 카드의 `삭제` → 관리자 비밀번호(4자리) 확인 후 `admin_delete_cancellation`이 취소 기록을 지웁니다. 당일취소를 지우면 회원관리 앱의 자동 차감도 다음 동기화에 복구됩니다.
- **엑셀 백업**: 관리자 화면 상단 `📥 엑셀 백업` → `골프레슨_백업_YYYY-MM-DD.csv` (UTF-8 BOM, 엑셀에서 한글 안 깨짐). `admin_export_all`이 `bookings`·`cancellations`·`blocked_slots` **전체**를 돌려줍니다.
- **접속 정보**: `app-core.js` 맨 위 `SUPABASE_URL` · `SUPABASE_ANON_KEY` (공개용 anon 키 — 비밀 아님)
  - `service_role` 키는 어디에도 넣지 않습니다.

## 규칙 (기존과 동일)

- 최서인(오전)·이원(오후) 시간표 20분 단위, 토·공휴일은 토요일 시간표, 일·월 정기휴무(관리자 임시 오픈 가능)
- 하루 1회, 붙여서 최대 2타임(40분), 떨어뜨린 2회 불가, 휴게 경계 넘는 2타임 불가
- 당일 취소는 예약 타임 수(1타임 1회 · 2타임 2회)만큼 차감(취소기록 `당일`), 사전 취소는 횟수 집계 제외
- 관리자 `∑ 레슨횟수` = 레슨 + 당일취소(20분 1회), 프로 탭 필터

## 코드 고치기

1. `app-core.js`의 시간표(`PRO_SCHEDULES`)·공휴일(`HOLIDAYS`)을 고치고,
2. 관리자 PIN은 SQL Editor에서 `update public.admin_config set value='XXXX' where key='admin_pin';`
3. 정적 호스팅(또는 Supabase Storage)에 세 파일을 다시 올립니다.
