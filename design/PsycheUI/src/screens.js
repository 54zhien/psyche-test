// Fictional sample conversations and model labels. Nothing leaves this file.
const scenes = {home:'首页', chat:'对话', models:'悬浮面板', settings:'设置'}
const filters = {all:'全部会话', waiting:'待处理', working:'工作中', error:'需要关注', scheduled:'定时任务', idle:'空闲'}
const fixtures = [
  ['psyche','Psyche','随时可以开始新的对话。','09:40','idle',true],
  ['atlas','Atlas','收到了，下一次我会沿用这个构图。','09:12','idle',true],
  ['gaia','小芽','周日早上九点提醒你浇水。','昨天','idle',true],
  ['callisto','栗子','已经按日期整理好了。','昨天','idle',true],
  ['asteria','小满','等待授权 · 添加日历行程','09:40','waiting'],
  ['studio','灵感小组','阿澈正在整理分镜','09:36','working',false,['iris','persephone','nyx']],
  ['orpheus','阿七','把喜欢的几首放在了歌单开头。','09:21','idle'],
  ['iris','阿澈','正在分析图片…','09:08','working'],
  ['eros','晚安电台','今晚想听个什么故事？','昨天','idle'],
  ['trip','旅行搭子','小芽：记得带备用电池。','昨天','idle',false,['gaia','helios']],
  ['nephele','云朵','明早八点给你发一份简报。','周二','scheduled'],
  ['hestia','炉火','上次导入没有完成，点按查看。','周二','error'],
  ['thetis','小鱼','周日拍照在哪儿集合？','周一','waiting']
]
const models = [
  {id:'openAI', name:'GPT-5', provider:'OpenAI', levels:['低','中','高']},
  {id:'anthropic', name:'Claude Sonnet 4', provider:'Anthropic', toggle:true, levels:['关闭','开启']},
  {id:'gemini', name:'Gemini 2.5 Pro', provider:'Google', levels:['低','中','高','极高']},
  {id:'deepSeek', name:'DeepSeek V3', provider:'DeepSeek', levels:[]},
  {id:'qwen', name:'Qwen3', provider:'通义千问', toggle:true, levels:['关闭','开启']},
  {id:'moonshot', name:'Kimi K2', provider:'Moonshot AI', levels:[]}
]
function person(id) { return db.people.find(p=>p.id===id) }
function modelFor(id) { return models.find(m=>m.id===db.model[id]) || models[0] }
function faceFor(p,size,pose) { return p.members ? cluster(p.members,size) : portrait(p.id,size,pose) }
function statusOf(p) {
  if (p.id==='asteria' && db.outcome!=='pending') return 'idle'
  return p.status
}
function lastLine(p) {
  if (p.id==='asteria' && db.outcome==='pending') return p.preview
  if (p.id==='thetis' && p.status==='waiting') return '等你回复 · '+p.preview
  if (db.logs[p.id]?.length) return db.logs[p.id].at(-1).text
  if (p.id==='asteria') return copy[db.outcome]
  return p.preview
}
function homeRows(d) {
  const query = d.query.toLowerCase().trim()
  const inFilter = p => d.filter==='all' || statusOf(p)===d.filter
  const roster = db.people.filter(p=> d.searching || query
    ? [p.name,lastLine(p)].some(str=>str.toLowerCase().includes(query))
    : !p.pinned && inFilter(p))
  const pinned = db.people.filter(p=>p.pinned)
  const stars = d.searching || query || !pinned.length ? '' : `<div class="star-strip">${pinned.map(p=>
    button('chat:'+p.id,p.name,`${faceFor(p,64,'idle')}<span>${esc(p.name)}</span>`,'pinned')).join('')}</div>`
  const rows = roster.map(rosterRow).join('')
  return (stars + rows) || blank(query?'没有匹配的会话':'暂时没有这类会话',
    query?'试试 Bot 名称或消息里的词。':'更换筛选条件，看看其他会话。','search',
    query ? pill('clear-search','清空搜索') : pill('filter:all','查看全部'))
}
function rosterRow(p) {
    const status = statusOf(p)
    const pose = {working:'wide',waiting:'notify',scheduled:'sleep',error:'alert'}[status] || 'idle'
    const preview = lastLine(p)
    const badge = status==='waiting' ? icon(p.id==='thetis'?'message_square':'shield_check',15) : status==='scheduled' ? icon('clock',14)
      : status==='error' ? icon('circle_alert',14) : ''
    return button('chat:'+p.id, p.name+(db.unread.has(p.id)?'，未读':'')+'，'+preview, `<span class="roster-avatar">${faceFor(p,46,pose)}
        ${db.unread.has(p.id) ? '<i class="unread"></i>':''}</span>
      <span class="row-text"><span class="row-heading"><b>${esc(p.name)}</b><time>${esc(p.time)}</time></span>
      <span class="preview-line ${status}">${badge}<span>${esc(preview)}</span></span></span>`, 'roster-row')
}
function homeScreen(d) {
  const active = d.filter!=='all'
  const search = d.query || d.searching
  return `<div class="screen home ${search?'searching':''}" data-view="home">
    <div class="home-scroll scroll">
      <canvas class="temple" width="936" height="564" aria-hidden="true"></canvas>
      <div class="home-list">${homeRows(d)}</div>
    </div>
    ${topBar(circle('goto:settings','设置','settings'),'<span class="wordmark">Psyche</span>',
      circle('open:create','新建','plus'),'home-top')}
    <div class="dock home-dock">
      ${circle('open:filter','筛选，'+filters[d.filter],'filter','large'+(active?' filter-on':''),23,`aria-pressed="${active}"`)}
      <div class="glass home-search">${searchField('home','搜索',d.query)}${button('clear-search','取消搜索',icon('x',19),'clear-search')}</div>
      ${button('open:inbox','收件箱'+(db.outcome==='pending'?'，有一项待授权':''),icon('inbox',24)+(db.outcome==='pending'?'<i class="notice"></i>':''),'glass circle large')}
    </div>
  </div>`
}
function routeCard() {
  return button('open:itinerary','查看湘江日落拍摄路线',`${riverArt()}<span class="card-caption">
    <span><b>湘江落日漫步</b><small>3 站 · 约 3 小时</small></span>${icon('chevron_right',16)}</span>`,'route-card')
}
function outgoing(text) { return `<div class="outgoing">${esc(text)}</div>` }
function incoming(p, content, stacked = false) {
  const avatar = p.members ? portrait(p.members[0],42,'idle') : portrait(p.id,42,'idle',true)
  return `<div class="incoming">${avatar}<div class="answer">${p.members?`<small>${esc(person(p.members[0])?.name || '小组成员')}</small>`:''}
    <div class="reply${stacked?' joined':''}">${content}</div>${stacked?routeCard():''}</div></div>`
}
function conversation(d,p) {
  let content = '<time class="stamp">今天 09:32</time>'
  if (p.id==='asteria') {
    content += outgoing('周六想在长沙拍夕阳，帮我排一条轻松些的路线。')
    content += incoming(p,'从潮宗街出发，沿湘江慢慢走，傍晚到杜甫江阁看日落。',true)
    content += outgoing('加到日历吧，提前 20 分钟提醒我。')
    if (db.outcome!=='pending') content += approval(db.outcome)
  } else if (p.status==='error') {
    content += blank('文件导入中断','文件暂时不可用，原有对话已保留。','file_xls',pill('retry','重新导入'))
  } else if (p.created && !db.logs[p.id]?.length) {
    content += blank('与'+p.name+'开始对话','在下方输入第一条消息。','message_square')
  } else if (!p.created) {
    content += incoming(p,esc(p.preview))
    if (p.id==='thetis' && p.status==='waiting') {
      content += `<div class="quick-answers">${pill('answer:潮宗街','潮宗街')}${pill('answer:杜甫江阁','杜甫江阁')}</div>`
    }
  }
  for (const item of db.logs[p.id] || []) {
    content += item.mine ? outgoing(item.text) : incoming(p,esc(item.text))
  }
  return content
}
function composer(d,p) {
  const draft = db.drafts[p.id] || ''
  const active = draft.trim().length > 0
  if (d.voice) return `<div class="glass composer recording">
    ${button('voiceCancel','取消语音',icon('x',22),'inset-button')}
    <span class="wave" aria-hidden="true">${Array.from({length:28},(_,i)=>`<i style="--n:${i};height:${8+Math.sin(i*5.3)**2*17}px"></i>`).join('')}</span>
    <span class="voice-label">语音样例</span>
    ${button('voiceUse','使用语音样例',icon('check',20),'send-button')}</div>`
  return `<div class="glass composer ${active?'ready':''}">
    ${button('open:attach','更多输入方式',icon('plus',23),'inset-button')}
    <textarea data-input="draft" rows="1" placeholder="发消息" aria-label="给${esc(p.name)}发消息">${esc(draft)}</textarea>
    ${button('voice','演示语音输入，不调用麦克风',icon('mic',22),'inset-button mic')}
    ${button('send','发送',icon('arrow_up',23),'send-button')}
  </div>`
}
function chatScreen(d) {
  const p = person(d.person)
  const waiting = p.id==='asteria' && db.outcome==='pending'
  const title = button('open:bot','编辑'+p.name, `${faceFor(p,28,statusOf(p)==='waiting'?'notify':'idle')}<b>${esc(p.name)}</b>`,'glass identity')
  return `<div class="screen chat" data-view="chat">
    ${topBar(back(),title,circle('open:chatMenu','对话菜单','more_horizontal','',23))}
    <div class="conversation scroll">${conversation(d,p)}</div>
    <div class="chat-bottom dock">
      ${waiting?approval(db.outcome):''}${composer(d,p)}
    </div>
  </div>`
}
const settingsGroups = [
  ['日常设置', [['general','通用','settings'],['voice','语音','audio_lines'],['awake','后台与唤醒','sun']]],
  ['模型与服务', [['providers','模型服务商','server'],['models','模型','cpu'],['custom','自定义','sliders_horizontal']]],
  ['隐私与安全', [['face','面容 ID 保护','scan_face'],['permission','权限','shield_check']]],
  ['数据', [['library','媒体库工具','images'],['storage','储存空间','hard_drive'],['data','数据管理','database_cog']]],
  ['系统设置', [['browser','浏览器设置','globe_cog'],['root','文件系统','folder_tree'],['sync','同步状态','cloud_sync']]]
]
function settingsScreen(d,scheme) {
  const groups = settingsGroups.map(([heading,items]) => section(heading,items.map(([id,name,mark])=>{
    const info = id==='general' ? (scheme==='dark'?'深色':'浅色') : id==='providers'? models.length :
      id==='face'? (db.prefs.face?'已开启':'已关闭') : ''
    return row('open:'+id,name,mark,info)
  }).join(''))).join('')
  return `<div class="screen settings" data-view="settings">
    ${topBar(back(), '设置', circle('open:about','关于 Psyche','circle_alert'))}
    <div class="settings-scroll scroll">${groups}</div>
  </div>`
}


function effort(model, level, prefix = 'effort') {
  if (model.levels.length < 2) return '<p class="note">此模型没有独立的思考强度选项。</p>'
  const index = Math.max(0,model.levels.indexOf(level))
  if (model.toggle) return '<div class="effort-control">'+toggle('effort:'+(1-index),'启用思考',index===1)+'</div>'
  return `<div class="effort-control">
    ${minorTitle('思考强度',model.levels[index])}
    <div class="effort-rail">
      <canvas data-rail aria-hidden="true"></canvas>
      <input type="range" min="0" max="${model.levels.length-1}" value="${index}" step="1" data-input="${prefix}"
        data-model="${model.id}" aria-label="思考强度" aria-valuetext="${model.levels[index]}">
      <div class="stops">${model.levels.map((name,i)=>button(prefix+':'+i,name,name,'',`aria-pressed="${i===index}"`)).join('')}</div>
    </div></div>`
}
function modelRows(d) {
  const term = d.modelQuery.trim().toLowerCase()
  const list = models.filter(m=>(m.name+' '+m.provider).toLowerCase().includes(term))
  return list.map(m=>choice('selectModel:'+m.id,m.name,m.id===modelFor(d.person).id,
    brandMark(m.id),m.provider)).join('') || blank('没有匹配的模型','换个关键词，或搜索服务商。')
}
function modelSheet(d) {
  const current = modelFor(d.person)
  return sheet('选择模型', `${searchField('model','搜索模型或服务商',d.modelQuery)}
    <div class="model-list scroll">${modelRows(d)}</div>
    ${effort(current, db.effort[current.id])}`, 'model-panel')
}
function botSheet(d) {
  const bot = person(d.person)
  return sheet(bot.members?'群聊设置':'Bot 设置',`<div class="profile">${faceFor(bot,72,'idle')}<h3>${esc(bot.name)}</h3></div>
    ${section('',row('open:models','模型','cpu',modelFor(bot.id).name) +
      (bot.id==='asteria'? row('open:approvals','工具授权','shield_check',db.outcome==='pending'?'1 项待处理':'无待处理'):'')+
      toggle('pin','置顶会话',bot.pinned,'pin'))}`)
}
function inboxSheet() {
  return sheet('收件箱',section('工具授权',approval(db.outcome,true)) +
    (person('hestia').status==='error'?section('需要关注',
      row('chat:hestia','炉火 · 文件导入中断','circle_alert')):''), 'inbox-panel')
}
function itinerarySheet() {
  const points = [
    ['15:30','潮宗街','沿着石板路走，拍街巷里的暖色光。'],
    ['16:30','湘江风光带','沿江往南，留一点时间等光线变柔。'],
    ['17:30','杜甫江阁','在江边拍落日，等华灯初上再返程。']
  ]
  return sheet('湘江落日漫步',`${riverArt()}<div class="route-stops">${points.map(([time,name,detail])=>
    `<div><time>${time}</time><div><b>${name}</b><p>${detail}</p></div></div>`).join('')}</div>
    ${db.outcome==='pending'?pill('open:approvals','查看日历授权'):approval(db.outcome)}`,'itinerary')
}
function creatorSheet(d,group) {
  const ready = d.newName.trim() && (!group || d.members.length>=2)
  return sheet(group?'新建群聊':'新建 Bot',`<label class="name-entry">
    <span>${group?'群聊名称':'Bot 名称'}</span><input type="text" maxlength="18" autocomplete="off"
      data-input="newName" value="${esc(d.newName)}" placeholder="${group?'例如，周末出行':'给新伙伴取个名字'}"></label>
    ${minorTitle(group?'添加成员':'选择头像',group?'至少选择两位':'')}
    <div class="face-picker">${(group ? db.people.filter(p=>!p.members) :
      Olympus.cast.filter(([id])=>!person(id)).map(([id,name,shape])=>({id,name:shape}))).map(p=>
      button((group?'member:':'face:')+p.id,p.name,portrait(p.id,44,'idle',true)+`<span>${esc(p.name)}</span>`,
        'face-item',`aria-pressed="${group ? d.members.includes(p.id):d.face===p.id}"`)).join('')}</div>
    <div class="create-submit">${pill(group?'addGroup':'addBot','创建',true,ready?'':'disabled')}</div>`,'creator')
}
const smallPreferences = {
  voice: [['read','自动朗读回复'],['end','停顿后结束输入']],
  awake: [['wake','使用时保持屏幕常亮'],['background','后台活动']],
  face: [['face','使用面容 ID 保护'],['hide','切到后台时隐藏对话']],
  custom: [['stream','逐段显示回复'],['time','显示消息时间']],
  browser: [['links','在应用内打开链接'],['reader','优先使用阅读模式']],
  sync: [['sync','同步设置'],['mobile','允许使用蜂窝网络']],
  data: [['backup','自动备份'],['attachments','在备份中保留附件']],
  root: [['hidden','显示隐藏文件'],['extensions','显示扩展名']],
  library: [['library','导入前检查重复项目'],['metadata','保留文件信息']]
}
function settingsDetail(d,kind,scheme) {
  const title = settingsGroups.flatMap(group=>group[1]).find(item=>item[0]===kind)?.[1]
  if (kind==='general') return sheet('通用',`${minorTitle('外观')}
    ${segments([['light','浅色','sun'],['dark','深色','moon']],'scheme',scheme,'外观')}
    ${minorTitle('显示字号')}
    ${fontControl()}
    ${section('',toggle('motion','减弱动态效果',reduceMotion())+toggle('solid','降低透明度',ui.solid)+
      toggle('pref:haptic','触感反馈',db.prefs.haptic),'这里的更改只影响样板。触感需在真机体验。')}`, 'general-panel')
  if (kind==='providers') return sheet('模型服务商',`<div class="provider-overview">${models.map(m=>
    `<div class="table-row">${brandMark(m.id)}<span class="row-name">${m.provider}</span><span class="row-value">${m.name}</span></div>`).join('')}</div>
    <p class="note">这些是本地演示条目，没有配置任何账号。</p>`)
  if (kind==='permission') return sheet('权限',section('工具请求',row('open:approvals','日历访问','calendar',copy[db.outcome]))+
    section('会话',toggle('pref:permission','运行前显示请求详情',db.prefs.permission),'本次授权不会改变长期权限。'))
  if (kind==='storage') return sheet('储存空间',`<div class="storage"><h3>1.8 GB</h3>
    <div class="capacity"><i></i></div>${[['image','图片和视频','1.1 GB'],['file','文件','520 MB'],['messages','对话','180 MB']].map(([key,label,n])=>
    `<div class="table-row">${icon(key)}<span class="row-name">${label}</span>${n}</div>`).join('')}
    <p class="note">仅展示用量排版，未读取设备储存空间。</p></div>`)
  return sheet(title,section('',smallPreferences[kind].map(([key,name])=>toggle('pref:'+key,name,!!db.prefs[key])).join(''),
    '这些开关仅演示交互，不会修改设备设置。'))
}
function menu(title, items, cls) {
  return `<div data-act="close" class="veil menu-veil"></div><section tabindex="-1" role="dialog" aria-label="${esc(title)}" class="glass menu ${cls}">${items.map(([act,text,glyph,checked])=>
    button(act,text,`${glyph?icon(glyph,20):''}<span>${esc(text)}</span>${checked?icon('check',17):''}`,'menu-item',
      typeof checked==='boolean'?`aria-pressed="${checked}"`:'')).join('')}</section>`
}
function popup(d,scheme) {
  const kind = d.panels.at(-1)
  const current = modelFor(d.person)
  switch(kind) {
    case 'filter': return menu('筛选会话',Object.entries(filters).map(([key,label])=>
      ['filter:'+key,label,'',key===d.filter]),'filter-menu')
    case 'create': return menu('新建',[['open:newBot','新建 Bot','bot'],['open:newGroup','新建群聊','group_chat']],'create-menu')
    case 'chatMenu': return menu('对话菜单',[
      ['open:models','切换模型','cpu'],['open:bot',person(d.person).members?'群聊设置':'Bot 设置','settings'],
      ...(d.person==='asteria'?[['open:approvals','工具授权','shield_check']]:[]),
      ['pin',person(d.person).pinned?'取消置顶':'置顶会话','pin']],'create-menu')
    case 'attach': return sheet('更多操作',section('',row('open:models','模型','cpu',current.name)+
      row('draft:photo','使用示例图片','image')+row('draft:file','使用示例文件','file'),
      '示例素材保留在本地，不会访问照片或文件。'))
    case 'models': return modelSheet(d)
    case 'inbox': return inboxSheet()
    case 'approvals': return sheet('工具授权',approval(db.outcome,true)+
      '<p class="note">允许一次只对当前请求生效，不会改动长期权限。</p>','authorization')
    case 'bot': return botSheet(d)
    case 'newBot': case 'newGroup': return creatorSheet(d,kind==='newGroup')
    case 'itinerary': return itinerarySheet()
    case 'about': return sheet('关于 Psyche',`<div class="about">
      <img src="${assets.logo}" alt=""><div class="wordmark">Psyche</div>
      <p>iOS 设计样板</p><small>所有人物和消息均为示例。操作只在此页面中生效。</small>
      ${pill('tab:library','查看组件库')}</div>`)
    default: return settingsDetail(d,kind,scheme)
  }
}
function screen(d,scheme) {
  const layer = d.panels.length>0
  return `${statusBar()}<div class="screen-base" ${layer?'inert':''}>
    ${d.route==='home'?homeScreen(d):d.route==='settings'?settingsScreen(d,scheme):chatScreen(d)}</div>
    ${layer?popup(d,scheme):''}<div class="home-indicator" aria-hidden="true"></div>`
}
