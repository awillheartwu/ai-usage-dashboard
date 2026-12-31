'use strict';

const $ = function (id) { return document.getElementById(id); };
const REFRESH_IDLE_LABEL = '↻ 刷新';

const state = {
  range: '1h',
  provider: 'all',
  account: 'all',
  accounts: [],
  page: 1,
  pageSize: 50,
  intervalMs: 10000,
  dashboard: null,
  requests: null,
  timer: null,
  controller: null,
  seq: 0,
  quotaRetryTimer: null,
  quotaRetryCount: 0,
  refreshing: false,
  toastTimer: null,
};

const PROVIDER_LABELS = {
  codex: 'Codex',
  claude: 'Claude Code',
  deepseek: 'DeepSeek',
  antigravity: '反重力',
  other: '其他',
};

const RANGE_LABELS = {
  '1h': '1小时',
  '5h': '5小时',
  '1d': '1天',
  '7d': '7天',
  all: '全部',
};

const SOURCE_STATUS_LABELS = {
  ok: '正常',
  degraded: '降级',
  loading: '查询中',
  unavailable: '不可用',
};

function esc(value) {
  return String(value == null ? '' : value).replace(/[&<>"']/g, function (ch) {
    return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[ch];
  });
}

function toMs(value) {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  if (typeof value === 'string' && value.trim()) {
    const parsed = Date.parse(value);
    return Number.isFinite(parsed) ? parsed : null;
  }
  return null;
}

function numberOrNull(value) {
  if (value === null || value === undefined || value === '') return null;
  const number = Number(value);
  return Number.isFinite(number) ? number : null;
}

function clampPercent(value) {
  const number = numberOrNull(value);
  if (number === null) return 0;
  return Math.max(0, Math.min(100, number));
}

function fmtCompact(value) {
  const number = numberOrNull(value);
  if (number === null) return '-';
  const abs = Math.abs(number);
  if (abs >= 1e9) return (number / 1e9).toFixed(2) + 'B';
  if (abs >= 1e6) return (number / 1e6).toFixed(2) + 'M';
  if (abs >= 1e3) return (number / 1e3).toFixed(1) + 'K';
  return String(Math.round(number));
}

function fmtQuotaPercent(value) {
  const number = numberOrNull(value);
  if (number === null) return '-';
  const pct = clampPercent(number);
  if (pct === 0 || pct === 100) return Math.round(pct) + '%';
  if (pct < 1) return pct.toFixed(2) + '%';
  if (Math.abs(pct - Math.round(pct)) < 0.05) return Math.round(pct) + '%';
  return pct.toFixed(1) + '%';
}

function fmtRate(value) {
  const number = numberOrNull(value);
  if (number === null) return '-';
  return number.toFixed(2) + '%';
}

function fmtCost(value) {
  const number = numberOrNull(value);
  if (number === null) return '-';
  if (number === 0) return '$0.00';
  const abs = Math.abs(number);
  const digits = abs >= 1 ? 2 : 4;
  return '$' + number.toLocaleString('en-US', {
    minimumFractionDigits: digits,
    maximumFractionDigits: digits,
  });
}

function fmtDur(value) {
  const number = numberOrNull(value);
  if (number === null) return '-';
  return Math.round(number).toLocaleString('en-US') + ' ms';
}

function pad2(number) {
  return String(number).padStart(2, '0');
}

function fmtTime(value) {
  const ms = toMs(value);
  if (ms === null) return '-';
  const d = new Date(ms);
  return d.getFullYear() + '/' + (d.getMonth() + 1) + '/' + d.getDate() + ' ' +
    pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
}

function fmtClock(value) {
  const ms = toMs(value);
  if (ms === null) return '-';
  const d = new Date(ms);
  return pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
}

function sameLocalDay(a, b) {
  return a.getFullYear() === b.getFullYear() &&
    a.getMonth() === b.getMonth() &&
    a.getDate() === b.getDate();
}

function fmtObserved(value) {
  const ms = toMs(value);
  if (ms === null) return '';
  const d = new Date(ms);
  const now = new Date();
  const time = pad2(d.getHours()) + ':' + pad2(d.getMinutes());
  if (sameLocalDay(d, now)) return time;
  if (d.getFullYear() === now.getFullYear()) {
    return (d.getMonth() + 1) + '/' + d.getDate() + ' ' + time;
  }
  return d.getFullYear() + '/' + (d.getMonth() + 1) + '/' + d.getDate() + ' ' + time;
}

function fmtReset(value, nowMs) {
  const ms = toMs(value);
  if (ms === null) return '';
  const d = new Date(ms);
  const now = new Date(nowMs || Date.now());
  const time = pad2(d.getHours()) + ':' + pad2(d.getMinutes());
  if (sameLocalDay(d, now)) return '今天 ' + time;
  if (d.getFullYear() === now.getFullYear()) {
    return (d.getMonth() + 1) + '月' + d.getDate() + '日 ' + time;
  }
  return d.getFullYear() + '年' + (d.getMonth() + 1) + '月' + d.getDate() + '日 ' + time;
}

function providerBadge(provider) {
  const key = Object.prototype.hasOwnProperty.call(PROVIDER_LABELS, provider) ? provider : 'other';
  return '<span class="provider-badge ' + key + '">' + esc(PROVIDER_LABELS[key]) + '</span>';
}

function accountBadge(accountId, label) {
  if (!accountId) return '';
  let tone = accountId === 'alt' ? ' alt' : accountId === 'main' ? '' : ' unknown';
  let style = '';
  if (tone === ' unknown' && accountId !== 'unknown') {
    const index = state.accounts.filter(function (account) {
      return !['main', 'alt', 'unknown'].includes(account.id);
    }).findIndex(function (account) { return account.id === accountId; });
    if (index >= 0) {
      const hue = [174, 339, 207, 99, 13, 306][index] ?? (index * 137.508) % 360;
      tone = ' extra';
      style = ' style="--account-hue:' + hue + '"';
    }
  }
  return '<span class="account-badge' + tone + '"' + style + '>' + esc(label || accountId) + '</span>';
}

function statusBadge(code) {
  const value = numberOrNull(code);
  if (value === null) return '-';
  const ok = value >= 200 && value < 300;
  return '<span class="status-badge ' + (ok ? 'ok' : 'err') + '">' + esc(value) + '</span>';
}

function quotaHeader(title, providerClass, options) {
  const opts = options || {};
  const plan = opts.plan ? '<span class="badge">' + esc(opts.plan) + '</span>' : '';
  const extraBadges = Array.isArray(opts.badges) ? opts.badges.join('') : '';
  const stale = opts.stale
    ? '<span class="badge warn" title="观测时间较早，等待数据源刷新">缓存</span>'
    : '';
  const refreshing = opts.refreshing ? '<span class="badge loading">刷新中</span>' : '';
  const observed = opts.observedAt
    ? '<span class="quota-time" title="' + esc(fmtTime(opts.observedAt)) + '">更新于 ' +
      esc(fmtObserved(opts.observedAt)) + '</span>'
    : '';
  return '<div class="quota-head">' +
    '<div class="quota-title"><span class="quota-mark ' + providerClass + '"></span><h3>' +
    esc(title) + '</h3>' + plan + extraBadges + '</div>' +
    '<div class="quota-meta">' + stale + refreshing + observed + '</div>' +
    '</div>';
}

function quotaSubParts(usedPercent, resetsAt, nowMs) {
  const parts = [];
  if (usedPercent !== null && usedPercent !== undefined) {
    parts.push({ className: 'quota-used', text: '已用 ' + fmtQuotaPercent(usedPercent) });
  }
  const reset = fmtReset(resetsAt, nowMs);
  if (reset) {
    parts.push({ className: 'quota-reset', text: reset + ' 重置' });
  }
  return parts;
}

function renderBarRow(label, remainingPercent, subParts) {
  const remaining = clampPercent(remainingPercent);
  const barClass = remaining <= 3 ? ' danger' : remaining <= 10 ? ' warn' : '';
  const subHtml = Array.isArray(subParts) && subParts.length
    ? subParts.map(function (part) {
      return '<span class="' + esc(part.className) + '">' + esc(part.text) + '</span>';
    }).join('<span class="quota-sep"> · </span>')
    : '';
  return '<div class="quota-row">' +
    '<div class="quota-values"><span class="label">' + esc(label) + '</span>' +
    '<span class="value">' + fmtQuotaPercent(remaining) + ' 剩余</span></div>' +
    '<div class="bar"><div class="bar-fill' + barClass + '" style="width:' +
    remaining.toFixed(2) + '%"></div></div>' +
    (subHtml ? '<div class="quota-sub">' + subHtml + '</div>' : '') +
    '</div>';
}

function renderCodexQuota(quota, nowMs) {
  const card = document.querySelector('[data-quota="codex"]');
  if (!card) return;
  const q = quota || {};
  const windows = Array.isArray(q.windows) ? q.windows : [];
  const plan = q.plan ? q.plan.charAt(0).toUpperCase() + q.plan.slice(1) : null;
  let html = quotaHeader('Codex', 'codex', {
    plan: plan,
    observedAt: q.observedAt,
    stale: q.stale,
  });
  if (windows.length) {
    html += '<div class="quota-body">' + windows.map(function (window) {
      return renderBarRow(
        window.label || '额度',
        window.remainingPercent,
        quotaSubParts(window.usedPercent, window.resetsAt, nowMs),
      );
    }).join('') + '</div>';
  } else {
    html += '<div class="quota-empty">' +
      esc(q.message || '暂无 Codex 额度窗口') + '</div>';
  }
  if (windows.length && q.stale && q.message) {
    html += '<div class="quota-note">' + esc(q.message) + '</div>';
  }
  card.innerHTML = html;
}

function claudeSourceBadge(source) {
  if (source === 'ccs-cache') {
    return '<span class="badge" title="来自 CC Switch 本地只读缓存">CCS 缓存</span>';
  }
  if (source === 'claude-cache') {
    return '<span class="badge" title="来自 ~/.claude.json 本地只读用量缓存">本地缓存</span>';
  }
  return '';
}

function renderClaudeAccountCard(account, quota, nowMs, multiAccount) {
  const q = quota || {};
  const windows = Array.isArray(account.windows) ? account.windows : [];
  const badges = [];
  if (multiAccount && account.active) {
    badges.push('<span class="badge live">当前</span>');
  }
  const sourceBadge = claudeSourceBadge(account.source);
  if (sourceBadge) badges.push(sourceBadge);
  const title = multiAccount
    ? 'Claude Code · ' + (account.label || account.id)
    : 'Claude Code';
  const stale = Boolean(account.stale || q.stale);
  let html = quotaHeader(title, 'claude', {
    plan: account.plan || null,
    badges: badges,
    observedAt: account.observedAt || q.observedAt,
    stale: stale,
  });
  if (windows.length) {
    html += '<div class="quota-body">' + windows.map(function (window) {
      return renderBarRow(
        window.label || window.id || '额度',
        window.remainingPercent,
        quotaSubParts(window.usedPercent, window.resetsAt, nowMs),
      );
    }).join('') + '</div>';
  } else {
    html += '<div class="quota-empty">' +
      esc(account.message || q.message || '使用 Claude Code 后自动读取本地额度缓存') + '</div>';
  }
  const note = account.message || q.message;
  if (windows.length && stale && note) {
    html += '<div class="quota-note">' + esc(note) + '</div>';
  }
  return html;
}

function renderClaudeQuota(quota, nowMs) {
  const grid = $('quotaGrid');
  if (!grid) return;
  const savedScroll = grid.scrollLeft;
  grid.querySelectorAll('article[data-quota="claude"]').forEach(function (card) {
    card.remove();
  });
  const q = quota || {};
  const accounts = Array.isArray(q.accounts) ? q.accounts : [];
  if (!q.configured || (!accounts.length && !q.message)) {
    grid.scrollLeft = savedScroll;
    return;
  }
  const codexCard = grid.querySelector('article[data-quota="codex"]');
  const anchor = codexCard ? codexCard.nextSibling : grid.firstChild;
  const fragment = document.createDocumentFragment();
  if (accounts.length) {
    const multi = accounts.length > 1;
    accounts.forEach(function (account) {
      const card = document.createElement('article');
      card.className = 'quota-card';
      card.dataset.quota = 'claude';
      if (account.id) card.dataset.claudeAccount = account.id;
      card.innerHTML = renderClaudeAccountCard(account, q, nowMs, multi);
      fragment.appendChild(card);
    });
  } else {
    const card = document.createElement('article');
    card.className = 'quota-card';
    card.dataset.quota = 'claude';
    let html = quotaHeader('Claude Code', 'claude', {
      observedAt: q.observedAt,
      stale: Boolean(q.stale),
    });
    html += '<div class="quota-empty">' +
      esc(q.message || '使用 Claude Code 后自动读取本地额度缓存') + '</div>';
    card.innerHTML = html;
    fragment.appendChild(card);
  }
  grid.insertBefore(fragment, anchor);
  grid.scrollLeft = savedScroll;
}

function renderDeepSeekQuota(quota) {
  const card = document.querySelector('[data-quota="deepseek"]');
  if (!card) return;
  const q = quota || {};
  const balances = Array.isArray(q.balances) ? q.balances : [];
  let html = quotaHeader('DeepSeek', 'deepseek', {
    observedAt: q.observedAt,
    stale: q.stale,
  });
  if (balances.length) {
    html += '<div class="quota-body"><div class="balance-list">' + balances.map(function (item) {
      return '<div class="balance-row">' +
        '<span class="balance-label">' + esc(item.label || 'API 余额') + '</span>' +
        '<span class="balance-value">' + esc(item.text || '-') + '</span>' +
        '</div>';
    }).join('') + '</div></div>';
  } else {
    html += '<div class="quota-empty">' +
      esc(q.message || '暂无 DeepSeek 余额') + '</div>';
  }
  if (balances.length && q.stale && q.message) {
    html += '<div class="quota-note">' + esc(q.message) + '</div>';
  }
  card.innerHTML = html;
}

function renderGroupsBody(groups, nowMs) {
  return '<div class="quota-body">' + groups.map(function (group) {
    const buckets = Array.isArray(group.buckets) ? group.buckets : [];
    return '<div class="quota-group">' +
      '<div class="quota-group-name">' + esc(group.name || '反重力') + '</div>' +
      buckets.map(function (bucket) {
        return renderBarRow(
          bucket.label || '额度',
          bucket.remainingPercent,
          quotaSubParts(bucket.usedPercent, bucket.resetsAt, nowMs),
        );
      }).join('') + '</div>';
  }).join('') + '</div>';
}

function renderAntigravitySingleCard(quota, nowMs) {
  const q = quota || {};
  const groups = Array.isArray(q.groups) ? q.groups : [];
  const refreshing = Boolean(q.refreshing || q.status === 'refreshing');
  let html = quotaHeader('反重力', 'antigravity', {
    observedAt: q.observedAt,
    stale: q.stale,
    refreshing: refreshing,
  });
  if (groups.length) {
    html += renderGroupsBody(groups, nowMs);
  } else {
    const message = refreshing
      ? '正在通过 agy 查询额度…'
      : (q.message || '尚未获取反重力额度');
    html += '<div class="quota-empty">' + esc(message) + '</div>';
  }
  if (groups.length && q.message && (q.stale || refreshing)) {
    html += '<div class="quota-note">' + esc(q.message) + '</div>';
  }
  return html;
}

function renderAntigravityAccountCard(account, quota, nowMs) {
  const q = quota || {};
  const badges = [];
  if (account.active) badges.push('<span class="badge live">当前</span>');
  if (account.source === 't3') {
    badges.push(account.stale
      ? '<span class="badge warn" title="T3 实时额度观测时间较早，等待下次刷新">T3 较旧</span>'
      : '<span class="badge live" title="按配置身份临时复制 T3 登录文件，通过官方 agy CLI 查询的实时额度">T3 实时</span>');
  } else if (account.message?.startsWith('T3 ')) {
    badges.push('<span class="badge warn" title="' + esc(account.message) + '">T3 刷新失败</span>');
  }
  if (account.source === 'manager') {
    badges.push('<span class="badge" title="来自 Antigravity Manager 的定时额度快照">AM</span>');
  }
  if (account.cached) {
    badges.push('<span class="badge warn" title="来自 CC Switch 上次记录">缓存</span>');
  }
  if (account.stale && account.source === 'manager') {
    badges.push('<span class="badge warn" title="观测时间较早，等待 Antigravity Manager 刷新">较旧</span>');
  }
  const refreshing = Boolean(account.refreshing || (account.active && q.refreshing));
  if (refreshing) badges.push('<span class="badge loading">刷新中</span>');
  const observed = account.observedAt
    ? '<span class="quota-time" title="' + esc(fmtTime(account.observedAt)) + '">更新于 ' +
      esc(fmtObserved(account.observedAt)) + '</span>'
    : '';
  let html = '<div class="quota-head">' +
    '<div class="quota-title"><span class="quota-mark antigravity"></span><h3>' +
    esc('反重力 · ' + (account.label || account.id)) + '</h3>' + badges.join('') + '</div>' +
    '<div class="quota-meta">' + observed + '</div></div>';
  const groups = Array.isArray(account.groups) ? account.groups : [];
  if (groups.length) {
    html += renderGroupsBody(groups, nowMs);
    if (account.message?.startsWith('T3 ')) {
      html += '<div class="quota-note">' + esc(account.message) + '</div>';
    }
  } else {
    const message = account.message || (refreshing ? '正在通过 agy 查询额度…' : '暂无额度数据');
    html += '<div class="quota-empty">' + esc(message) + '</div>';
  }
  return html;
}

function renderAntigravityQuota(quota, nowMs) {
  const grid = $('quotaGrid');
  if (!grid) return;
  const savedScroll = grid.scrollLeft;
  grid.querySelectorAll('article[data-quota="antigravity"]').forEach(function (card) {
    card.remove();
  });
  const q = quota || {};
  const accounts = Array.isArray(q.accounts) ? q.accounts : [];
  if (accounts.length) {
    const fragment = document.createDocumentFragment();
    accounts.forEach(function (account) {
      const card = document.createElement('article');
      card.className = 'quota-card';
      card.dataset.quota = 'antigravity';
      card.dataset.account = account.id;
      card.innerHTML = renderAntigravityAccountCard(account, q, nowMs);
      fragment.appendChild(card);
    });
    grid.appendChild(fragment);
  } else {
    const card = document.createElement('article');
    card.className = 'quota-card';
    card.dataset.quota = 'antigravity';
    card.innerHTML = renderAntigravitySingleCard(q, nowMs);
    grid.appendChild(card);
  }
  grid.scrollLeft = savedScroll;
}

function renderGeminiWebQuota(quota, nowMs) {
  const grid = $('quotaGrid');
  if (!grid) return;
  const savedScroll = grid.scrollLeft;
  grid.querySelectorAll('article[data-quota="gemini-web"]').forEach(function (card) {
    card.remove();
  });
  const q = quota || {};
  const accounts = Array.isArray(q.accounts) ? q.accounts : [];
  if (accounts.length) {
    const refreshing = Boolean(q.refreshing || accounts.some(function (account) {
      return account.refreshing;
    }));
    const stale = Boolean(q.stale || accounts.some(function (account) {
      return account.stale;
    }));
    let html = quotaHeader('Gemini 网页', 'gemini', {
      observedAt: q.observedAt,
      stale: stale,
      refreshing: refreshing,
    });
    html += '<div class="quota-body">' + accounts.map(function (account) {
      const windows = Array.isArray(account.windows) ? account.windows : [];
      const accountRefreshing = Boolean(account.refreshing || q.refreshing);
      const title = (account.label || account.id) + (account.plan ? ' · ' + account.plan : '');
      let group = '<div class="quota-group" data-gemini-account="' + esc(account.id) + '">' +
        '<div class="quota-group-name">' + esc(title) + '</div>';
      if (windows.length) {
        group += windows.map(function (window) {
          return renderBarRow(
            window.label || '额度',
            window.remainingPercent,
            quotaSubParts(window.usedPercent, window.resetsAt, nowMs),
          );
        }).join('');
      } else {
        const message = account.message || (accountRefreshing ? '正在查询 Gemini 网页额度…' : '尚未获取 Gemini 网页额度');
        group += '<div class="quota-empty">' + esc(message) + '</div>';
      }
      if (windows.length && account.message && (account.stale || accountRefreshing)) {
        group += '<div class="quota-note">' + esc(account.message) + '</div>';
      }
      return group + '</div>';
    }).join('') + '</div>';
    const card = document.createElement('article');
    card.className = 'quota-card';
    card.dataset.quota = 'gemini-web';
    card.dataset.account = 'gemini-web';
    card.innerHTML = html;
    grid.appendChild(card);
  }
  grid.scrollLeft = savedScroll;
}

function renderQuotas(quotas, nowMs) {
  const data = quotas || {};
  renderCodexQuota(data.codex, nowMs);
  renderClaudeQuota(data.claude, nowMs);
  renderDeepSeekQuota(data.deepseek);
  renderAntigravityQuota(data.antigravity, nowMs);
  renderGeminiWebQuota(data.geminiWeb, nowMs);
}

function renderAccountBar(quotas) {
  const bar = $('accountBar');
  if (!bar) return;
  const activeQuota = state.provider === 'antigravity'
    ? quotas?.antigravity
    : null;
  const accounts = Array.isArray(activeQuota?.accounts)
    ? activeQuota.accounts
    : [];
  state.accounts = accounts;
  if (state.provider !== 'antigravity' || accounts.length <= 1) {
    bar.hidden = true;
    return;
  }
  if (state.account !== 'all' && !accounts.some(function (account) {
    return account.id === state.account;
  })) {
    state.account = 'all';
  }
  const buttons = [
    '<button type="button" data-account="all" class="' +
      (state.account === 'all' ? 'active' : '') + '">全部账号</button>',
  ];
  accounts.forEach(function (account) {
    buttons.push(
      '<button type="button" data-account="' + esc(account.id) + '" class="' +
      (state.account === account.id ? 'active' : '') + '">' +
      esc(account.label || account.id) + '</button>',
    );
  });
  bar.innerHTML = buttons.join('');
  bar.hidden = false;
}

function renderSummary(summary) {
  const s = summary || {};
  const requests = numberOrNull(s.requests) || 0;
  const measured = numberOrNull(s.measuredRequests) || 0;
  const inputTokens = numberOrNull(s.inputTokens) || 0;
  const hitTokens = numberOrNull(s.hitTokens) || 0;
  const missTokens = numberOrNull(s.missTokens) || 0;
  const outputTokens = numberOrNull(s.outputTokens) || 0;
  const rate = numberOrNull(s.hitRate);

  $('sReq').textContent = fmtCompact(requests);
  $('sReqSub').textContent = requests > 0
    ? '有效计量 ' + fmtCompact(measured) + ' · 未计量 ' + fmtCompact(Math.max(0, requests - measured))
    : '当前时间范围';
  $('sInput').textContent = fmtCompact(inputTokens);
  $('sInputSub').textContent = inputTokens > 0
    ? '命中 ' + fmtCompact(hitTokens) + ' · 未命中 ' + fmtCompact(missTokens)
    : '命中 / 未命中';
  $('sOutput').textContent = fmtCompact(outputTokens);
  $('sOutputSub').textContent = '模型输出 Token';
  $('sRate').textContent = fmtRate(rate);
  $('sRateSub').textContent = rate === null
    ? '命中 / 总输入'
    : '命中 ' + fmtCompact(hitTokens) + ' / 输入 ' + fmtCompact(inputTokens);
  $('sCost').textContent = fmtCost(s.estimatedCostUsd);
  const unpriced = numberOrNull(s.unpricedRequests) || 0;
  $('sCostSub').textContent = s.estimatedCostUsd === null || s.estimatedCostUsd === undefined
    ? '暂无费用估算'
    : (unpriced > 0 ? '含 ' + fmtCompact(unpriced) + ' 条未定价' : '按模型价格估算');

  if (rate === null || inputTokens <= 0) {
    $('barHit').style.width = '0%';
    $('barMiss').style.width = '0%';
    $('lgHit').textContent = '-';
    $('lgMiss').textContent = '-';
    return;
  }
  const hitPct = clampPercent(rate);
  const missPct = Math.max(0, 100 - hitPct);
  $('barHit').style.width = hitPct.toFixed(2) + '%';
  $('barMiss').style.width = missPct.toFixed(2) + '%';
  $('lgHit').textContent = fmtRate(hitPct) + ' · ' + fmtCompact(hitTokens);
  $('lgMiss').textContent = fmtRate(missPct) + ' · ' + fmtCompact(missTokens);
}

function renderModels(models) {
  const rows = Array.isArray(models) ? models : [];
  const selectedAccount = state.provider === 'antigravity' && state.account !== 'all'
    ? state.accounts.find(function (account) { return account.id === state.account; })
    : null;
  $('modelHint').textContent = rows.length + ' 个模型';
  if (!rows.length) {
    $('modelBody').innerHTML = '';
    $('modelTableWrap').hidden = true;
    $('modelEmpty').hidden = false;
    return;
  }
  $('modelTableWrap').hidden = false;
  $('modelEmpty').hidden = true;
  $('modelBody').innerHTML = rows.map(function (model) {
    return '<tr>' +
      '<td>' + providerBadge(model.provider) +
      (selectedAccount ? accountBadge(selectedAccount.id, selectedAccount.label) : '') +
      '</td>' +
      '<td class="model">' + esc(model.model) + '</td>' +
      '<td class="num">' + fmtCompact(model.requests) + '</td>' +
      '<td class="num">' + fmtCompact(model.inputTokens) + '</td>' +
      '<td class="num hit">' + fmtCompact(model.hitTokens) + '</td>' +
      '<td class="num miss">' + fmtCompact(model.missTokens) + '</td>' +
      '<td class="num">' + fmtCompact(model.outputTokens) + '</td>' +
      '<td class="rate">' + fmtRate(model.hitRate) + '</td>' +
      '<td class="cost">' + fmtCost(model.estimatedCostUsd) + '</td>' +
      '</tr>';
  }).join('');
}

function renderPager(data) {
  const page = Number(data.page) || 1;
  const totalPages = Math.max(1, Number(data.totalPages) || 1);
  const total = Number(data.total) || 0;
  $('pagerInfo').textContent = '共 ' + total.toLocaleString('en-US') + ' 条 · 第 ' + page + ' / ' + totalPages + ' 页';

  const items = [];
  items.push('<button type="button" data-page="' + (page - 1) + '"' +
    (page <= 1 ? ' disabled' : '') + '>‹ 上一页</button>');
  const shown = {};
  function addPage(p) {
    if (p < 1 || p > totalPages || shown[p]) return;
    shown[p] = true;
    items.push('<button type="button" data-page="' + p + '"' +
      (p === page ? ' class="active"' : '') + '>' + p + '</button>');
  }
  addPage(1);
  if (totalPages <= 9) {
    for (let p = 2; p <= totalPages; p += 1) addPage(p);
  } else {
    const from = Math.max(2, page - 2);
    const to = Math.min(totalPages - 1, page + 2);
    if (from > 2) items.push('<span class="gap">…</span>');
    for (let p = from; p <= to; p += 1) addPage(p);
    if (to < totalPages - 1) items.push('<span class="gap">…</span>');
    addPage(totalPages);
  }
  items.push('<button type="button" data-page="' + (page + 1) + '"' +
    (page >= totalPages ? ' disabled' : '') + '>下一页 ›</button>');
  $('pagerBtns').innerHTML = items.join('');
  $('reqPager').hidden = false;
}

function renderRequests(data) {
  const payload = data || {};
  const rows = Array.isArray(payload.entries) ? payload.entries : [];
  const total = Number(payload.total) || 0;
  if (!total || !rows.length) {
    $('reqBody').innerHTML = '';
    $('reqHint').textContent = '0 条';
    $('reqTableWrap').hidden = true;
    $('reqEmpty').hidden = false;
    $('reqPager').hidden = true;
    return;
  }
  $('reqTableWrap').hidden = false;
  $('reqEmpty').hidden = true;
  $('reqHint').textContent = fmtCompact(total) + ' 条 · 第 ' + payload.page + ' / ' + payload.totalPages + ' 页';
  $('reqBody').innerHTML = rows.map(function (entry) {
    const inputTokens = numberOrNull(entry.inputTokens);
    const hitTokens = numberOrNull(entry.hitTokens);
    const rate = inputTokens !== null && hitTokens !== null && inputTokens > 0
      ? (hitTokens / inputTokens) * 100
      : null;
    return '<tr>' +
      '<td class="time">' + esc(fmtTime(entry.ts)) + '</td>' +
      '<td>' + providerBadge(entry.provider) +
      accountBadge(entry.accountId, entry.accountLabel) + '</td>' +
      '<td class="model">' + esc(entry.model) + '</td>' +
      '<td class="num">' + fmtCompact(entry.inputTokens) + '</td>' +
      '<td class="num hit">' + fmtCompact(entry.hitTokens) + '</td>' +
      '<td class="num miss">' + fmtCompact(entry.missTokens) + '</td>' +
      '<td class="num">' + fmtCompact(entry.outputTokens) + '</td>' +
      '<td class="rate">' + fmtRate(rate) + '</td>' +
      '<td class="dur">' + fmtDur(entry.durationMs) + '</td>' +
      '<td>' + statusBadge(entry.statusCode) + '</td>' +
      '</tr>';
  }).join('');
  renderPager(payload);
}

function renderSources(sources) {
  const items = Array.isArray(sources) ? sources : [];
  $('sourceStatus').innerHTML = items.map(function (source) {
    const status = Object.prototype.hasOwnProperty.call(SOURCE_STATUS_LABELS, source.status)
      ? source.status
      : 'unavailable';
    const time = source.updatedAt ? ' · ' + fmtObserved(source.updatedAt) : '';
    const message = source.message ? ' · ' + source.message : '';
    const title = (source.label || '') + (source.message ? ' ' + source.message : '') +
      (source.updatedAt ? ' ' + fmtTime(source.updatedAt) : '');
    return '<span class="source-chip ' + status + '" title="' + esc(title) + '"><i></i>' +
      esc(source.label || '数据源') + ' · ' + esc(SOURCE_STATUS_LABELS[status]) +
      esc(time) + esc(message) + '</span>';
  }).join('');
}

function render() {
  const dashboard = state.dashboard;
  if (!dashboard) return;
  const nowMs = Date.now();
  renderAccountBar(dashboard.quotas || {});
  renderQuotas(dashboard.quotas || {}, nowMs);
  renderSummary(dashboard.summary || {});
  renderModels(dashboard.models || []);
  renderRequests(state.requests || {});
  renderSources(dashboard.sources || []);
}

function setConnection(mode) {
  const led = $('connLed');
  const text = $('connText');
  const error = $('connErr');
  led.className = 'led ' + (mode === 'on' ? 'on' : mode === 'off' ? 'off' : 'pending');
  if (mode === 'on') {
    text.textContent = '本地服务正常';
    error.hidden = true;
  } else if (mode === 'off') {
    text.textContent = '';
    error.hidden = false;
  } else {
    text.textContent = '连接中…';
    error.hidden = true;
  }
}

function showToast(message, tone) {
  const toast = $('toast');
  if (!toast) return;
  toast.textContent = message;
  toast.className = 'toast' + (tone ? ' ' + tone : '');
  toast.hidden = false;
  if (state.toastTimer) clearTimeout(state.toastTimer);
  state.toastTimer = setTimeout(function () {
    toast.hidden = true;
  }, 3600);
}

function clearQuotaRetry() {
  if (state.quotaRetryTimer) {
    clearTimeout(state.quotaRetryTimer);
    state.quotaRetryTimer = null;
  }
}

function scheduleQuotaRetry(dashboard) {
  const quota = dashboard && dashboard.quotas ? dashboard.quotas.antigravity : null;
  const geminiWeb = dashboard && dashboard.quotas ? dashboard.quotas.geminiWeb : null;
  const geminiWebPending = Boolean(geminiWeb && (
    geminiWeb.refreshing
    || geminiWeb.status === 'refreshing'
    || geminiWeb.status === 'loading'
    || (Array.isArray(geminiWeb.accounts) && geminiWeb.accounts.some(function (account) {
      return account.refreshing || account.status === 'refreshing';
    }))
  ));
  const pending = Boolean(quota && (quota.refreshing || quota.status === 'refreshing' || quota.status === 'loading'))
    || geminiWebPending;
  if (!pending) {
    clearQuotaRetry();
    state.quotaRetryCount = 0;
    return;
  }
  if (state.quotaRetryTimer || state.quotaRetryCount >= 8) return;
  state.quotaRetryCount += 1;
  state.quotaRetryTimer = setTimeout(function () {
    state.quotaRetryTimer = null;
    if (!document.hidden) loadData('quota-retry');
  }, 2000);
}

async function loadData(reason) {
  if (state.controller) state.controller.abort();
  const controller = new AbortController();
  state.controller = controller;
  const seq = ++state.seq;

  const dashParams = new URLSearchParams({ range: state.range, provider: state.provider });
  const reqParams = new URLSearchParams({
    range: state.range,
    provider: state.provider,
    page: String(state.page),
    pageSize: String(state.pageSize),
  });
  if (state.provider === 'antigravity' && state.account !== 'all') {
    dashParams.set('account', state.account);
    reqParams.set('account', state.account);
  }

  try {
    const responses = await Promise.all([
      fetch('/api/dashboard?' + dashParams.toString(), {
        signal: controller.signal,
        cache: 'no-store',
      }),
      fetch('/api/requests?' + reqParams.toString(), {
        signal: controller.signal,
        cache: 'no-store',
      }),
    ]);
    if (!responses[0].ok || !responses[1].ok) {
      throw new Error('HTTP ' + (!responses[0].ok ? responses[0].status : responses[1].status));
    }
    const data = await Promise.all([responses[0].json(), responses[1].json()]);
    if (seq !== state.seq) return false;
    const dashboard = data[0];
    const requests = data[1];
    if (requests.totalPages >= 1 && state.page > requests.totalPages) {
      state.page = Math.max(1, requests.totalPages);
      if (state.controller === controller) state.controller = null;
      return await loadData('page-clamp');
    }
    state.dashboard = dashboard;
    state.requests = requests;
    setConnection('on');
    $('updated').textContent = '更新于 ' + fmtClock(dashboard.serverTime || Date.now());
    render();
    scheduleQuotaRetry(dashboard);
    return true;
  } catch (error) {
    if (error && error.name === 'AbortError') return false;
    if (seq === state.seq) {
      setConnection('off');
      $('updated').textContent = '';
    }
    return false;
  } finally {
    if (state.controller === controller) state.controller = null;
  }
}

function restartTimer() {
  if (state.timer) clearInterval(state.timer);
  state.timer = setInterval(function () {
    if (!document.hidden && !state.refreshing) loadData('poll');
  }, state.intervalMs);
}

async function forceRefresh() {
  if (state.refreshing) return;
  state.refreshing = true;
  state.quotaRetryCount = 0;
  clearQuotaRetry();
  const button = $('refreshBtn');
  button.disabled = true;
  button.classList.add('loading');
  button.textContent = '刷新中';
  try {
    const response = await fetch('/api/refresh', {
      method: 'POST',
      headers: { Accept: 'application/json' },
      cache: 'no-store',
    });
    let payload = null;
    try {
      payload = await response.json();
    } catch {
      payload = null;
    }
    if (!response.ok) {
      const errorMessage = payload && payload.error && payload.error.message
        ? payload.error.message
        : '刷新失败';
      throw new Error(errorMessage);
    }
    const loaded = await loadData('manual');
    if (!loaded) throw new Error('刷新后读取页面数据失败');
    showToast(payload.message || '额度和数据已刷新', payload.ok === false ? 'error' : 'ok');
  } catch (error) {
    showToast(error && error.message ? error.message : '刷新失败，请稍后重试', 'error');
  } finally {
    state.refreshing = false;
    button.disabled = false;
    button.classList.remove('loading');
    button.textContent = REFRESH_IDLE_LABEL;
  }
}

function setActive(containerId, attribute, value) {
  document.querySelectorAll('#' + containerId + ' button[' + attribute + ']').forEach(function (button) {
    button.classList.toggle('active', button.getAttribute(attribute) === value);
  });
}

document.querySelectorAll('#ranges button').forEach(function (button) {
  button.addEventListener('click', function () {
    state.range = button.dataset.range;
    state.page = 1;
    state.quotaRetryCount = 0;
    clearQuotaRetry();
    setActive('ranges', 'data-range', state.range);
    loadData('range');
  });
});

document.querySelectorAll('#providerBar button').forEach(function (button) {
  button.addEventListener('click', function () {
    state.provider = button.dataset.provider;
    state.account = 'all';
    state.accounts = [];
    state.page = 1;
    state.quotaRetryCount = 0;
    clearQuotaRetry();
    $('accountBar').hidden = true;
    $('accountBar').innerHTML = '';
    setActive('providerBar', 'data-provider', state.provider);
    loadData('provider');
  });
});

$('accountBar').addEventListener('click', function (event) {
  const button = event.target.closest('button[data-account]');
  if (!button) return;
  state.account = button.dataset.account;
  state.page = 1;
  setActive('accountBar', 'data-account', state.account);
  loadData('account');
});

$('pagerBtns').addEventListener('click', function (event) {
  const button = event.target.closest('button[data-page]');
  if (!button || button.disabled) return;
  state.page = Number(button.dataset.page);
  loadData('page');
});

$('pageSize').addEventListener('change', function (event) {
  state.pageSize = Number(event.target.value);
  state.page = 1;
  loadData('page-size');
});

$('interval').addEventListener('change', function (event) {
  state.intervalMs = Number(event.target.value);
  restartTimer();
});

$('refreshBtn').addEventListener('click', forceRefresh);

document.addEventListener('visibilitychange', function () {
  if (!document.hidden && !state.refreshing) loadData('visible');
});

setConnection('pending');
restartTimer();
loadData('init');
