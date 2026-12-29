// Shared view primitives. Only constant templates are passed as body markup.
const q = (selector, root = document) => root.querySelector(selector)
const qa = (selector, root = document) => [...root.querySelectorAll(selector)]
const esc = value => String(value ?? '').replace(/[&<>"']/g, c =>
  ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]))
const copy = tokens.proposal.approval
const customIcons = {
  filter: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.04" stroke-linecap="round"><path d="M3.45 6.37h17.1M6.58 12h10.84M9.46 17.63h5.08"/></svg>',
  compare: '<svg viewBox="0 0 24 24" stroke="currentColor" stroke-width="1.7" fill="none"><circle cx="12" cy="12" r="9.25"/><path d="M12 2.75A9.25 9.25 0 0 1 12 21.25Z" stroke="none" fill="currentColor"/></svg>',
  signal: '<svg viewBox="0 0 20 14" fill="currentColor"><rect x="0" width="3.4" y="8.3" height="5.1" rx="1"/><rect x="5.1" width="3.4" y="5.8" height="7.6" rx="1"/><rect x="10.2" width="3.4" y="3.2" height="10.2" rx="1"/><rect x="15.3" width="3.4" y=".6" height="12.8" rx="1"/></svg>',
  wireless: '<svg viewBox="0 0 20 15" fill="currentColor"><path d="M.5 4Q10-4 19.5 4L17.1 6.6Q10 .5 2.9 6.6ZM4.1 8Q10 2.9 15.9 8L13.6 10.4Q10 7.3 6.4 10.4ZM7.55 11.9Q10 9.6 12.45 11.9L10 14.6Z"/></svg>',
  battery: '<svg viewBox="0 0 28 14" fill="currentColor"><rect x=".5" y="1" width="24.2" height="12" rx="3.65" fill="none" stroke="currentColor" opacity=".4"/><rect x="2.15" y="2.65" width="20.9" height="8.7" rx="2.15"/><path d="M26 5Q29 7 26 9Z" opacity=".55"/></svg>'
}
function icon(key, px = 22) {
  const glyph = assets.icons[key] || customIcons[key]
  if (!glyph) throw Error('Unknown Psyche icon ' + key)
  return `<i class="glyph" aria-hidden="true" style="--glyph:${px}px">${glyph}</i>`
}
function button(action, label, contents, cls = '', attrs = '') {
  return `<button type="button" class="${cls}" data-act="${esc(action)}" aria-label="${esc(label)}" ${attrs}>${contents}</button>`
}
function circle(action, label, glyph, extra = '', px = 22, attrs = '') {
  return button(action, label, icon(glyph,px), 'glass circle '+extra, attrs)
}
function pill(action, label, primary = false, attrs = '') {
  return button(action, label, `<span>${esc(label)}</span>`, 'glass action-pill'+(primary?' gold-interior':''), attrs)
}
function statusBar() {
  return `<div class="status" aria-hidden="true"><b>9:41</b><i class="island"></i>
    <div class="signals">${icon('signal',19)}${icon('wireless',17)}${icon('battery',27)}</div></div>`
}
function topBar(left, center, right, cls = '') {
  return `<div class="topbar ${cls}">${left}<div class="nav-title">${center}</div>${right}</div>`
}
const back = () => circle('back','返回','chevron_left','',24)
function searchField(kind, label, value = '') {
  return `<label class="search-line">${icon('search',20)}
    <input type="search" enterkeyhint="search" data-input="${kind}" autocomplete="off" autocapitalize="off"
      aria-label="${esc(label)}" value="${esc(value)}" placeholder="${esc(label)}"></label>`
}
function row(action, title, glyph, value = '', extra = '') {
  const content = `${glyph?`<span class="row-icon">${icon(glyph,21)}</span>`:''}
    <span class="row-name">${esc(title)}</span>
    ${value!=='' ? `<span class="row-value">${esc(value)}</span>` : ''}${icon('chevron_right',15)}`
  return button(action, [title,value].filter(Boolean).join('，'), content, 'table-row '+extra)
}
function toggle(action, label, on, glyph = '') {
  return button(action, label, `${glyph?`<span class="row-icon">${icon(glyph,21)}</span>`:''}
    <span class="row-name">${esc(label)}</span><span class="switch"><i></i></span>`,
    'table-row switch-row',`role="switch" aria-checked="${on}"`)
}
function section(heading, content, note = '') {
  return `<section class="row-section">${heading ? `<h3>${esc(heading)}</h3>`:''}
    <div class="row-content">${content}</div>${note ? `<p class="note">${esc(note)}</p>`:''}</section>`
}
function segments(options, action, active, label, cls = '') {
  return `<div class="segments ${cls}" role="group" aria-label="${esc(label)}">${options.map(([key, title, glyph]) =>
    button(action+':'+key, title, (glyph ? icon(glyph,17) : '')+`<span>${esc(title)}</span>`,
      'seg',`aria-pressed="${key===active}"`)).join('')}</div>`
}
function choice(action, text, selected, prefix = '', detail = '') {
  return button(action, text, `${prefix}<span class="choice-name">${esc(text)}
    ${detail ? `<small>${esc(detail)}</small>`:''}</span>
    <span class="chosen">${selected ? icon('check',17):''}</span>`,
  'table-row choice', `aria-pressed="${selected}"`)
}
function sheet(title, body, cls = '', primary = '', left = '') {
  const close = circle('close','关闭','x','sheet-close',20)
  return `<div class="veil" data-act="close"></div>
    <section class="glass panel ${cls}" role="dialog" aria-label="${esc(title)}" tabindex="-1">
      <div class="grab-zone" aria-hidden="true"><i></i></div>
      <div class="panel-head">${left || '<span></span>'}<h2>${esc(title)}</h2>${primary || close}</div>
      <div class="panel-body scroll">${body}</div>
    </section>`
}
function blank(title, description, glyph = 'search', action = '') {
  return `<div class="empty-state">${icon(glyph,34)}<b>${esc(title)}</b><p>${esc(description)}</p>${action}</div>`
}
function approval(outcome, compact = false, gallery = false) {
  const act = gallery ? 'sampleDecision:' : 'decision:'
  const tag = outcome === 'approved' ? 'circle_check' : outcome === 'denied' ? 'circle_x' : 'clock_alert'
  if (outcome !== 'pending') return `<div class="receipt ${outcome}" role="status">
    ${icon(tag,21)}<div><strong>${copy[outcome]}</strong><span>${outcome === 'approved' ?
      '仅本次日历请求有效' : '没有写入日历'}</span></div></div>`
  return `<div class="approval ${compact?'compact':'glass'}">
    <div class="approval-top">${portrait('asteria',34,'notify')}
      <div><b>小满</b><small>${copy.pending}</small></div>${icon('calendar_check',22)}</div>
    <div class="request-data"><b>将三站拍摄行程加入日历</b><span>周六 15:30 – 18:30 · 提前 20 分钟提醒</span></div>
    <div class="action-pair">${pill(act+'denied',copy.deny)}${pill(act+'approved',copy.allow,true)}</div>
  </div>`
}
function brandMark(id) {
  return `<img class="brand-mark mark-${id}" alt="" src="${assets.providers[id]}" draggable="false">`
}
function minorTitle(title, note = '') {
  return `<div class="minor-title"><b>${esc(title)}</b><span>${esc(note)}</span></div>`
}
