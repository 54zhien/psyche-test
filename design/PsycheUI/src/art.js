// The browser replays the repository's vector poses. Canvas compositing keeps
// Atlas's negative spaces transparent even when he overlaps a glass surface.
function portrait(id, size = 46, activity = 'idle', still = false) {
  const px = Math.ceil(1.34 * size * 2.25)
  return `<span class="portrait" style="--size:${size}px" aria-hidden="true"><canvas
    data-face="${id}" data-pose="${activity}" width="${px}" height="${px}" ${still ? 'data-still' : ''}></canvas></span>`
}
function cluster(members, size = 46) {
  const side = size * (members.length > 2 ? .55 : .66)
  return `<span class="cluster" style="--size:${size}px;--separation:${Math.min(4, Math.max(2, side*.09))}px">
    ${members.slice(0, 3).map(id => portrait(id, side, 'idle', true)).join('')}</span>`
}
function applyMatrix(ctx, value) {
  for (const [, name, raw] of value.matchAll(/(\w+)\(([^)]*)\)/g)) {
    const [a, b, c, d, e, f] = raw.trim().split(/[, ]+/).map(Number)
    if (name === 'translate') ctx.translate(a, b || 0)
    if (name === 'matrix') ctx.transform(a, b, c, d, e, f)
    if (name === 'scale') ctx.scale(a, b ?? a)
    if (name === 'rotate') {
      if (b != null) ctx.translate(b, c)
      ctx.rotate(a * Math.PI / 180)
      if (b != null) ctx.translate(-b, -c)
    }
  }
}
function drawFace(node, elapsed) {
  const {face, pose} = node.dataset
  const duration = Olympus.duration(face, pose)
  const time = elapsed === null ? (pose === 'idle' ? 0 : duration * .4) :
    pose === 'thinking' && elapsed > 1.2 ? 1.2 + (elapsed - 1.2) % (duration - 1.2) :
    pose === 'wink' || pose === 'burst' ? Math.min(duration, elapsed) : elapsed % duration
  const markup = Olympus.render(face, pose, time)
  const ctx = node.getContext('2d')
  ctx.clearRect(0, 0, node.width, node.height)
  ctx.save()
  ctx.translate(node.width / 2, node.height / 2)
  ctx.scale(node.width / 316, node.width / 316)
  ctx.lineJoin = ctx.lineCap = 'round'
  ctx.fillStyle = Olympus.cast.find(x => x[0] === face)[4]
  for (const [, close, tag, raw] of markup.matchAll(/<(\/?)(\w+)\b([^>]*)>/g)) {
    if (close) { if (tag === 'g') ctx.restore(); continue }
    const a = Object.fromEntries(Array.from(raw.matchAll(/([\w:-]+)="([^"]*)"/g), x => [x[1], x[2]]))
    ctx.save()
    if (a.transform) applyMatrix(ctx, a.transform)
    if (a.opacity !== undefined) ctx.globalAlpha *= +a.opacity
    if (a.fill && a.fill !== 'none') ctx.fillStyle = a.fill
    if (tag === 'g') continue
    const path = new Path2D(a.d || '')
    if (tag === 'rect') path.roundRect(+a.x || 0, +a.y || 0, +a.width, +a.height, +a.rx || 0)
    if (tag === 'circle') path.arc(+a.cx || 0, +a.cy || 0, +a.r, 0, Math.PI*2)
    const cut = (a.stroke || a.fill) === 'transparent'
    if (cut) { ctx.globalCompositeOperation = 'destination-out'; ctx.fillStyle = '#000' }
    if (a.stroke) {
      ctx.strokeStyle = cut ? '#000' : a.stroke
      ctx.lineWidth = Number(a['stroke-width'])
      ctx.stroke(path)
    } else if (a.fill !== 'none') ctx.fill(path)
    ctx.restore()
  }
  ctx.restore()
}
const artClock = (() => {
  const visible = new Set()
  const started = new WeakMap()
  let ticket = 0, last = -Infinity
  const schedule = () => {
    if (!ticket && !document.hidden && visible.size && !reduceMotion()) ticket = requestAnimationFrame(tick)
  }
  const watch = new IntersectionObserver(entries => {
    for (const item of entries) {
      if (item.isIntersecting && item.target.isConnected) visible.add(item.target)
      else visible.delete(item.target)
    }
    schedule()
  })
  function tick(now) {
    ticket = 0
    if (document.hidden || reduceMotion()) return
    if (now-last >= 1000/30-1) {
      last = now
      for (const face of visible) {
        if (!face.isConnected) { visible.delete(face); continue }
        drawFace(face, (now - started.get(face))/1000)
      }
    }
    schedule()
  }
  document.addEventListener('visibilitychange', schedule)
  return function refresh() {
    watch.disconnect()
    visible.clear()
    const now = performance.now()
    for (const face of document.querySelectorAll('canvas[data-face]')) {
      const paused = reduceMotion() || face.hasAttribute('data-still')
      if (!started.has(face)) started.set(face, now)
      drawFace(face, paused ? null : (now-started.get(face))/1000)
      if (!paused) watch.observe(face)
    }
    for (const temple of document.querySelectorAll('canvas.temple')) drawTemple(temple)
  }
})()

// The same eight-column elevation as HomeTempleField. Coordinates are in
// façade units so the roof retains its pitch on every device width.
function facade(x, y) {
  const fade = (a,b,v) => { const t = Math.max(0, Math.min(1,(v-a)/(b-a))); return t*t*(3-2*t) }
  const near = (v,target,w) => 1-fade(0,w,Math.abs(v-target))
  if (y < 38.5) {
    const pitch = y - 5.5 - x*.194
    if (x >= 157 || pitch <= -2.1) return 0
    return Math.max(.95*near(pitch,0,2.2), .65*near(pitch,4.3,1.9), .53*near(y,36.6,1.9),
      (.15+.2*near(y,27+3.3*Math.sin(x*.21),8)+.07*Math.cos(x*.38+y*.13))*fade(4,9,pitch))
  }
  if (y < 68) {
    if (x >= 157) return 0
    if (y < 45) return Math.max(.18,.91*near(y,40,2.45),.63*near(y,44,1.9))
    if (x >= 153) return 0
    if (y < 56.5) {
      const phase = x < 116 ? x/21.1 : (x-105.5)/21.9
      const d = Math.abs(phase-Math.round(phase))*21.1
      return d < 4.9 ? .39+.3*near(d,3.4,1.7)+.29*near(d,0,1.5) : .13+.13*near(y,51.5,4.5)
    }
    return Math.max(.17,.77*near(y,57.6,2.1),.68*near(y,65.5,2.5))
  }
  if (y < 168) {
    const p = Math.max(0,(y-78)/90)
    const dx = x - (x < 42.2 ? 21.1 : x < 84.4 ? 63.3 : x < 125 ? 105.5 : 144.5) + (1-p)*.8
    const d = Math.abs(dx)
    if (y < 77.5) {
      if (y < 71.4 && d <= 12.4) return .82
      if (y < 75.4 && d < 11.9-(y-71.4)*.96) return .62
      return d < 8.5 ? .81 : 0
    }
    const radius = 7.35 + 2.1*p + .4*Math.sin(Math.PI*p)
    if (d < radius+.9) return Math.max(.79*near(d,radius-.45,1.85),
      (.39-.1*dx/radius+.14*Math.cos(dx*1.46))*(1-fade(radius-1,radius+.9,d)))
    return x>12 && x<114 ? .062+.08*near(x,15,2.4) : 0
  }
  return y < 184 && x < 155+.72*(y-168) ? Math.max(.66*near(y,169,2.4),.54*near(y,175,2.25),.4*near(y,181,2.2)) : 0
}
function seeded(start) {
  let seed = start
  return () => (seed = seed*16807 % 2147483647)/2147483647
}
const templeDots = (() => {
  const dots = [], rnd = seeded(729)
  for (let j=0; j<=107; j++) for (let i=-89; i<=89; i++) {
    const x = i*1.77, y = j*1.77
    const w = facade(Math.abs(x), y - 1.15*(x/155)**2)
    const a = w > .04 && rnd() < .54+w*.74 ? w*(.68+.32*rnd()) : rnd() < .04 ? .08+.15*rnd() : 0
    if (a) dots.push([156+x+(rnd()-.5)*.32, y+(rnd()-.5)*.32, .29+.37*Math.sqrt(w)+.1*rnd(), a, rnd()])
  }
  return dots
})()
function drawTemple(node, impulse = null) {
  if (!node.isConnected) return
  const dark = node.closest('[data-scheme]').dataset.scheme === 'dark'
  const ctx = node.getContext('2d')
  ctx.setTransform(node.width/312,0,0,node.height/188,0,0)
  ctx.clearRect(0,0,312,188)
  ctx.fillStyle = dark ? '#FFD46A' : '#C28A17'
  const age = impulse ? (performance.now()-impulse.start)/840 : 1
  for (const [x,y,r,alpha,s] of templeDots) {
    let dx = 0, dy = 0
    if (impulse && age < 1 && !reduceMotion()) {
      const d = Math.hypot(x-impulse.x,y-impulse.y)
      if (d < 55) {
        const a = age * (6.4 + 4.8*s)
        const distance = (1-d/55)**2 * a * Math.exp(1-a) * Math.min(1,(1-age)*4)
        dx = ((x-impulse.x)/Math.max(.1,d)*(7+8*s)+Math.cos(s*50)*3)*distance
        dy = ((y-impulse.y)/Math.max(.1,d)*(7+8*s)+Math.sin(s*50)*3)*distance
      }
    }
    ctx.globalAlpha = Math.min(1, alpha*(dark ? .94 : .8))
    ctx.beginPath(); ctx.arc(x+dx,y+dy,r,0,2*Math.PI); ctx.fill()
  }
  if (age<1 && node._tap === impulse && !reduceMotion()) requestAnimationFrame(() => drawTemple(node, impulse))
}
function touchTemple(canvas, event) {
  if (reduceMotion()) return
  const bounds = canvas.getBoundingClientRect()
  canvas._tap = {x: (event.clientX-bounds.left)*312/bounds.width, y: (event.clientY-bounds.top)*188/bounds.height, start: performance.now()}
  drawTemple(canvas, canvas._tap)
}


// An illustrative result for the sample travel conversation, not map data.
let sceneNo = 0
function riverArt() {
  const id = 'river'+(++sceneNo)
  const rnd = seeded(7792)
  const range = (n, fn) => Array.from({length:n},(_,i)=>fn(i)).join('')
  const windows = range(45,i=>`<rect x="${(i%15)*4+2}" y="${Math.floor(i/15)*5+2}" width="2.1" height="3.1" fill="${rnd()>.27?'#FFE1A2':'#AC6851'}"/>`)
  const eaves = (x,y,k) => `<g transform="translate(${x} ${y}) scale(${k})">
   <rect x="0" width="62" height="20" fill="#843F34"/>${windows}
   <path fill="#43394A" d="M-18-11Q-15-5-6-6Q12-8 26-19H36Q51-7 68-6Q78-5 80-11L78-4 68 2H-7L-16-4Z"/>
   <path fill="#E1AC77" d="M-16-8Q0-2 26-19H36Q61-3 78-8Q57-3 35-17H27Q4-3-16-8Z"/>
   <path d="M-7 2H69M-5 17H67" stroke="#50303B" stroke-width="3"/>
   <path d="M-7 14H69M-3 18H65" stroke="#F5BE77"/>
   <path d="M-10 13V17M-4 13V17M65 13V17M71 13V17" stroke="#3E3043" stroke-width="1.6"/></g>`
  const city = range(80,i=>{
    const h = 4+rnd()**2*23, x = i*6
    return `<rect x="${x}" y="${141-h}" width="${3+rnd()*8}" height="${h}" fill="${i%2?'#96787C':'#876D77'}"
       opacity="${.34+rnd()*.46}"/>`
  })
  return `<svg viewBox="0 0 480 218" class="river" role="img" aria-label="落日下的湘江、远山与江阁插画" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <linearGradient id="${id}s" x2="0" y2="1">
        <stop stop-color="#7088B2"/><stop offset=".29" stop-color="#CEADB2"/>
        <stop offset=".56" stop-color="#FFB179"/><stop offset="1" stop-color="#FFECAE"/>
      </linearGradient>
      <linearGradient id="${id}w" x2=".14" y2="1">
        <stop stop-color="#F3A981"/><stop offset=".35" stop-color="#BD8781"/><stop offset="1" stop-color="#506381"/>
      </linearGradient>
      <radialGradient id="${id}sun"><stop stop-color="#FFF9AF" stop-opacity=".95"/><stop offset="1" stop-color="#FFC458" stop-opacity="0"/></radialGradient>
      <filter id="${id}noise"><feTurbulence type="fractalNoise" baseFrequency=".88" numOctaves="3" stitchTiles="stitch"/></filter>
    </defs>
    <path d="M0 0H480V158H0Z" fill="url(#${id}s)"/>
    <circle cx="157" cy="99" r="97" fill="url(#${id}sun)"/>
    <g fill="#FFEACB" opacity=".53">
      <path d="M0 49Q43 48 55 41T137 39Q91 39 72 48L0 53ZM480 20Q422 28 380 22L250 36Q365 31 437 31L480 25Z"/>
      <path d="M0 62L94 56L36 63ZM183 70Q256 62 279 58L342 60L280 61Z"/>
    </g>
    <circle cx="157" cy="99" r="22" fill="#FFF3BF"/>
    <path fill="#C88A80" d="M0 99 20 101 46 93 63 98 78 95 109 113 126 116 147 115 168 119 198 109 218 102 225 105 254 98 296 80 343 91 379 80 445 63 480 78V145H0Z"/>
    <path fill="#AD7779" d="M0 110 35 102 59 110 67 107 91 118 111 118 161 130 257 114 297 107 308 109 368 88 393 97 480 65V147H0Z"/>
    ${city}
    <g fill="#615975" opacity=".92">
      <path d="M0 118H12V94H21V122H34V102H43V132H77V137H160V143H0ZM222 140V120H232V114H238V94L247 91V128H257V109H273V122H282V87H297V116H310V107H324V143Z"/>
      <path d="M284 87L289 75V65H290V75L296 87Z"/>
    </g>
    <path d="M0 139H480V218H0Z" fill="url(#${id}w)"/>
    ${range(135,i=>`<path d="M${(rnd()*492-14).toFixed(1)} ${(140+rnd()*78).toFixed(1)}h${(1+20*rnd()).toFixed(1)}" stroke="${i%2?'#FFB98D':'#43546E'}" opacity=".46"/>`)}
    ${range(72,i=>`<path d="M${(157+(rnd()-.55)*(19+i*.94)).toFixed(1)} ${141+i}h${(2+13*rnd()).toFixed(1)}" stroke="${i%3?'#FFC578':'#FFF5B3'}" stroke-width="${.6+rnd()}" opacity="${(1-i*.0107).toFixed(2)}"/>`)}
    <g stroke="#554653" fill="none"><path d="M-2 136Q110 132 281 138" stroke-width="3"/>
    ${range(8,i=>`<path d="M${i*40} 149v-14m0 6q20-9 40 0" stroke-width="2"/>`)}</g>
    <path d="M288 150Q328 139 379 138L401 118L480 107V166Z" fill="#574357"/>
    <path fill="#493747" d="M336 148 341 74 413 74 426 151Z"/>
    <path d="M379 32V49M377 40h4" stroke="#423246" stroke-width="2"/>
    ${eaves(346,119,1.09)}${eaves(349,100,.98)}${eaves(351,82,.90)}${eaves(354,65,.80)}
    <g fill="#29354A">${range(30,i=>`<circle cx="${304+6.5*i}" cy="${145-(i>16?(i-17)*2:0)-rnd()*10}" r="${3+9*rnd()}"/>`)}</g>
    <path d="M215 162Q329 141 480 147V218H419L367 193L381 181L256 167Z" fill="#37374A"/>
    <path d="M224 158Q332 140 480 148M262 165L379 179" stroke="#E49A5D" fill="none" stroke-width="2"/>
    ${range(22,i=>`<circle cx="${242+11*i}" cy="${155-9*Math.sin(i*.096)}" r="1.45" fill="#FFDF89"/>`)}
    <path d="M-5 183 33 180 58 188 90 183 150 218H0ZM326 218 378 193 409 192 437 164 480 173V218Z" fill="#202D42"/>
    ${range(30,i=>`<circle cx="${(i<16? i*7: 359+(i-16)*10)}" cy="${i<16 ? 184+i*1.64-rnd()*9 : 206-(i-16)*3.6-rnd()*8}" r="${4+11*rnd()}" fill="#263044"/>`)}
    <g stroke="#3E3544" fill="none" stroke-width="1.6" stroke-linecap="round">
      <path d="M66 69q6-2 8 2q1-5 7-7M95 58q5-1 7 3q3-4 8-3M117 69q3-1 5 2q1-3 4-3"/>
    </g>
    <rect width="480" height="218" filter="url(#${id}noise)" opacity=".09" style="mix-blend-mode:soft-light"/>
  </svg>`
}
