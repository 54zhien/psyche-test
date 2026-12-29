// Local-only review. State is shared by person and request, not by the sheet
// or the device from which an action happened. Reloading discards all edits.
const flags = new URLSearchParams(location.search || document.documentElement.dataset.start || '')
const oneOf = (s, choices, fallback) => choices.includes(s) ? s : fallback
const sceneKeys = Object.keys(scenes)
const osMotion = matchMedia('(prefers-reduced-motion: reduce)')
const compact = matchMedia('(max-width:1100px)')
const narrow = matchMedia('(max-width:760px)')
const fullApp = sceneKeys.includes(flags.get('app'))
const ui = {
  tab: fullApp?'screens':oneOf(flags.get('tab'),['screens','library','guide'],'screens'),
  chapter: oneOf(flags.get('section'),Object.keys(chapters),'basics'),
  guide: oneOf(flags.get('section'),Object.keys(sections),'foundation'),
  scheme: flags.get('scheme')==='dark'?'dark':'light',
  immersive:fullApp, bare:fullApp,
  split: flags.get('layout')==='split' && !fullApp,
  focus: fullApp || sceneKeys.includes(flags.get('scene')),
  scene: oneOf(flags.get('app')||flags.get('scene'),sceneKeys,'home'),
  solid: flags.get('solid')==='1', still: flags.get('still')==='1', prefs:false,
  font:oneOf(flags.get('size'),['1','1.12','1.25'],'1'),
  sample:'pending', pose:oneOf(flags.get('pose'),Olympus.modes.map(([id])=>id),'idle'),
  selected:oneOf(flags.get('avatar'),Olympus.cast.map(([id])=>id),'asteria'), sampleEffort:1, samplePro:3, sampleSix:5, sampleToggle:true,
  sampleTab:'regular', iconQuery:'', demoPanel:'closed', sampleInput:'', feedback:null
}
const reduceMotion = () => osMotion.matches || ui.still
const fontControl = () => segments([['1','标准'],['1.12','较大'],['1.25','大号']],'font',ui.font,'字号')
const scrollMemory = new Map()
let db, devices
function resetData() {
  db = {
    people:fixtures.map(([id,name,preview,time,status,pinned=false,members=null])=>({id,name,preview,time,status,pinned,members})),
    unread:new Set(['studio','iris']), outcome:'pending', logs:{}, drafts:{}, model:{},
    effort:{openAI:'中',anthropic:'开启',gemini:'中',qwen:'开启'},
    prefs:{haptic:true,face:false,end:true,links:true,library:true,attachments:true,extensions:true,stream:true,time:true,permission:true}
  }
  devices = Object.fromEntries(sceneKeys.map(id=>[id,{
    id,route:id==='models'?'chat':id,panels:id==='models'?['models']:[],history:[],
    person:'asteria',query:'',searching:false,filter:'all',modelQuery:'',voice:false,
    face:'',members:[],newName:''
  }]))
  devices.demo = {id:'demo',person:'sample',panels:[],modelQuery:'',newName:'',members:[],face:''}
  scrollMemory.clear()
}
function toolbar() {
  const tabItems = [['screens','界面预览'],['library','组件库'],['guide','设计规范']]
  const items = [['light','浅色','sun'],['dark','深色','moon'],...(ui.tab==='screens'?[['split','明暗对照','compare']]:[])]
  return `${button('overview','Psyche 设计系统首页',`<img alt="" src="${ui.scheme==='dark'?assets.darkLogo:assets.logo}"><span class="wordmark">Psyche</span><span class="project-title">设计系统</span>`,'brand')}
    <nav class="tabs" aria-label="设计系统">${tabItems.map(([key,label])=>
      button('tab:'+key,label,label,'',`aria-pressed="${ui.tab===key}"`)).join('')}</nav>
    <div class="tools"><div class="theme-choice" role="group" aria-label="外观">${items.map(([key,label,glyph])=>
      button('scheme:'+key,label,icon(glyph,18),'',`title="${label}" aria-pressed="${(ui.split && ui.tab==='screens'?'split':ui.scheme)===key}"`)).join('')}</div>
    <span class="tool-sep"></span>${button('prefs','预览选项',icon('sliders_horizontal',20),'tool',
      `title="预览选项" aria-expanded="${ui.prefs}" aria-pressed="${ui.prefs}"`)}</div>`
}
function popover() {
  return `<div class="dismiss-pop" data-act="prefs"></div>
   <section class="preferences" role="dialog" aria-label="预览选项">
    <h3>预览选项</h3>${minorTitle('字号', Math.round(Number(ui.font)*100)+'%')}${fontControl()}
    ${section('',toggle('motion','减弱动态效果',reduceMotion())+toggle('solid','降低透明度',ui.solid))}
    <p class="note">${osMotion.matches?'当前系统已设置减弱动态效果。':''}演示数据只保留在这个页面，刷新即可恢复。</p>
    ${button('reset','重置演示',icon('rotate_ccw',17)+'重置演示','reset')}</section>`
}
function device(id, scheme, label) {
  const d = devices[id]
  const title = ui.split ? `<div class="device-title">${label}</div>` :
    button(ui.focus?'overview':'zoom:'+id, (ui.focus?'返回总览':'放大')+label,
      label+icon(ui.focus?'minimize':'maximize',15),'device-title')
  return `<section class="specimen" aria-label="${label}样板"><div class="frame"><div class="phone">
    <div class="display" data-device="${id}" data-scheme="${scheme}" data-state="${d.route}-${d.person}" data-layer="${d.panels.at(-1)||''}">
      ${screen(d,scheme)}</div></div></div>${title}</section>`
}
function singleScene() { return ui.focus || ui.split || compact.matches }
function workspace() {
  const single = singleScene()
  if (ui.immersive) {
    const exit = ui.bare?'':button('leave','返回样板',icon('chevron_left',17)+'返回样板','exit-preview')
    return `<section class="workspace">${exit}<div class="devices">${device(ui.scene,ui.scheme,scenes[ui.scene])}</div></section>`
  }
  const nav = !single ? '' : `<nav class="scene-nav" aria-label="切换样板">
    ${!compact.matches?button('overview','四屏总览',icon('grid_2x2',18),'tool','title="四屏总览"'):''}
    ${segments(Object.entries(scenes),'scene',ui.scene,'样板')}</nav>`
  const boards = ui.split ? device(ui.scene,'light','浅色')+device(ui.scene,'dark','深色') :
    (single?[ui.scene]:sceneKeys).map(id=>device(id,ui.scheme,scenes[id])).join('')
  const stage = !single || ui.split ? `${nav}<div class="devices">${boards}</div>` :
    `<div class="detail-view">${nav}<div class="devices">${boards}</div>${inspector(devices[ui.scene])}</div>`
  return `<section class="workspace ${ui.split?'split':''}">${stage}
    <div class="board-foot">
      <span class="hint">${ui.split?'两侧共用同一份演示数据':'可直接操作界面，数据仅在本地模拟'}</span>
      <span class="separator hint"></span>
      ${button('reset','重置演示',icon('rotate_ccw',15)+'重置演示')}
      ${button('immersive','沉浸预览',icon('smartphone',16)+'沉浸预览','text-action')}
    </div></section>`
}
function sizeBoard() {
  const group = q('.devices')
  if (!group || ui.immersive) return
  const n = group.children.length
  const width = group.clientWidth, gap = Math.max(12,Math.min(50,width*(n===4?.021:.038)))
  const pad = (narrow.matches?12:width*(n===4?.029:.045))
  const caption = n===1 ? 0 : narrow.matches ? 42 : innerHeight<=790?48:67
  const available = (width-2*pad-gap*(n-1))/n
  const height = Math.max(285,group.clientHeight-caption-(narrow.matches?14:24))
  const scale = Math.min(available/407,height/866,n===4?1.18:1.28)
  group.style.setProperty('--gap',gap+'px')
  group.style.setProperty('--zoom',String(Math.max(.18,scale)))
}
function scrollKey(el) {
  const d = el.closest('.display')
  if (!d) return null
  const key = el.classList[0]
  return d.dataset.device+':'+d.dataset.state+':'+key+':'+(el.closest('.panel')?d.dataset.layer:'')
}
function rememberScroll() {
  for (const el of qa('.display .scroll')) {
    const pinned = el.classList.contains('conversation') && el.scrollHeight-el.scrollTop-el.clientHeight<16
    scrollMemory.set(scrollKey(el),pinned?'latest':el.scrollTop)
  }
}
function growField(field) {
  field.style.height='auto'
  field.style.height=Math.min(110, Math.max(44,field.scrollHeight))+'px'
  field.closest('.composer').classList.toggle('ready',!!field.value.trim())
}
function show(options={}) {
  rememberScroll()
  const a = document.activeElement
  const active = a?.dataset?.act, area = a?.closest('.display')
  const bringBack = a?.matches(':focus-visible')
  const previousY = scrollY
  const html = document.documentElement
  html.dataset.scheme = ui.scheme
  html.dataset.motion = reduceMotion()?'reduce':'normal'
  html.dataset.solid = String(ui.solid)
  html.style.setProperty('--font-scale',ui.font)
  html.style.setProperty('--rim',tokens.proposal.glass.clearRimPt+'px')
  document.body.classList.toggle('stage-mode',ui.tab==='screens')
  document.body.classList.toggle('fullscreen',ui.immersive && ui.tab==='screens')
  q('#bar').innerHTML=toolbar()
  q('#main').innerHTML=ui.tab==='screens'?workspace():ui.tab==='library'?library():guide()
  q('#popover').innerHTML=ui.prefs?popover():''
  q('#main').inert=ui.prefs
  q('#bar').inert=ui.prefs
  const directory=q('.contents')
  if (directory && directory.scrollWidth>directory.clientWidth) {
    const item=q('[aria-pressed="true"]',directory)
    directory.scrollLeft=item.offsetLeft+(item.offsetWidth-directory.clientWidth)/2
  }
  sizeBoard()
  qa('.composer textarea').forEach(growField)
  for (const el of qa('.display .scroll')) {
    const id=el.closest('.display').dataset.device
    const saved=options.reset?undefined:scrollMemory.get(scrollKey(el))
    if (el.classList.contains('conversation') && (options.latest===devices[id].person || saved==='latest' || saved===undefined)) {
      el.scrollTop=el.scrollHeight
    } else el.scrollTop=saved||0
  }
  if (options.open) qa(`[data-device="${options.open}"] .panel`).forEach(el=>el.classList.add('fresh'))
  if (options.top) window.scrollTo(0,0)
  else if (ui.tab!=='screens') window.scrollTo(0,previousY)
  if (ui.prefs || bringBack) {
    const scope=area?q(`.display[data-device="${area.dataset.device}"][data-scheme="${area.dataset.scheme}"]`):document
    const layer=scope?.querySelector(':scope .panel, :scope .menu')
    const original=qa('button[data-act]',scope||document).find(b=>b.dataset.act===active && !b.closest('[inert]'))
    const target=ui.prefs ? original || q('.preferences button') : options.open && layer ? layer : original
    target?.focus({preventScroll:true})
  }
  artClock()
  effortArt.refresh()
}
function toast(text, id) {
  q('#announce').textContent=text
  const hosts = id ? qa(`[data-device="${id}"]`) : [document.body]
  for (const host of hosts) {
    q(':scope>.toast',host)?.remove()
    const label=document.createElement('div')
    label.textContent=text; label.className='toast glass'; label.setAttribute('aria-hidden','true')
    host.append(label)
    setTimeout(()=>label.remove(),1900)
  }
}
function openPanel(d, key) {
  const prev=d.panels.at(-1)
  if (['create','filter','chatMenu'].includes(prev)) d.panels.pop()
  if (key==='models') d.modelQuery=''
  if (key==='newBot'||key==='newGroup') {
    d.newName=''; d.members=[]
    d.face=Olympus.cast.find(([id])=>!person(id))?.[0]
    if (!d.face && key==='newBot') {
      show(); toast('演示中的头像都已使用',d.id); return
    }
  }
  d.panels.push(key)
  show({open:d.id})
}
function navigate(d, route, id) {
  d.history.push({route:d.route,person:d.person})
  d.panels=[]
  d.voice=false
  d.route=route
  if (id) { d.person=id; db.unread.delete(id) }
  show()
}
function demoReply(d, answerChoice) {
  const id = d.person
  const message=(answerChoice || db.drafts[id] || '').trim()
  if (!message) return
  const answering=id==='thetis' && person(id).status==='waiting'
  const log=db.logs[id]??=[]
  log.push({text:message,mine:true})
  if (answering) person(id).status='idle'
  const answer=answering?(answerChoice?'好，周日就在'+answerChoice+'集合。':'收到，我会按你的回复安排集合地点。'):
    message.includes('图片')?'可以试试把拍摄机位再往江边移一点，留出水面的反光。':
    message.includes('文件')?'示例文件已附在这条消息里。':
    /路线|行程|江阁|日落/.test(message)?'我会把最后一站留给江边。路上想多停一会儿，也可以从第二站直接去江阁。':
    '这是一条本地示例回复，你的消息没有发给模型。'
  log.push({text:answer,mine:false})
  if (!answerChoice) db.drafts[id]=''
  const field=document.activeElement
  const scheme=field.closest('.display')?.dataset.scheme
  show({latest:id})
  if (field.dataset.input==='draft') {
    q(`[data-device="${d.id}"][data-scheme="${scheme}"] [data-input="draft"]`)?.focus({preventScroll:true})
  }
}
function createPerson(d,group) {
  const name=d.newName.trim()
  if (!name || (group && d.members.length<2)) return
  const id=group?'localgroup'+db.people.length:d.face
  if (person(id)) return
  db.people.unshift({id,name,created:true,preview:'还没有消息',time:'刚刚',status:'idle',pinned:false,members:group?d.members.slice():null})
  d.filter='all'; d.query=''; d.searching=false
  navigate(d,'chat',id)
}
function setEffort(d,index) {
  const m=modelFor(d.person)
  if (m.levels[index]) db.effort[m.id]=m.levels[index]
}
function handle(action, d, trigger) {
  const [key,value] = action.split(':')
  if (d===devices.demo && (key==='close'||key==='addBot')) {
    ui.demoPanel='closed'
    d.panels=[]
    show()
    if (key==='addBot') toast('已完成创建演示')
    return
  }
  if (!d && ui.tab==='library' && (key==='chat'||key==='open')) {
    ui.tab='screens'; ui.scene='chat'; ui.focus=true
    d=devices.chat
    d.route='chat'; d.person='asteria'; d.panels=[]
  }
  switch (key) {
    case 'tab': ui.prefs=false; ui.immersive=false; ui.tab=value; show({top:true}); return
    case 'overview': ui.tab='screens'; ui.split=false; ui.focus=false; ui.scene='home'; ui.prefs=false; show({top:true}); return
    case 'zoom': case 'scene': ui.scene=value; ui.focus=true; break
    case 'scheme':
      ui.split=value==='split'
      if (!ui.split) ui.scheme=value
      break
    case 'motion':
      if (osMotion.matches) { toast('系统已开启减弱动态效果'); return }
      ui.still=!ui.still; break
    case 'solid': ui.solid=!ui.solid; break
    case 'font': ui.font=value; break
    case 'prefs': ui.prefs=!ui.prefs; break
    case 'reset':
      resetData()
      Object.assign(ui,{prefs:false,pose:'idle',sample:'pending',sampleEffort:1,samplePro:3,sampleSix:5,sampleTab:'regular',
        sampleToggle:true,sampleInput:'',draft:'',lastSent:'',selected:'asteria',iconQuery:'',demoPanel:'closed',feedback:null})
      show({reset:true}); toast('演示已重置'); return
    case 'immersive': ui.immersive=true; ui.bare=false; break
    case 'leave': ui.immersive=false; break
    case 'back':
      d.panels=[]; d.voice=false
      Object.assign(d,d.history.pop()||{route:'home',person:'asteria'})
      break
    case 'goto': navigate(d,value); return
    case 'chat': navigate(d,'chat',value); return
    case 'close': d.panels.pop(); break
    case 'open': openPanel(d,value); return
    case 'filter': d.filter=value; d.panels=[]; break
    case 'clear-search': d.searching=false; d.query=''; break
    case 'decision':
      if (db.outcome!=='pending') return
      db.outcome=value
      show()
      toast(copy[value],d.id)
      return
    case 'selectModel':
      db.model[d.person]=value; show(); toast('已选用 '+modelFor(d.person).name,d.id); return
    case 'effort': setEffort(d, Number(value)); break
    case 'voice': d.voice=true; break
    case 'voiceCancel': d.voice=false; break
    case 'voiceUse':
      db.drafts[d.person]='这条路线还有哪些地方适合拍照？'; d.voice=false; break
    case 'draft':
      db.drafts[d.person]=(db.drafts[d.person]||'')+(value==='photo'?'[示例图片 · 日落] ':'[示例文件 · 行程表] ')
      d.panels=[]; break
    case 'answer': demoReply(d,value); return
    case 'send': demoReply(d); return
    case 'pref': db.prefs[value]=!db.prefs[value]; break
    case 'pin': {
      const p=person(d.person)
      p.pinned=!p.pinned
      if (d.panels.at(-1)==='chatMenu') d.panels.pop()
      show(); toast(p.pinned?'已置顶':'已取消置顶',d.id); return
    }
    case 'member': d.members=d.members.includes(value)?d.members.filter(id=>id!==value):[...d.members,value]; break
    case 'face': d.face=value; break
    case 'addGroup': case 'addBot': createPerson(d,key==='addGroup'); return
    case 'retry':
      person(d.person).status='idle'; person(d.person).preview='示例文件已重新导入。'
      show(); toast('已重新导入示例文件',d.id); return
    default: libraryAction(key,value,trigger); return
  }
  show()
}
const deviceOf = el => devices[el.closest('.display')?.dataset.device]
document.addEventListener('click', event=>{
  const el = event.target
  if (el.matches('canvas.temple')) { touchTemple(el,event); return }
  const trigger=el.closest('[data-act]')
  if (!trigger || trigger.disabled) return
  const d=deviceOf(trigger)
  if (d && d!==devices.demo) ui.scene=d.id
  handle(trigger.dataset.act, d, trigger)
})
function updateSearch(field) {
  const d=deviceOf(field)
  const base=field.closest('.display')
  if (field.dataset.input==='home') {
    d.query=field.value
    d.searching=true
    q('.home-list',base).innerHTML=homeRows(d)
    q('.home-scroll',base).scrollTop=0
    q('.home',base).classList.add('searching')
    artClock()
  } else {
    d.modelQuery=field.value
    q('.model-list',base).innerHTML=modelRows(d)
    q('.model-list',base).scrollTop=0
  }
}
document.addEventListener('focusin',event=>{
  const d=deviceOf(event.target)
  if (d && d!==devices.demo) ui.scene=d.id
  if (event.target.matches('[data-input="home"]') && !d.searching) {
    const fields=ui.split?qa('[data-input="home"]'):[event.target]
    fields.forEach(updateSearch)
  }
})
document.addEventListener('input', event=>{
  const el=event.target, d=deviceOf(el)
  const key=el.dataset.input
  if (!key) return
  if (key==='home' || key==='model') {
    updateSearch(el)
    if (ui.split) qa(`[data-input="${key}"]`).forEach(other=>{
      if (el!==other) { other.value=el.value; updateSearch(other) }
    })
  } else if (key==='draft') {
    db.drafts[d.person]=el.value
    for (const field of qa('[data-input="draft"]')) {
      if (deviceOf(field).person!==d.person) continue
      if (field!==el) field.value=el.value
      growField(field)
    }
  } else if (key==='newName') {
    d.newName=el.value
    for (const form of qa('.creator')) {
      if (deviceOf(form)!==d) continue
      const field=q('[data-input="newName"]',form)
      if (field!==el) field.value=el.value
      q('.create-submit button',form).disabled= !d.newName.trim() || (d.panels.at(-1)==='newGroup' && d.members.length<2)
    }
  } else if (key==='effort' || Object.hasOwn(effortSamples,key)) {
    const index=Number(el.value)
    const m=key==='effort'?modelFor(d.person):effortSamples[key]
    if (key==='effort') setEffort(d,index)
    else ui[key]=index
    for (const field of qa(`[data-input="${key}"]`)) {
      if (d && modelFor(deviceOf(field).person)!==m) continue
      const parent=field.closest('.effort-control')
      field.value=String(index); field.setAttribute('aria-valuetext',m.levels[index])
      q('.minor-title span',parent).textContent=m.levels[index]
      effortArt.select(field,index)
      qa('.stops button',parent).forEach((b,i)=>b.setAttribute('aria-pressed',String(i===index)))
    }
  } else libraryInput(el)
})
document.addEventListener('keydown', event=>{
  const el=event.target, d=deviceOf(el) || (ui.tab==='screens'?devices[ui.scene]:null)
  if (event.isComposing || event.keyCode===229) return
  if (event.key==='Enter' && !event.shiftKey && el.dataset.input==='draft') {
    event.preventDefault(); demoReply(d); return
  }
  if (event.key==='Enter' && !event.shiftKey && el.dataset.input==='sampleDraft') {
    event.preventDefault(); libraryAction('sampleSend'); return
  }
  if (event.key==='Escape') {
    if (ui.prefs) { ui.prefs=false; show(); q('[data-act="prefs"]')?.focus(); return }
    if (ui.tab==='library' && ui.demoPanel!=='closed') {handle('close',devices.demo);return}
    if (ui.tab!=='screens') return
    if (d?.panels.length) { handle('close',d); return }
    if (d?.searching) { handle('clear-search',d); return }
    if (d?.voice) { handle('voiceCancel',d); return }
    if (ui.immersive) { handle('leave'); return }
    if (ui.focus || ui.split) { ui.focus=false; ui.split=false; show() }
  }
  if (event.key==='Tab' && ui.prefs) {
    const buttons=qa('#popover button:not(:disabled)')
    if (event.shiftKey && el===buttons[0]) {event.preventDefault();buttons.at(-1).focus()}
    else if (!event.shiftKey && el===buttons.at(-1)) {event.preventDefault();buttons[0].focus()}
  }
})
// Keep the two appearance variants on the same paragraph while scrolling.
document.addEventListener('scroll',event=>{
  const el=event.target
  if (!ui.split || !el.classList?.contains('scroll') || !el.closest('.display')) return
  for (const other of qa('.display .scroll')) {
    if (other!==el && scrollKey(other)===scrollKey(el) && Math.abs(other.scrollTop-el.scrollTop)>.9) other.scrollTop=el.scrollTop
  }
},true)
document.addEventListener('pointerdown', event=>{
  const handleNode=event.target.closest('.grab-zone')
  if (!handleNode || event.button!==0) return
  const panel=handleNode.closest('.panel'), d=deviceOf(panel)
  const zoom=panel.getBoundingClientRect().width/panel.offsetWidth
  const start=event.clientY
  let drag=0
  handleNode.setPointerCapture(event.pointerId)
  panel.classList.remove('fresh')
  panel.classList.add('dragging')
  handleNode.onpointermove=e=>{
    drag=Math.max(0,(e.clientY-start)/zoom)
    panel.style.transform=`translateY(${drag}px)`
  }
  handleNode.onlostpointercapture=e=>{
    handleNode.onpointermove=handleNode.onlostpointercapture=null
    if (drag>Math.min(110,panel.offsetHeight*.25)) {
      if (d) handle('close',d)
      else {ui.demoPanel='closed';show()}
    } else {
      panel.classList.remove('dragging')
      panel.style.transition='transform .22s var(--ease)'
      panel.style.transform=''
    }
  }
})
window.addEventListener('resize',sizeBoard)
compact.addEventListener('change',()=>show())
narrow.addEventListener('change',()=>show())
osMotion.addEventListener('change',()=>show())
resetData()
show()
