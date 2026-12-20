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
    MAX_WEEKS_AHEAD: 8
  };
  var MAX_DAILY_BOOKINGS = 1;
  var MAX_BOOKING_SLOTS = 2;
  var SLOT_MINUTES = 20;
  var STATUS_BOOKED = '예약';
  var POLICY_NOTICE = '당일 취소는 1회 차감됩니다.';

  var ADMIN_LABELS = ['마감', '휴무', '예약불가'];
  var BLOCK_LABEL = '예약불가';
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

  function resolveWeekStart_(input, today) {
    var base = weekStartFor_(today);
    var s = normDate_(input);
    if (!s) return base;
    var start = weekStartFor_(s);
    var idx = Math.round(daysBetween_(base, start) / 7);
    if (idx < 0) idx = 0;
    if (idx > SETTINGS.MAX_WEEKS_AHEAD) idx = SETTINGS.MAX_WEEKS_AHEAD;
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
  function buildDayGrid_(proId, date, occ, nowKey, blocks) {
    var type = dayTypeFor_(proId, date);
    var regular = isProOffDay_(proId, date);
    var proOffDays = offDaysOf_(proId);
    if (type === 'closed') return { type: 'closed', regularClosed: regular, offDays: proOffDays, opened: false, blocks: [], rests: [], slots: [] };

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
        var st = row || isPast ? { blocked: false, reason: '', opened: false }
          : slotStateFor_(blocks, proId, date, t);
        var regBlocked = !row && !isPast && !st.blocked && regular && !st.opened;
        if (regular && st.opened) openedAny = true;
        var status = row ? 'booked'
          : (isPast ? 'past' : ((st.blocked || regBlocked) ? 'blocked' : 'open'));
        var label = row ? displayName_(row.name)
          : (status === 'blocked'
            ? (st.blocked
              ? (st.reason ? BLOCK_LABEL + ' · ' + st.reason : BLOCK_LABEL)
              : BLOCK_LABEL + ' · ' + REGULAR_CLOSED_LABEL)
            : '');
        slots.push({
          t: t, b: b, s: status, n: label, p: '',
          reg: regBlocked ? 1 : 0,
          op: (regular && st.opened && !st.blocked) ? 1 : 0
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
      regularClosed: regular,
      offDays: proOffDays,
      opened: openedAny,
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
    var rows = [];
    var src = raw.bookings || [];
    for (var i = 0; i < src.length; i++) {
      var r = src[i];
      rows.push({
        proId: r.pro, date: r.date, time: r.time, name: r.name,
        last4: r.last4 || '', bookedAt: r.bookedAt || ''
      });
    }
    var occ = occMap_(rows);
    var blocks = normalizeBlocks(raw.blocks);
    var start = resolveWeekStart_(raw.weekStart || weekStartDate, today);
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
      grid[pid] = days.map(function (d) { return buildDayGrid_(pid, d.date, occ, nowKey, blocks); });
    }

    var index = Math.round(daysBetween_(weekStartFor_(today), start) / 7);

    return {
      ok: true,
      today: today,
      now: nowKey,
      week: {
        start: start,
        end: days[days.length - 1].date,
        index: index,
        label: weekLabel_(start),
        prev: index > 0 ? addDays_(start, -7) : '',
        next: index < SETTINGS.MAX_WEEKS_AHEAD ? addDays_(start, 7) : ''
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
        policy: POLICY_NOTICE,
        leadMinutes: SETTINGS.BOOKING_LEAD_MINUTES,
        dailyNotice: dailyRuleText_(),
        maxDailyBookings: MAX_DAILY_BOOKINGS,
        maxBookingSlots: MAX_BOOKING_SLOTS
      },
      _rows: rows,
      _blocks: blocks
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
    /* 같은 날 · 같은 프로 안에서만 시간 변경 (p_new_date 없음). id = get_my_bookings 의 예약 id */
    rescheduleLesson: function (payload) {
      payload = payload || {};
      return rpc('reschedule_lesson', {
        p_booking_id: String(payload.id == null ? '' : payload.id),
        p_name: payload.name || '',
        p_phone: payload.phone || '',
        p_new_time: payload.newTime || ''
      });
    },
    getMyBookings: function (payload) { return rpc('get_my_bookings', { p_payload: payload }); },
    adminGetData: function (pin, weekStart) {
      return rpc('admin_get_data', { p_pin: pin, p_week_start: weekStart || '' }).then(function (raw) {
        if (!raw || !raw.ok) return raw;
        return buildAdminData(raw);
      });
    },
    adminExportAll: function (pin) { return rpc('admin_export_all', { p_pin: pin }); },
    adminBookLesson: function (pin, payload) { return rpc('admin_book_lesson', { p_pin: pin, p_payload: payload }); },
    adminCancelLesson: function (pin, payload) { return rpc('admin_cancel_lesson', { p_pin: pin, p_payload: payload }); },
    adminAddBlock: function (pin, payload) { return rpc('admin_add_block', { p_pin: pin, p_payload: payload }); },
    adminRemoveBlock: function (pin, payload) { return rpc('admin_remove_block', { p_pin: pin, p_payload: payload }); },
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
    adminDeletePro: function (pin, id) { return rpc('admin_delete_pro', { p_pin: pin, p_id: id }); }
  };

  global.LessonCore = {
    SETTINGS: SETTINGS,
    Backend: Backend,
    rpc: rpc,
    buildSchedule: buildSchedule,
    buildAdminData: buildAdminData,
    normalizeBlocks: normalizeBlocks
  };
})(typeof window !== 'undefined' ? window : this);
