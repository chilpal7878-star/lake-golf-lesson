/* ============================================================================
 *  ⛳ 골프 레슨 예약 — Supabase 버전 공용 코어 (회원 화면 · 관리자 화면 공용)
 * ----------------------------------------------------------------------------
 *  · 시간표·예약 규칙(Code.gs)을 브라우저에서 그대로 계산하고,
 *    저장·조회만 Supabase RPC 로 합니다.
 *  · 여기에는 관리자 비밀번호(PIN)가 없습니다. PIN 확인은 DB(admin_check_pin)에서 합니다.
 * ========================================================================== */
(function (global) {
  'use strict';

  /* ── Supabase 접속 정보 (공개용 anon 키 — 쓰기/읽기는 RPC·RLS 로 보호) ───── */
  var SUPABASE_URL = global.SUPABASE_URL || 'https://ycwupnkpbkvjnzvpdnex.supabase.co';
  var SUPABASE_ANON_KEY = global.SUPABASE_ANON_KEY || 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Inljd3VwbmtwYmt2am56dnBkbmV4Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTc3MTA0ODUsImV4cCI6MjExMzI4NjQ4NX0.2E7nIRBN8_oU3arUSKVMTXL8wy1Vy46dKeKysp27C64';
  var DB_EDITOR_URL = global.DB_EDITOR_URL || 'https://supabase.com/dashboard/project/ycwupnkpbkvjnzvpdnex/editor';

  /* ── 설정 (Code.gs [1] 기본 설정과 동일) ─────────────────────────────────── */
  var SETTINGS = {
    TIMEZONE: 'Asia/Seoul',
    NAME_DISPLAY: 'mask',
    BOOKING_LEAD_MINUTES: 0,
    MAX_WEEKS_AHEAD: 8        /* v17: 예약 오픈 주기 — DB admin_config.max_weeks_ahead 로 덮어씁니다(없거나 그 밖이면 기본 8) */
  };
  /* v17: 예약 오픈 주기 드롭다운 값(정확히 9개) — 기본 8주.
     회원은 이번 주 + MAX_WEEKS_AHEAD 주까지만 이동·예약하고,
     관리자는 오픈 기간을 줄여도 이미 들어온 먼 날짜 예약을 확인할 수 있도록 항상 최대 12주까지 이동합니다. */
  var OPEN_WEEK_OPTIONS = [1, 2, 3, 4, 5, 6, 7, 8, 12];
  var DEFAULT_MAX_WEEKS = 8;
  var ADMIN_NAV_MAX_WEEKS = 12;
  function normalizeMaxWeeks_(v) {
    if (v === null || v === undefined || v === '') return DEFAULT_MAX_WEEKS;
    var n = Number(v);
    if (isNaN(n) || Math.floor(n) !== n) return DEFAULT_MAX_WEEKS;
    for (var i = 0; i < OPEN_WEEK_OPTIONS.length; i++) if (OPEN_WEEK_OPTIONS[i] === n) return n;
    return DEFAULT_MAX_WEEKS;
  }
  var MAX_DAILY_BOOKINGS = 1;
  var MAX_BOOKING_SLOTS = 2;
  var SLOT_MINUTES = 20;
  var STATUS_BOOKED = '예약';
  var POLICY_NOTICE = '당일 취소는 1회 차감됩니다.';

  var ADMIN_LABELS = ['마감', '휴무', '예약불가'];
  var BLOCK_LABEL = '예약불가';
  var CLOSURE_LABEL = '휴장일';
  var DOW_LABEL = ['일', '월', '화', '수', '목', '금', '토'];
  var DEFAULT_OFF_DAYS = [0, 1];   /* 프로에 휴무 요일 정보가 없을 때 기본값: 일·월 휴무 */
  var REGULAR_CLOSED_LABEL = '정기휴무';
  var OPEN_REASON_RE = /^(임시오픈|오픈|해제|허용|열기)/;

  function dailyRuleText_() {
    if (MAX_DAILY_BOOKINGS <= 1) {
      return '하루 1회(붙여서 최대 ' + MAX_BOOKING_SLOTS + '타임·'
        + (MAX_BOOKING_SLOTS * SLOT_MINUTES) + '분)만 예약 가능';
    }
    var slots = MAX_DAILY_BOOKINGS * MAX_BOOKING_SLOTS;
    return '하루 최대 ' + slots + '타임(' + (slots * SLOT_MINUTES) + '분)까지 예약 가능';
  }

  /* 공휴일 — 매년 반복되는 양력 8개 + 연도별 목록 (DB holidays 테이블과 같은 내용) */
  var HOLIDAYS = {
    '2026-12-25': '성탄절',
    '2027-01-01': '신정',
    '2027-02-06': '설날 연휴',
    '2027-02-07': '설날',
    '2027-02-08': '설날 연휴',
    '2027-02-09': '설날 대체공휴일',
    '2027-03-01': '삼일절',
    '2027-05-01': '노동절',
    '2027-05-03': '노동절 대체공휴일',
    '2027-05-05': '어린이날',
    '2027-05-13': '부처님오신날',
    '2027-06-06': '현충일',
    '2027-07-17': '제헌절',
    '2027-07-19': '제헌절 대체공휴일',
    '2027-08-15': '광복절',
    '2027-08-16': '광복절 대체공휴일',
    '2027-09-14': '추석 연휴',
    '2027-09-15': '추석',
    '2027-09-16': '추석 연휴',
    '2027-10-03': '개천절',
    '2027-10-04': '개천절 대체공휴일',
    '2027-10-09': '한글날',
    '2027-10-11': '한글날 대체공휴일',
    '2027-12-25': '성탄절',
    '2027-12-27': '성탄절 대체공휴일'
  };
  var FIXED_ANNUAL_HOLIDAYS = {
    '01-01': '신정',
    '03-01': '삼일절',
    '05-05': '어린이날',
    '06-06': '현충일',
    '08-15': '광복절',
    '10-03': '개천절',
    '10-09': '한글날',
    '12-25': '성탄절'
  };

  /* 프로별 시간표 (Code.gs [3] 와 동일) */
  var PRO_SCHEDULES = {
    choi: {
      id: 'choi', name: '최서인', period: '오전',
      offDays: [0, 1],
      weekday: [
        { label: '오전', from: '07:00', to: '10:40' },
        { label: '오후', from: '12:00', to: '14:40' },
        { label: '저녁', from: '18:00', to: '21:40' }
      ],
      saturday: [
        { label: '오전', from: '09:00', to: '11:40' },
        { label: '오후', from: '13:00', to: '16:40' }
      ],
      holiday: 'saturday'
    },
    won: {
      id: 'won', name: '이원', period: '오후',
      offDays: [0, 1],
      weekday: [
        { label: '오후', from: '15:00', to: '22:40' }
      ],
      saturday: [
        { label: '오후', from: '12:00', to: '18:40' }
      ],
      holiday: 'saturday'
    }
  };
  var PRO_ORDER = ['choi', 'won'];

  /* 프로 목록은 DB(public.pros)에서 내려오는 raw.pros 를 씁니다.
     응답에 pros 가 없을 때(오프라인·목)만 위 기본 PRO_SCHEDULES 로 대신합니다. */
  var prosRegistry_ = {};
  var prosOrder_ = [];

  function normalizeProBlocks_(arr) {
    var out = [];
    for (var i = 0; i < (arr || []).length; i++) {
      var b = arr[i] || {};
      var from = normTime_(b.from_t != null ? b.from_t : b.from);
      var to = normTime_(b.to_t != null ? b.to_t : b.to);
      if (!from || !to || to < from) continue;
      out.push({ label: String(b.label == null ? '' : b.label).trim(), from: from, to: to });
    }
    return out;
  }

  /* 휴무 요일(0=일 … 6=토 정수 배열) 정리. 값이 없으면 기본 [0,1](일·월),
     빈 배열 [] 은 '휴무 없음(연중무휴)' 로 그대로 둡니다. */
  function normalizeOffDays_(v) {
    if (!v || typeof v !== 'object' || typeof v.length !== 'number') return DEFAULT_OFF_DAYS.slice();
    var out = [];
    for (var i = 0; i < v.length; i++) {
      var n = Number(v[i]);
      if (isNaN(n) || Math.floor(n) !== n || n < 0 || n > 6) continue;
      if (out.indexOf(n) < 0) out.push(n);
    }
    out.sort(function (a, b) { return a - b; });
    return out;
  }

  function applyPros_(rawPros) {
    var reg = {}, order = [];
    if (rawPros && rawPros.length) {
      for (var i = 0; i < rawPros.length; i++) {
        var p = rawPros[i] || {};
        var id = String(p.id == null ? '' : p.id).trim();
        if (!id) continue;
        var badge = String(p.badge != null ? p.badge : (p.period != null ? p.period : '')).trim();
        reg[id] = {
          id: id,
          name: String(p.name == null ? '' : p.name).trim(),
          period: badge,
          badge: badge,
          active: p.active === undefined ? true : !!p.active,
          sort_order: p.sort_order === undefined ? (i + 1) : Number(p.sort_order),
          bookingCount: p.bookingCount === undefined ? 0 : Number(p.bookingCount),
          cancelCount: p.cancelCount === undefined ? 0 : Number(p.cancelCount),
          weekday: normalizeProBlocks_(p.weekday_blocks || p.weekday),
          saturday: normalizeProBlocks_(p.saturday_blocks || p.saturday),
          offDays: normalizeOffDays_(p.off_days !== undefined && p.off_days !== null ? p.off_days : p.offDays),
          holiday: p.holiday || 'saturday'
        };
        order.push(id);
      }
    }
    if (!order.length) {
      for (var j = 0; j < PRO_ORDER.length; j++) {
        var pid = PRO_ORDER[j];
        var pr = PRO_SCHEDULES[pid];
        reg[pid] = {
          id: pid, name: pr.name, period: pr.period, badge: pr.period,
          active: true, sort_order: j + 1, bookingCount: 0, cancelCount: 0,
          weekday: pr.weekday, saturday: pr.saturday,
          offDays: normalizeOffDays_(pr.offDays), holiday: pr.holiday
        };
        order.push(pid);
      }
    }
    prosRegistry_ = reg;
    prosOrder_ = order;
  }
  applyPros_(null);

  function proInfo_(id) {
    return prosRegistry_[id] || PRO_SCHEDULES[id] || null;
  }

  /* ────────────────────────── 날짜 · 시간 도우미 ────────────────────────── */
  function pad2_(n) { return (Number(n) < 10 ? '0' : '') + Number(n); }

  function toMin_(hhmm) {
    var p = String(hhmm || '').split(':');
    return Number(p[0]) * 60 + Number(p[1]);
  }

  function toHHMM_(minutes) {
    var m = Number(minutes);
    if (isNaN(m) || m < 0 || m >= 24 * 60) return '';
    return pad2_(Math.floor(m / 60)) + ':' + pad2_(m % 60);
  }

  function plusMin_(hhmm, n) { return toHHMM_(toMin_(hhmm) + Number(n)); }

  function dowOf_(date) {
    var p = String(date).split('-');
    return new Date(Date.UTC(Number(p[0]), Number(p[1]) - 1, Number(p[2]))).getUTCDay();
  }

  function addDays_(date, n) {
    var p = String(date).split('-');
    var t = new Date(Date.UTC(Number(p[0]), Number(p[1]) - 1, Number(p[2]) + Number(n)));
    return t.getUTCFullYear() + '-' + pad2_(t.getUTCMonth() + 1) + '-' + pad2_(t.getUTCDate());
  }

  function daysBetween_(from, to) {
    var a = String(from).split('-'), b = String(to).split('-');
    var ta = Date.UTC(Number(a[0]), Number(a[1]) - 1, Number(a[2]));
    var tb = Date.UTC(Number(b[0]), Number(b[1]) - 1, Number(b[2]));
    return Math.round((tb - ta) / 86400000);
  }

  function weekStartFor_(date) {
    var dow = dowOf_(date);
    var back = (dow + 6) % 7;
    return addDays_(date, -back);
  }

  function resolveWeekStart_(input, today, maxIdx) {
    var base = weekStartFor_(today);
    var s = normDate_(input);
    if (!s) return base;
    var start = weekStartFor_(s);
    var idx = Math.round(daysBetween_(base, start) / 7);
    if (idx < 0) idx = 0;
    var lim = (maxIdx === undefined || maxIdx === null) ? SETTINGS.MAX_WEEKS_AHEAD : maxIdx;
    if (idx > lim) idx = lim;
    return addDays_(base, idx * 7);
  }

  function weekDays_(start) {
    var out = [];
    for (var i = 0; i < 7; i++) {
      var d = addDays_(start, i);
      out.push({ date: d, dow: DOW_LABEL[dowOf_(d)], dowNum: dowOf_(d), dateLabel: shortDate_(d) });
    }
    return out;
  }

  function shortDate_(date) {
    var p = String(date).split('-');
    return Number(p[1]) + '/' + Number(p[2]);
  }

  function weekLabel_(start) {
    var days = weekDays_(start);
    var a = String(days[0].date).split('-');
    var b = String(days[days.length - 1].date).split('-');
    var head = Number(a[1]) + '월 ' + Number(a[2]) + '일';
    var tail = (Number(a[1]) === Number(b[1]) ? '' : Number(b[1]) + '월 ') + Number(b[2]) + '일';
    return head + ' ~ ' + tail;
  }

  function normDate_(v) {
    if (v === null || v === undefined || v === '') return '';
    var s = String(v).trim().replace(/[.\/]/g, '-').replace(/\s+/g, '');
    var m = s.match(/^(\d{4})-(\d{1,2})-(\d{1,2})$/);
    if (!m) return '';
    return m[1] + '-' + pad2_(m[2]) + '-' + pad2_(m[3]);
  }

  function normName_(v) {
    return String(v == null ? '' : v).replace(/\s+/g, ' ').trim();
  }

  function sameName_(a, b) {
    var x = String(a == null ? '' : a).replace(/\s+/g, '');
    var y = String(b == null ? '' : b).replace(/\s+/g, '');
    return x === y;
  }

  function normLast4_(v) {
    var d = String(v == null ? '' : v).replace(/\D/g, '');
    return d.length >= 4 ? d.slice(-4) : d;
  }

  /* ────────────────────────── 공휴일 ────────────────────────── */
  function holidayName_(date) {
    var key = String(date == null ? '' : date);
    if (Object.prototype.hasOwnProperty.call(HOLIDAYS, key)) return HOLIDAYS[key];
    if (!/^\d{4}-\d{2}-\d{2}$/.test(key)) return '';
    var md = key.slice(5);
    if (Object.prototype.hasOwnProperty.call(FIXED_ANNUAL_HOLIDAYS, md)) return FIXED_ANNUAL_HOLIDAYS[md];
    return '';
  }
  function isHoliday_(date) { return holidayName_(date) !== ''; }

  /* ────────────────────────── 시간표 계산 ────────────────────────── */
  function dayTypeFor_(proId, date) {
    var dow = dowOf_(date);
    var pro = proInfo_(proId);
    if (!pro) return 'closed';
    if (isHoliday_(date)) {
      if (pro.holiday === 'closed') return 'closed';
      if (pro.holiday === 'weekday') return 'weekday';
      if (pro.holiday === 'saturday') return 'saturday';
    }
    return (dow === 6 || dow === 0) ? 'saturday' : 'weekday';
  }

  function isRegularClosed_(date) { return DEFAULT_OFF_DAYS.indexOf(dowOf_(date)) >= 0; }

  /* 프로별 정기휴무 — public.pros.off_days 에 그 요일이 있으면 휴무 */
  function offDaysOf_(proId) {
    var pro = proInfo_(proId);
    if (pro && pro.offDays && typeof pro.offDays.length === 'number') return pro.offDays;
    return DEFAULT_OFF_DAYS;
  }
  function isProOffDay_(proId, date) { return offDaysOf_(proId).indexOf(dowOf_(date)) >= 0; }

  function blocksFor_(proId, type) {
    if (type === 'closed') return [];
    var pro = proInfo_(proId);
    return (pro && pro[type]) || [];
  }

  function slotsForType_(proId, type) {
    var blocks = blocksFor_(proId, type);
    var out = [];
    for (var b = 0; b < blocks.length; b++) {
      var from = toMin_(blocks[b].from);
      var to = toMin_(blocks[b].to);
      for (var m = from; m <= to; m += SLOT_MINUTES) out.push(toHHMM_(m));
    }
    return out;
  }

  function restsFor_(proId, type) {
    var blocks = blocksFor_(proId, type);
    var out = [];
    for (var i = 1; i < blocks.length; i++) {
      var from = toHHMM_(toMin_(blocks[i - 1].to) + SLOT_MINUTES);
      var to = toHHMM_(toMin_(blocks[i].from) - SLOT_MINUTES);
      if (toMin_(to) >= toMin_(from)) {
        out.push({
          after: blocks[i - 1].to,
          from: from, to: to,
          minutes: toMin_(to) - toMin_(from) + SLOT_MINUTES
        });
      }
    }
    return out;
  }

  function isTwoStart_(slots, idx) {
    if (idx < 0 || idx + 1 >= slots.length) return false;
    return slots[idx + 1] === plusMin_(slots[idx], SLOT_MINUTES);
  }

  /* ────────────────────────── 예약불가 / 임시 오픈 ────────────────────────── */
  function isOpenReason_(reason) {
    var s = String(reason == null ? '' : reason).replace(/\s+/g, ' ').trim();
    return OPEN_REASON_RE.test(s);
  }

  /** DB에서 받은 blocked_slots 행을 화면용 객체로 (Code.gs readBlockRows_ + readBlockList_ 합친 모양) */
  function normalizeBlocks(list) {
    var out = [];
    for (var i = 0; i < (list || []).length; i++) {
      var b = list[i] || {};
      var date = normDate_(b.date);
      if (!date) continue;
      var proId = b.pro_id == null ? '' : String(b.pro_id);
      var allDay = !!b.all_day;
      var start = allDay ? '' : normTime_(b.start);
      if (!allDay && !start) continue;
      var end = normTime_(b.end);
      var reason = String(b.reason == null ? '' : b.reason).trim();
      var open = isOpenReason_(reason);
      var proLabel = proId ? (proInfo_(proId) ? proInfo_(proId).name : '알 수 없음') : '전체';
      var timeLabel = allDay ? '종일'
        : (start + (end ? (end === start ? ' 한 칸' : ' ~ ' + end) : ' ~ 종일'));
      out.push({
        row: b.id, id: b.id,
        date: date, dateLabel: shortDate_(date), dow: DOW_LABEL[dowOf_(date)],
        proId: proId, proLabel: proLabel,
        allDay: allDay, start: start, end: end, timeLabel: timeLabel,
        reason: reason, open: open,
        kind: open ? 'open' : 'block',
        kindLabel: open ? '임시 오픈' : '예약불가'
      });
    }
    out.sort(function (a, b) {
      if (a.date !== b.date) return a.date < b.date ? -1 : 1;
      var ka = a.allDay ? '' : a.start;
      var kb = b.allDay ? '' : b.start;
      return ka < kb ? -1 : (ka > kb ? 1 : 0);
    });
    return out;
  }

  function slotStateFor_(blocks, proId, date, time) {
    var out = { blocked: false, reason: '', opened: false };
    if (!blocks || !blocks.length) return out;
    var t = String(time);
    for (var i = 0; i < blocks.length; i++) {
      var b = blocks[i];
      if (b.date !== date) continue;
      if (b.proId && b.proId !== proId) continue;
      var hit = false;
      if (b.allDay || !b.start) hit = true;
      else if (!b.end) hit = t >= b.start;
      else if (b.end <= b.start) hit = (t === b.start);
      else hit = (t >= b.start && t < b.end);
      if (!hit) continue;
      if (b.open) {
        out.opened = true;
      } else if (!out.blocked) {
        out.blocked = true;
        out.reason = b.reason;
      }
    }
    return out;
  }

  /* ────────────────────────── 휴장일 (closures, v8·v9) ──────────────────────────
   *  DB 응답(raw.closures) → 화면용 목록.
   *  repeat: 'once'(그 날 하루) | 'monthly'(매월 dayOfMonth 일) | 'monthly_weekday'(매월 N번째/마지막 주 요일).
   *  monthly 는 dayOfMonth(1~31)가 같고, 그 달에 없는 날(예: 2월 31일)이면 해당 없음(건너뜀).
   *  monthly_weekday 는 weekOfMonth(1~4, -1=마지막 주) · dayOfWeek(0=일 … 6=토, JS getDay() 기준). */
  function closureDayOf_(date) {
    var p = String(date || '').split('-');
    return Number(p[2]) || 0;
  }

  function closureInt_(v) {
    if (v === null || v === undefined || v === '') return NaN;
    var n = Number(v);
    return (n === Math.floor(n)) ? n : NaN;
  }

  function normalizeClosures(list) {
    var out = [];
    for (var i = 0; i < (list || []).length; i++) {
      var c = list[i] || {};
      var repeat = String(c.repeat != null ? c.repeat : (c.repeat_type != null ? c.repeat_type : 'once')).trim().toLowerCase();
      if (repeat !== 'monthly' && repeat !== 'monthly_weekday') repeat = 'once';
      var date = normDate_(c.date);
      var dom = Number(c.day_of_month != null ? c.day_of_month : c.dayOfMonth);
      var wom = closureInt_(c.week_of_month != null ? c.week_of_month : c.weekOfMonth);
      var dow = closureInt_(c.day_of_week != null ? c.day_of_week : c.dayOfWeek);
      if (repeat === 'monthly') {
        if (!(dom >= 1 && dom <= 31) && date) dom = closureDayOf_(date);
        if (!(dom >= 1 && dom <= 31)) continue;
      } else if (repeat === 'monthly_weekday') {
        if (!(wom === 1 || wom === 2 || wom === 3 || wom === 4 || wom === -1)) continue;
        if (!(dow >= 0 && dow <= 6)) continue;
      } else if (!date) continue;
      out.push({
        id: c.id,
        repeat: repeat,
        date: repeat === 'once' ? date : '',
        dayOfMonth: repeat === 'monthly' ? dom : 0,
        weekOfMonth: repeat === 'monthly_weekday' ? wom : 0,
        dayOfWeek: repeat === 'monthly_weekday' ? dow : -1,
        reason: String(c.reason == null ? '' : c.reason).trim(),
        createdAt: c.createdAt || ''
      });
    }
    out.sort(function (a, b) {
      function grp(c) { return c.repeat === 'once' ? 2 : (c.repeat === 'monthly' ? 0 : 1); }
      if (grp(a) !== grp(b)) return grp(a) - grp(b);
      if (a.repeat === 'monthly' && b.repeat === 'monthly') return a.dayOfMonth - b.dayOfMonth;
      if (a.repeat === 'monthly_weekday' && b.repeat === 'monthly_weekday') {
        var aw = a.weekOfMonth === -1 ? 5 : a.weekOfMonth;
        var bw = b.weekOfMonth === -1 ? 5 : b.weekOfMonth;
        if (aw !== bw) return aw - bw;
        return a.dayOfWeek - b.dayOfWeek;
      }
      return a.date < b.date ? -1 : (a.date > b.date ? 1 : 0);
    });
    return out;
  }

  /** 그 날짜의 휴장일 (한번만 → 매월 날짜 → 매월 요일) — 없으면 null */
  function closureFor_(closures, date) {
    if (!closures || !closures.length) return null;
    var d = normDate_(date);
    if (!d) return null;
    var i;
    for (i = 0; i < closures.length; i++) {
      if (closures[i].repeat === 'once' && closures[i].date === d) return closures[i];
    }
    var day = closureDayOf_(d);
    for (i = 0; i < closures.length; i++) {
      if (closures[i].repeat === 'monthly' && closures[i].dayOfMonth === day) return closures[i];
    }
    var p = d.split('-');
    var y = Number(p[0]), mo = Number(p[1]), dd = Number(p[2]);
    if (!y || !mo || !dd) return null;
    var dow = new Date(Date.UTC(y, mo - 1, dd)).getUTCDay();
    var nth = Math.floor((dd - 1) / 7) + 1;                 // 그 달의 몇 번째 해당 요일인지 (1~5)
    var isLast = new Date(Date.UTC(y, mo - 1, dd + 7)).getUTCMonth() !== (mo - 1); // +7일이 다음 달이면 마지막
    for (i = 0; i < closures.length; i++) {
      var c = closures[i];
      if (c.repeat !== 'monthly_weekday' || c.dayOfWeek !== dow) continue;
      if (c.weekOfMonth === -1) { if (isLast) return c; }
      else if (c.weekOfMonth === nth) return c;
    }
    return null;
  }

  /** 표시 문구: 사유가 있으면 '휴장일 · 사유', 없으면 '휴장일' */
  function closureLabel_(c) {
    if (!c) return '';
    return c.reason ? CLOSURE_LABEL + ' · ' + c.reason : CLOSURE_LABEL;
  }

  function normTime_(v) {
    if (v === null || v === undefined || v === '') return '';
    var s = String(v).trim().replace(/\s+/g, '');
    var m = s.match(/^(\d{1,2}):(\d{2})$/);
    if (m) return pad2_(m[1]) + ':' + m[2];
    m = s.match(/^(\d{1,2})$/);
    if (m) return pad2_(m[1]) + ':00';
    m = s.match(/^(\d{2})(\d{2})$/);
    if (m) return m[1] + ':' + m[2];
    return '';
  }

  function isAdminLabel_(name) {
    return ADMIN_LABELS.indexOf(String(name == null ? '' : name).trim()) >= 0;
  }

  function displayName_(name) {
    var n = String(name == null ? '' : name).trim();
    if (isAdminLabel_(n)) return n;
    if (SETTINGS.NAME_DISPLAY === 'full') return n;
    if (SETTINGS.NAME_DISPLAY === 'hidden') return '예약됨';
    if (n.length <= 1) return '*';
    if (n.length === 2) return n.charAt(0) + '*';
    var mid = '';
    for (var i = 0; i < n.length - 2; i++) mid += '*';
    return n.charAt(0) + mid + n.charAt(n.length - 1);
  }

  function key_(proId, date, time) { return proId + '|' + date + '|' + time; }

  function occMap_(rows) {
    var map = {};
    for (var i = 0; i < rows.length; i++) {
      var r = rows[i];
      if (!r.proId) continue;
      map[key_(r.proId, r.date, r.time)] = r;
    }
    return map;
  }

  /** 한 프로 · 하루치 예약 현황 (Code.gs buildDayGrid_ 이식) */
  function buildDayGrid_(proId, date, occ, nowKey, blocks, closures) {
    var type = dayTypeFor_(proId, date);
    var regular = isProOffDay_(proId, date);
    var proOffDays = offDaysOf_(proId);
    if (type === 'closed') return { type: 'closed', regularClosed: regular, offDays: proOffDays, opened: false, closure: null, blocks: [], rests: [], slots: [] };

    var closure = closureFor_(closures, date);
    blocks = blocks || [];
    var blockList = blocksFor_(proId, type);
    var slots = [];
    var bySlot = [];
    var openedAny = false;
    for (var b = 0; b < blockList.length; b++) {
      for (var m = toMin_(blockList[b].from); m <= toMin_(blockList[b].to); m += SLOT_MINUTES) {
        var t = toHHMM_(m);
        var row = occ[key_(proId, date, t)];
        var isPast = (date + ' ' + t) <= nowKey;
        /* 휴장일: 모든 프로의 모든 칸(이미 지난 칸 제외)을 blocked 로 — 이미 예약된 칸(row)은 그대로 유지 */
        var st = row || isPast ? { blocked: false, reason: '', opened: false }
          : (closure ? { blocked: true, reason: closure.reason || '', opened: false }
                     : slotStateFor_(blocks, proId, date, t));
        var regBlocked = !closure && !row && !isPast && !st.blocked && regular && !st.opened;
        if (!closure && regular && st.opened) openedAny = true;
        var status = row ? 'booked'
          : (isPast ? 'past' : ((st.blocked || regBlocked) ? 'blocked' : 'open'));
        var label = row ? displayName_(row.name)
          : (status === 'blocked'
            ? (closure ? closureLabel_(closure)
              : (st.blocked
                ? (st.reason ? BLOCK_LABEL + ' · ' + st.reason : BLOCK_LABEL)
                : BLOCK_LABEL + ' · ' + REGULAR_CLOSED_LABEL))
            : '');
        var isClosureSlot = !!(closure && status === 'blocked');
        slots.push({
          t: t, b: b, s: status, n: label, p: '',
          lh: (row && row.isLeftHanded) ? 1 : 0,   // v15: 좌타 회원이면 시간표 이름 옆에 빨간 좌타 배지
          reg: regBlocked ? 1 : 0,
          op: (!closure && regular && st.opened && !st.blocked) ? 1 : 0,
          cl: isClosureSlot ? 1 : 0,
          clId: isClosureSlot ? closure.id : null
        });
        bySlot.push(row || null);
      }
    }
    for (var i = 0; i < slots.length; i++) {
      slots[i].two = slots[i].s === 'open' &&
        i + 1 < slots.length &&
        slots[i + 1].s === 'open' &&
        slots[i + 1].t === plusMin_(slots[i].t, SLOT_MINUTES);
    }
    for (var k = 0; k < slots.length; k++) {
      var here = bySlot[k];
      if (!here) continue;
      var prevRow = k > 0 ? bySlot[k - 1] : null;
      var nextRow = k + 1 < slots.length ? bySlot[k + 1] : null;
      var joinsPrev = !!(prevRow && prevRow.name === here.name && prevRow.last4 === here.last4 &&
        slots[k].t === plusMin_(prevRow.time, SLOT_MINUTES));
      var joinsNext = !!(nextRow && nextRow.name === here.name && nextRow.last4 === here.last4 &&
        nextRow.time === plusMin_(here.time, SLOT_MINUTES));
      slots[k].p = (joinsPrev && joinsNext) ? 'mid' : (joinsPrev ? 'bottom' : (joinsNext ? 'top' : ''));
    }

    return {
      type: type,
      regularClosed: closure ? false : regular,
      offDays: proOffDays,
      opened: openedAny,
      closure: closure ? {
        id: closure.id, repeat: closure.repeat, date: closure.date,
        dayOfMonth: closure.dayOfMonth, weekOfMonth: closure.weekOfMonth, dayOfWeek: closure.dayOfWeek,
        reason: closure.reason,
        label: closureLabel_(closure)
      } : null,
      blocks: blockList.map(function (x) { return x.label; }),
      rests: restsFor_(proId, type),
      slots: slots
    };
  }

  /** RPC 응답(raw) → Code.gs getSchedule() 와 똑같은 모양의 시간표 데이터 */
  function buildSchedule(weekStartDate, raw) {
    applyPros_(raw.pros);
    var today = raw.today;
    var nowKey = raw.now;
    /* v17: 예약 오픈 주기 — 서버(member_week·admin_get_data)가 준 max_weeks_ahead 를 그대로 씁니다.
       없거나 1·2·3·4·5·6·7·8·12 밖이면 기본 8주. */
    var isAdmin = raw.admin === true;
    SETTINGS.MAX_WEEKS_AHEAD = normalizeMaxWeeks_(raw.max_weeks_ahead);
    var navMaxWeeks = isAdmin ? Math.max(ADMIN_NAV_MAX_WEEKS, SETTINGS.MAX_WEEKS_AHEAD) : SETTINGS.MAX_WEEKS_AHEAD;
    var rows = [];
    var src = raw.bookings || [];
    for (var i = 0; i < src.length; i++) {
      var r = src[i];
      rows.push({
        proId: r.pro, date: r.date, time: r.time, name: r.name,
        last4: r.last4 || '', bookedAt: r.bookedAt || '',
        isLeftHanded: !!r.is_left_handed
      });
    }
    var occ = occMap_(rows);
    var blocks = normalizeBlocks(raw.blocks);
    var closures = normalizeClosures(raw.closures);
    var start = resolveWeekStart_(raw.weekStart || weekStartDate, today, navMaxWeeks);
    var days = weekDays_(start);

    var dayMeta = days.map(function (d) {
      return {
        date: d.date, dow: d.dow, dowNum: d.dowNum, dateLabel: d.dateLabel,
        isToday: d.date === today,
        isPastDay: d.date < today,
        holiday: holidayName_(d.date) || ''
      };
    });

    var grid = {};
    for (var p = 0; p < prosOrder_.length; p++) {
      var pid = prosOrder_[p];
      grid[pid] = days.map(function (d) { return buildDayGrid_(pid, d.date, occ, nowKey, blocks, closures); });
    }

    var index = Math.round(daysBetween_(weekStartFor_(today), start) / 7);

    return {
      ok: true,
      today: today,
      now: nowKey,
      rev: (raw.rev !== undefined && raw.rev !== null) ? raw.rev : 0,
      /* v16: 당일 예약 허용 여부 — 서버가 true 를 확인해 줄 때까지는 차단(false)으로 봅니다(fail-safe) */
      allowSameDay: raw.allow_same_day === true,
      week: {
        start: start,
        end: days[days.length - 1].date,
        index: index,
        label: weekLabel_(start),
        prev: index > 0 ? addDays_(start, -7) : '',
        next: index < navMaxWeeks ? addDays_(start, 7) : ''
      },
      days: dayMeta,
      pros: prosOrder_.map(function (pid2) {
        var pr = prosRegistry_[pid2];
        return {
          id: pid2, name: pr.name, period: pr.period, badge: pr.badge,
          active: pr.active, sortOrder: pr.sort_order,
          bookingCount: pr.bookingCount, cancelCount: pr.cancelCount,
          offDays: pr.offDays,
          label: (pr.period ? pr.period + ' · ' : '') + pr.name + ' 프로',
          weekdaySlots: slotsForType_(pid2, 'weekday').length,
          saturdaySlots: slotsForType_(pid2, 'saturday').length,
          weekdayBlocks: pr.weekday.map(function (x) { return { label: x.label, from: x.from, to: x.to }; }),
          saturdayBlocks: pr.saturday.map(function (x) { return { label: x.label, from: x.from, to: x.to }; })
        };
      }),
      grid: grid,
      settings: {
        nameDisplay: SETTINGS.NAME_DISPLAY,
        maxWeeks: SETTINGS.MAX_WEEKS_AHEAD,
        navMaxWeeks: navMaxWeeks,
        policy: POLICY_NOTICE,
        leadMinutes: SETTINGS.BOOKING_LEAD_MINUTES,
        dailyNotice: dailyRuleText_(),
        maxDailyBookings: MAX_DAILY_BOOKINGS,
        maxBookingSlots: MAX_BOOKING_SLOTS
      },
      _rows: rows,
      _blocks: blocks,
      closures: closures
    };
  }

  /** 관리자 화면용: 전체 이름·뒷자리·예약일시 + 예약불가 목록 + 취소기록 + 레슨횟수 */
  function buildAdminData(raw) {
    var data = buildSchedule(raw.weekStart || '', raw);
    if (!data || !data.ok) return data;

    var occ = occMap_(data._rows);
    for (var pid in data.grid) {
      if (!Object.prototype.hasOwnProperty.call(data.grid, pid)) continue;
      var days = data.grid[pid];
      for (var di = 0; di < days.length; di++) {
        var date = data.days[di].date;
        var slots = days[di].slots;
        for (var si = 0; si < slots.length; si++) {
          var s = slots[si];
          if (s.s !== 'booked') continue;
          var r = occ[key_(pid, date, s.t)];
          if (!r) continue;
          s.n = r.name;
          s.l4 = r.last4;
          s.at = r.bookedAt;
          s.lh = r.isLeftHanded ? 1 : 0;
        }
      }
    }

    data.blocks = data._blocks;
    delete data._rows;
    delete data._blocks;

    data.cancels = raw.cancels || [];
    data.cancelsTotal = raw.cancelsTotal || 0;
    data.cancelsSameDay = raw.cancelsSameDay || 0;
    data.cancelsByPro = raw.cancelsByPro || {};
    data.lessonStats = raw.lessonStats;
    data.passes = raw.passes || [];
    data.admin = true;
    data.sheetUrl = DB_EDITOR_URL;
    return data;
  }

  /* ────────────────────────── Supabase RPC ────────────────────────── */
  function rpc(name, args) {
    return fetch(SUPABASE_URL + '/rest/v1/rpc/' + name, {
      method: 'POST',
      headers: {
        'apikey': SUPABASE_ANON_KEY,
        'Authorization': 'Bearer ' + SUPABASE_ANON_KEY,
        'Content-Type': 'application/json'
      },
      body: JSON.stringify(args || {})
    }).then(function (res) {
      return res.text().then(function (txt) {
        var data = null;
        try { data = txt ? JSON.parse(txt) : null; } catch (e) { data = null; }
        if (!res.ok) {
          var msg = (data && (data.message || data.error_description || data.error || data.hint))
            || ('요청에 실패했습니다. (' + res.status + ')');
          throw new Error(msg);
        }
        return data;
      });
    });
  }

  var Backend = {
    /* 변경 번호(public.sync_state.rev) — 바뀌면 예약·취소·차단·프로가 바뀐 것 */
    getLessonRev: function () { return rpc('lesson_rev', {}); },
    getSchedule: function (weekStart) {
      return rpc('member_week', { p_week_start: weekStart || '' }).then(function (raw) {
        if (!raw || !raw.ok) return raw;
        var data = buildSchedule(raw.weekStart || weekStart || '', raw);
        delete data._rows;
        delete data._blocks;
        return data;
      });
    },
    bookLesson: function (payload) { return rpc('book_lesson', { p_payload: payload }); },
    cancelLesson: function (payload) { return rpc('cancel_lesson', { p_payload: payload }); },
    getMyBookings: function (payload) { return rpc('get_my_bookings', { p_payload: payload }); },
    /* 회원 1명 레슨권(레슨횟수·유효기간) — 이름 + 회원번호가 맞는 본인 것만. 없으면 registered:false
       v13: 여러 장 중 이 예약(needed=1|2)에 쓸 수 있는 만료 임박 순 레슨권을 고릅니다. */
    getMemberPass: function (name, last4, date, needed) {
      return rpc('get_member_pass', {
        p_name: name || '', p_last4: last4 || '', p_date: date || null,
        p_needed: Number(needed) === 2 ? 2 : 1
      });
    },
    /* GDR 타석 실시간 현황 (public.gdr_status — 매장 PC 확장이 올림) */
    getGdrStatus: function () { return rpc('get_gdr_status', {}); },
    adminGetData: function (pin, weekStart) {
      return rpc('admin_get_data', { p_pin: pin, p_week_start: weekStart || '' }).then(function (raw) {
        if (!raw || !raw.ok) return raw;
        return buildAdminData(raw);
      });
    },
    adminExportAll: function (pin) { return rpc('admin_export_all', { p_pin: pin }); },
    adminBookLesson: function (pin, payload) {
      payload = payload || {};
      return rpc('admin_book_lesson', {
        p_pin: pin, p_payload: payload,
        p_deduct_pass: payload.deductPass !== false
      });
    },
    adminCancelLesson: function (pin, payload) { return rpc('admin_cancel_lesson', { p_pin: pin, p_payload: payload }); },
    /* 관리자: 같은 날 · 같은 프로 안에서 예약 시간 수동 변경 (취소기록 없음) */
    adminRescheduleLesson: function (pin, payload) {
      payload = payload || {};
      return rpc('admin_reschedule_lesson', {
        p_pin: pin,
        p_pro: payload.pro || '',
        p_date: payload.date || '',
        p_time: payload.time || '',
        p_new_time: payload.newTime || ''
      });
    },
    adminAddBlock: function (pin, payload) { return rpc('admin_add_block', { p_pin: pin, p_payload: payload }); },
    adminRemoveBlock: function (pin, payload) { return rpc('admin_remove_block', { p_pin: pin, p_payload: payload }); },
    adminAddClosure: function (pin, payload) { return rpc('admin_add_closure', { p_pin: pin, p_payload: payload || {} }); },
    adminDeleteClosure: function (pin, id) { return rpc('admin_delete_closure', { p_pin: pin, p_id: id }); },
    adminDeleteCancellation: function (pin, id) { return rpc('admin_delete_cancellation', { p_pin: pin, p_id: id }); },
    adminSavePro: function (pin, payload) {
      payload = payload || {};
      return rpc('admin_save_pro', {
        p_pin: pin,
        p_id: payload.id || '',
        p_name: payload.name || '',
        p_badge: payload.badge || '',
        p_active: payload.active !== false,
        p_sort_order: Number(payload.sort_order) || 0,
        p_weekday_blocks: payload.weekday_blocks || [],
        p_saturday_blocks: payload.saturday_blocks || [],
        p_off_days: (payload.off_days !== undefined && payload.off_days !== null) ? payload.off_days : [0, 1]
      });
    },
    adminDeletePro: function (pin, id) { return rpc('admin_delete_pro', { p_pin: pin, p_id: id }); },
    /* v16: 당일 예약 허용/차단 토글 — admin_config.allow_same_day 저장(rev 증가 + lesson-sync 브로드캐스트) */
    adminSetAllowSameDay: function (pin, allow) {
      return rpc('admin_set_allow_same_day', { p_pin: pin, p_allow: allow === true });
    },
    /* v17: 예약 오픈 주기 — admin_config.max_weeks_ahead 저장(1·2·3·4·5·6·7·8·12주, rev 증가 + lesson-sync 브로드캐스트) */
    adminSetMaxWeeksAhead: function (pin, weeks) {
      return rpc('admin_set_max_weeks_ahead', { p_pin: pin, p_weeks: Number(weeks) });
    },
    /* 관리자: 회원 레슨권(레슨횟수·유효기간) 목록 · 등록/수정 · 빠른 +1/-1 · 삭제 */
    adminListPasses: function (pin) { return rpc('admin_list_passes', { p_pin: pin }); },
    adminUpsertPass: function (pin, p) {
      p = p || {};
      var hasRemain = p.remaining_count !== undefined && p.remaining_count !== null && p.remaining_count !== '';
      return rpc('admin_upsert_pass', {
        p_pin: pin,
        p_id: (p.id !== undefined && p.id !== null && p.id !== '') ? Number(p.id) : null,
        p_name: p.name || '',
        p_phone4: p.phone4 || '',
        p_start_date: p.start_date || null,
        p_end_date: p.end_date || null,
        p_total_count: Number(p.total_count) || 0,
        p_remaining_count: hasRemain ? Number(p.remaining_count) : (Number(p.total_count) || 0),
        p_memo: p.memo || '',
        p_link_existing: p.link_existing === true,
        p_is_left_handed: p.is_left_handed === true
      });
    },
    adminAdjustPass: function (pin, id, delta) {
      return rpc('admin_adjust_pass', { p_pin: pin, p_id: Number(id) || null, p_delta: Number(delta) || 0 });
    },
    adminDeletePass: function (pin, id) {
      return rpc('admin_delete_pass', { p_pin: pin, p_id: Number(id) || null });
    }
  };

  /* ────────────────────────── 실시간 자동 새로고침 (Live) ──────────────────────────
   *  DB의 public.sync_state.rev 가 바뀌면(예약·취소·예약불가·프로·공휴일 변경) 알립니다.
   *   1) Supabase Realtime 공개 채널(lesson-sync) 브로드캐스트 → 거의 즉시
   *   2) 연결이 안 되면 lesson_rev() 를 3초마다 조용히 확인 (화면이 보일 때만)
   *  탭이 숨겨져 있으면 확인을 멈추고, 다시 보이면(visibilitychange·focus) 즉시 확인합니다.
   *
   *  사용:
   *    LessonCore.Live.start({ onRev: function (rev) { ...조용히 다시 불러오기...; return res.rev; } });
   *    LessonCore.Live.setRev(res.rev);   // 화면에 그린 데이터의 rev (다음 응답에 함께 옴)
   *  onRev 는 다시 불러오기에 성공하면 그 데이터의 rev 를, 실패하면 false 를 돌려줍니다.
   *  실패하면 lastRev 를 그대로 두어 다음 확인(3초 뒤·포커스)에서 다시 시도합니다.
   */
  var SYNC_TOPIC = 'realtime:lesson-sync';
  var SYNC_EVENT = 'lesson_changed';
  var POLL_MS_CONNECTED = 15000;
  var POLL_MS_DISCONNECTED = 3000;

  var Live = (function () {
    var started = false;
    var onRevFn = null;
    var lastRev = null;       // 화면에 그려진 데이터의 rev
    var wantRev = null;       // 서버에서 본 최신 rev
    var refreshTimer = null, refreshInFlight = false, refreshQueued = false;

    var checking = false, checkQueued = false;
    var pollTimer = null;

    var ws = null, wsReady = false, wsRefN = 0, joinRef = '', hbTimer = null;
    var reconnectTimer = null, reconnectDelay = 2000;

    function isVisible() {
      return typeof document === 'undefined' || document.visibilityState !== 'hidden';
    }

    /* ── 데이터 다시 불러오기 (중복 방지) ── */
    function scheduleRefresh() {
      if (refreshTimer || refreshInFlight) { refreshQueued = true; return; }
      if (!isVisible()) { refreshQueued = true; return; }
      refreshTimer = setTimeout(function () {
        refreshTimer = null;
        flushRefresh();
      }, 150);
    }

    function flushRefresh() {
      if (refreshInFlight) { refreshQueued = true; return; }
      if (!isVisible()) { refreshQueued = true; return; }
      if (!onRevFn) return;
      if (lastRev !== null && wantRev !== null && String(wantRev) === String(lastRev)) return;
      refreshInFlight = true;
      var p;
      try { p = onRevFn(wantRev); } catch (e) { p = false; }
      Promise.resolve(p).then(function (rev) {
        refreshInFlight = false;
        if (rev === false || rev === null || rev === undefined) return;  // 실패 → 다음 확인에서 재시도
        lastRev = rev;
        if (refreshQueued || (wantRev !== null && String(wantRev) !== String(lastRev))) {
          refreshQueued = false;
          scheduleRefresh();
        }
      }, function () {
        refreshInFlight = false;
      });
    }

    function consider(rev) {
      if (rev === null || rev === undefined) return;
      wantRev = rev;
      if (lastRev === null) return;            // 아직 첫 데이터를 그리기 전
      if (String(wantRev) === String(lastRev)) return;
      scheduleRefresh();
    }

    /* ── rev 확인 (폴링 · 포커스) ── */
    function check() {
      if (!started) return;
      if (!isVisible()) return;
      if (checking) { checkQueued = true; return; }
      checking = true;
      Backend.getLessonRev().then(function (res) {
        checking = false;
        var rev = (res && typeof res === 'object') ? res.rev : res;
        consider(rev);
        if (checkQueued) { checkQueued = false; check(); }
      }, function () {
        checking = false;
      });
    }

    function pollLoop() {
      pollTimer = setTimeout(function () {
        pollTimer = null;
        if (!started) return;
        check();
        pollLoop();
      }, wsReady ? POLL_MS_CONNECTED : POLL_MS_DISCONNECTED);
    }

    function reschedulePoll() {
      if (pollTimer) { clearTimeout(pollTimer); pollTimer = null; }
      if (started) pollLoop();
    }

    /* ── Realtime (공개 채널 브로드캐스트 — anon 키로 접속, 개인정보 없음) ── */
    function wsEndpoint() {
      var base = SUPABASE_URL.replace(/^https:/i, 'wss:').replace(/^http:/i, 'ws:');
      return base + '/realtime/v1/websocket?apikey=' + encodeURIComponent(SUPABASE_ANON_KEY) + '&vsn=1.0.0';
    }

    function wsSend(obj) {
      try { if (ws && ws.readyState === 1) ws.send(JSON.stringify(obj)); } catch (e) {}
    }

    function stopHeartbeat() {
      if (hbTimer) { clearInterval(hbTimer); hbTimer = null; }
    }

    function startHeartbeat() {
      stopHeartbeat();
      hbTimer = setInterval(function () {
        wsRefN += 1;
        wsSend({ topic: 'phoenix', event: 'heartbeat', payload: {}, ref: 'hb' + wsRefN });
      }, 25000);
    }

    function scheduleReconnect() {
      if (!started || reconnectTimer) return;
      reconnectTimer = setTimeout(function () {
        reconnectTimer = null;
        connect();
      }, reconnectDelay);
      reconnectDelay = Math.min(reconnectDelay * 2, 30000);
    }

    function handleWsMessage(ev) {
      var msg = null;
      try { msg = JSON.parse(ev.data); } catch (e) { return; }
      if (!msg) return;
      if (msg.event === 'phx_reply' && msg.ref === joinRef) {
        if (msg.payload && msg.payload.status === 'ok') {
          wsReady = true;
          reconnectDelay = 2000;
          startHeartbeat();
          reschedulePoll();
        } else {
          try { ws.close(); } catch (e) {}
        }
        return;
      }
      if (msg.event === 'phx_error' || msg.event === 'phx_close') {
        if (ws && ev.target === ws) dropWs();
        return;
      }
      if (msg.topic === SYNC_TOPIC && msg.event === 'broadcast') {
        if (msg.payload && msg.payload.event && msg.payload.event !== SYNC_EVENT) return;
        var body = msg.payload && msg.payload.payload;
        if (body && body.rev !== undefined && body.rev !== null) consider(body.rev);
        else check();
      }
    }

    function dropWs() {
      stopHeartbeat();
      wsReady = false;
      if (ws) {
        try { ws.onopen = ws.onmessage = ws.onerror = ws.onclose = null; ws.close(); } catch (e) {}
        ws = null;
      }
      reschedulePoll();
      scheduleReconnect();
    }

    function connect() {
      if (!started) return;
      var WS = global.WebSocket;
      if (!WS) return;
      if (ws && (ws.readyState === 0 || ws.readyState === 1)) return;
      try { ws = new WS(wsEndpoint()); } catch (e) { ws = null; scheduleReconnect(); return; }
      ws.onopen = function () {
        wsRefN += 1;
        joinRef = 'join' + wsRefN;
        wsSend({
          topic: SYNC_TOPIC, event: 'phx_join',
          payload: { config: { broadcast: { ack: false, self: false }, presence: { key: '' }, private: false } },
          ref: joinRef
        });
      };
      ws.onmessage = handleWsMessage;
      ws.onerror = function () { if (ws) dropWs(); };
      ws.onclose = function () { if (ws) dropWs(); };
    }

    /* ── 탭이 다시 보이거나 창에 포커스가 오면 바로 확인 ── */
    function onWake() {
      if (!started) return;
      if (!isVisible()) return;
      check();
      if (refreshQueued && wantRev !== null && (lastRev === null || String(wantRev) !== String(lastRev))) {
        refreshQueued = false;
        scheduleRefresh();
      }
    }

    var eventsBound = false;
    function bindEvents() {
      if (eventsBound || typeof document === 'undefined') return;
      eventsBound = true;
      document.addEventListener('visibilitychange', onWake);
      if (global.addEventListener) {
        global.addEventListener('focus', onWake);
        global.addEventListener('online', onWake);
        global.addEventListener('pageshow', onWake);
      }
    }

    function start(opts) {
      onRevFn = (opts && opts.onRev) || null;
      if (started) return;
      started = true;
      bindEvents();
      connect();
      reschedulePoll();
    }

    function stop() {
      started = false;
      lastRev = null;
      wantRev = null;
      refreshQueued = false;
      checkQueued = false;
      if (pollTimer) { clearTimeout(pollTimer); pollTimer = null; }
      if (refreshTimer) { clearTimeout(refreshTimer); refreshTimer = null; }
      if (reconnectTimer) { clearTimeout(reconnectTimer); reconnectTimer = null; }
      stopHeartbeat();
      wsReady = false;
      if (ws) {
        try { ws.onopen = ws.onmessage = ws.onerror = ws.onclose = null; ws.close(); } catch (e) {}
        ws = null;
      }
    }

    function setRev(rev) {
      if (rev === null || rev === undefined) return;
      lastRev = rev;
      if (wantRev !== null && String(wantRev) !== String(lastRev) && isVisible()) scheduleRefresh();
    }

    return {
      start: start,
      stop: stop,
      setRev: setRev,
      check: check,
      state: function () {
        return { started: started, lastRev: lastRev, wantRev: wantRev, wsReady: wsReady,
                 refreshInFlight: refreshInFlight, refreshQueued: refreshQueued, checking: checking };
      }
    };
  })();

  global.LessonCore = {
    SETTINGS: SETTINGS,
    OPEN_WEEK_OPTIONS: OPEN_WEEK_OPTIONS,
    DEFAULT_MAX_WEEKS: DEFAULT_MAX_WEEKS,
    normalizeMaxWeeks: normalizeMaxWeeks_,
    Backend: Backend,
    rpc: rpc,
    buildSchedule: buildSchedule,
    buildAdminData: buildAdminData,
    normalizeBlocks: normalizeBlocks,
    normalizeClosures: normalizeClosures,
    closureFor: closureFor_,
    Live: Live
  };
})(typeof window !== 'undefined' ? window : this);
