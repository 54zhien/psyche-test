// The specimen library uses the exact same primitives as the four screens.
const chapters = {
  basics: ['按钮与控件','sliders_horizontal'],
  thinking: ['思考强度','brain_circuit'],
  bot: ['Bot 头像','bot'],
  chat: ['消息与输入','messages'],
  approvals: ['授权与反馈','shield_check'],
  panels: ['悬浮面板','layers'],
  icons: ['图标','grid_2x2']
}
function collection(title, content, id = '') {
  return `<section class="collection" id="${id}"><h2>${esc(title)}</h2>${content}</section>`
}
function specimen(label, body, note = '') {
  return `<div class="example"><div class="example-caption"><h3>${esc(label)}</h3>
    ${note?`<p>${esc(note)}</p>`:''}</div><div class="demo">${body}</div></div>`
}
function indexNav(active, entries, action) {
  return `<nav class="contents" aria-label="目录">${Object.entries(entries).map(([id,[name,mark]])=>
    button(action+':'+id,name,icon(mark,18)+`<span>${name}</span>`,'',`aria-pressed="${id===active}"`)).join('')}</nav>`
}


function library() {
  return `<div class="reference">${indexNav(ui.chapter,chapters,'chapter')}
    <article class="book"><h1>${chapters[ui.chapter][0]}</h1>
    ${({basics:basicLibrary, thinking:thinkingLibrary, bot:botLibrary, chat:chatLibrary, approvals:approvalLibrary,
       panels:panelLibrary, icons:iconLibrary})[ui.chapter]()}</article></div>`
}
const effortSamples = {
  sampleEffort:models[0],
  samplePro:{id:'five',levels:['低','中','高','极高','最大']},
  sampleSix:{id:'six',levels:['低','中','高','极高','最大','极限']}
}
function thinkingLibrary() {
  const example=(name,key,note)=>{
    const model=effortSamples[key]
    return specimen(name,`<div class="demo-stack">${effort(model,model.levels[ui[key]],key)}</div>`,note)
  }
  return `<p class="intro">拖动石块，或点按下方的档位。字母会沿着金色粒子流入裂纹，降档时粒子向回散开。</p>
    <div class="samples thinking-examples">
    ${example('三档 · Psyche Reason','sampleEffort','低档缓慢呼吸。试试从「中」滑到「高」，观察字母变色和石块的亮度。')}
    ${example('五档 · Psyche Pro','samplePro','点按相邻档位，观察石纹逐步展开。松手后，石块会吸附到选中的位置。')}
    ${example('六档 · 完整范围','sampleSix','最高档持续发光。拖回低档时，细小的分支先合拢，主裂纹最后收起。')}
    </div><p class="source-note">网页演示使用 Psyche 原版大理石纹理和裂纹路径。iOS 的触感与渲染效果请在 iPhone 的对话输入栏体验。</p>`
}
function basicLibrary() {
  return `<p class="intro">相同的操作沿用同一套形状、文案和反馈。画面中的控件都可以点按。</p>
    <div class="samples">
    ${specimen('圆形工具按钮',`<div class="demo-row">
      ${circle('demo:返回','返回','chevron_left','',24)}
      ${circle('demo:设置','设置','settings')}
      ${circle('demo:添加','添加','plus')}
      ${circle('demo:更多','更多','more_horizontal')}
      ${circle('demo:关闭','关闭','x')}
    </div>`,'图标通常为 22 pt，点击区域至少 44 × 44 pt。普通操作使用透明材质。')}
    ${specimen('操作层级',`<div class="demo-row">
      ${pill('demo:取消','取消')}${pill('demo:确认','确认',true)}${pill('noop','不可用',false,'disabled')}
    </div>`,'同组只强调一个主操作。纯金色填充与透明边缘分开处理。')}
    ${specimen('搜索与切换',`<div class="demo-stack">${searchField('sampleSearch','查找图标',ui.sampleInput)}
       <div class="mini-result">${miniSearch()}</div>
       ${segments([['regular','全部'],['working','工作中'],['waiting','待处理']],'sampleTab',ui.sampleTab,'会话筛选')}
       <p class="note">${ui.sampleTab==='regular'?'全部会话':filters[ui.sampleTab]} · ${db.people.filter(p=>ui.sampleTab==='regular'||statusOf(p)===ui.sampleTab).length} 个</p></div>`,
       '用文字和选中形状表达筛选条件，局部状态保留在控件内部。')}
    ${specimen('模型思考强度',`<div class="demo-stack">${effort(models[0],models[0].levels[ui.sampleEffort],'sampleEffort')}</div>`,
      '可拖动石块、点按文字或使用方向键。在「思考强度」中对比三档、五档与六档。')}
    ${specimen('设置列表',`<div class="demo-stack">${row('demo:通用','通用','settings',ui.scheme==='dark'?'深色':'浅色')+
        row('demo:模型','模型','cpu')+toggle('sampleSwitch','朗读回复',ui.sampleToggle,'audio_lines')}</div>`,
        '普通行最低 56 pt，开关行最低 63 pt。分隔线与标题首字对齐。')}
    ${specimen('反馈',`<div class="demo-row">${pill('demo:复制成功','复制提示')+pill('demo:已保存','保存提示')+pill('demo:暂时无法连接','失败提示')}</div>`,
      '轻提示不抢焦点。需要继续操作的错误留在原位置，提供重试。')}
    </div>`
}
function miniSearch() {
  const keys=matchingIcons(ui.sampleInput)
  return keys.length ? keys.slice(0,6).map(name=>icon(name,21)).join('') : '没有匹配的图标'
}
function botLibrary() {
  const current = Olympus.cast.find(([id])=>id===ui.selected)
  return `<p class="intro">复用 Olympus 原始轮廓与动作。选择一个角色，再切换它在工作中的状态。</p>
    <div class="bot-inspector">
      <div class="portrait-stage">${portrait(current[0],125,ui.pose)}</div>
      <div class="bot-readout"><h2>${current[1]} <small>${current[2]}</small></h2>
        <p>${ui.pose==='idle'?current[3]:poseNotes[ui.pose]}</p>
        <label class="pick-pose"><span>Bot 状态</span><select aria-label="Bot 状态" data-input="pose">
          ${Olympus.modes.map(([key,title])=>`<option value="${key}" ${key===ui.pose?'selected':''}>${title}</option>`).join('')}
        </select>${icon('chevron_down',16)}</label>
        <code>${current[0]} · ${current[4]}</code>
      </div>
    </div>
    <div class="cast">${Olympus.cast.map(([id,name,shape])=>button('chooseFace:'+id,name+'，'+shape,
      `${portrait(id,60,'idle',true)}<span>${name}</span>`,'face-item',`aria-pressed="${ui.selected===id}"`)).join('')}</div>
    ${specimen('在页面中的尺寸',`<div class="scales">${[[64,'置顶'],[46,'会话'],[42,'消息'],[28,'标题']].map(([size,role])=>
      `<div>${portrait(current[0],size,'idle',true)}<small>${role} · ${size}</small></div>`).join('')}
      <div>${cluster([current[0],'gaia','nephele'],46)}<small>群聊 · 46</small></div></div>`,
      '头像保留透明运动空间。群聊只在重叠处留出分隔，标题和聊天头像无额外描边。')}`
}
const poseNotes = {
  thinking:'正在理解请求，入场后仅循环思考动作。',play:'正在回复或朗读，正文持续可读。',wide:'正在处理图像或声音。',wink:'朗读结束，用一次短动作收尾。',
  egg:'正在载入这段会话。',hexagon:'正在读取或写入文件。',orbit:'正在调用工具。',comet:'正在把任务交给其他 Bot。',swirl:'正在整理记忆。',
  notify:'等待用户回复或授权，旁边同时显示具体原因。',sleep:'定时任务尚未开始。',alert:'上次任务失败，提供可读的错误信息。',exclaim:'本次任务已被中断。',burst:'本次回复完成，随后恢复待机。'
}
function chatLibrary() {
  const p=person('asteria')
  return `<p class="intro">发送、阅读、切换输入方式时，保留同一条会话的上下文。单聊和群聊共享输入布局。</p>
    <div class="samples">
      ${specimen('文字与内容卡片',`<div class="message-example">${outgoing('周六想去江边看日落。')}
        ${incoming(p,'我把适合步行的三个点放在一起了。',true)}</div>`,
        '同一位 Bot 的连续消息只在末条显示头像，连接处缩小圆角。点按行程卡片可查看详情。')}
      ${specimen('输入与发送',`<div class="demo-stack">
        <div class="sample-log" aria-live="polite">${ui.lastSent ? outgoing(ui.lastSent) : '<span class="note">试着输入一条消息。</span>'}</div>
        <div class="composer glass ${ui.draft?.trim()?'ready':''}">
          ${button('sampleInsert','插入示例',icon('plus',22),'inset-button')}
          <textarea rows="1" data-input="sampleDraft" placeholder="发消息" aria-label="输入示例消息">${esc(ui.draft)}</textarea>
          ${button('sampleVoice','填入语音样例',icon('mic',22),'inset-button')}
          ${button('sampleSend','发送示例',icon('arrow_up',22),'send-button')}</div></div>`,
        '空白时收起发送键，输入后原位显现。超过可用高度，只有文本区域滚动。')}
      ${specimen('会话行',`<div class="mini-roster">${['asteria','studio','orpheus'].map(id=>rosterRow(person(id))).join('')}</div>`,
        '空闲显示最近内容。处理文件、等待授权或任务失败时，状态优先。')}
      ${specimen('空状态',blank('没有匹配的会话','试试 Bot 名称或消息里的词。','search',pill('goHome','返回首页')),
        '说明结果并提供可继续的操作。')}
    </div>`
}
function approvalLibrary() {
  const options=[['pending','等待授权'],['approved','已允许'],['denied','已拒绝'],['expired','已过期'],['cancelled','已取消']]
  return `<p class="intro">同一次授权在不同入口共用文案和结果。这里可单独演练各个状态，不会改变四屏里的行程。</p>
    ${segments(options,'sampleDecision',ui.sample,'授权结果','outcome-switch')}
    <div class="samples">
    ${specimen('聊天输入区',`<div class="demo-stack">${approval(ui.sample,false,true)}</div>`,'审批悬浮在输入栏上方，长内容可滚动，决定按钮始终可见。')}
    ${specimen('收件箱与 Bot 设置',`<div class="demo-stack">${approval(ui.sample,true,true)}</div>`,'列表已有表面，内部不重复叠加玻璃。')}
    </div>
    ${collection('触感对应关系',dataTable(['情境','触感','触发时机'],[
      ['切换选择','selection','值发生变化'],['连续滑动','scrub','连续滑动限频'],['思考强度','effort(index:count:)','吸附到新档位时，力度随相对档位变化'],['面板展开','panel','收到打开操作'],
      ['发送消息','send','交给发送流程时'],['拒绝请求','tap','确认拒绝时'],['允许一次','snap','接受本次操作时'],
      ['操作失败','error','首次收到失败结果']
    ]))}<p class="note">浏览器只演示画面变化。原生触感沿用 PsycheHaptics，强度与手感由真机确认。</p>`
}
function panelLibrary() {
  const demo=ui.demoPanel
  const content=demo==='closed'?'':demo==='editor'?creatorSheet(devices.demo,false):
    demo==='authorization'?sheet('工具授权',approval(ui.sample,true,true),'authorization'):modelSheet(devices.demo)
  return `<p class="intro">短任务贴合内容，列表选择可以滚动，编辑时为键盘留出空间。点关闭按钮或向下拖动把手即可收起。</p>
    <div class="panel-examples">
      <div class="panel-controls">${[['authorization','短任务','确认一次日历授权'],['models','列表选择','搜索模型并切换档位'],['editor','编辑表单','调整名称和形象']].map(([key,title,note])=>
        button('panelDemo:'+key,title,`<span><b>${title}</b><small>${note}</small></span>${icon('chevron_right',17)}`,'panel-option',`aria-pressed="${demo===key}"`)).join('')}
        <p class="note">点按画面可更换面板。在降低透明度时，面板改用不透明背景。</p>
      </div>
      <div class="display panel-stage" data-device="demo" data-state="demo" data-layer="${demo}" data-scheme="${ui.scheme}">
        <div class="panel-underlay" ${content?'inert':''}>${riverArt()}<h3>湘江落日漫步</h3><p>潮宗街 · 湘江风光带 · 杜甫江阁</p>
          ${pill('panelDemo:authorization','打开授权面板',true)}</div>${content}
      </div>
    </div>`
}
const iconTags = {
  '设置':'settings sliders_horizontal', '打开':'folder_arrow_up_right', '删除':'bin delete', '复制':'copy','搜索':'search','关闭':'x circle_x','新建':'plus',
  '图片':'image images file_image','聊天':'messages messages_square group_chat message_square','消息':'messages message_square','模型':'cpu server bot',
  '相机':'camera','日历':'calendar calendar_check','发送':'send arrow_up','语音':'mic audio_lines','权限':'shield_check shield_lock','播放':'play',
  '文件':'folder file file_text','返回':'chevron_left','首页':'home','思考':'brain brain_circuit','收件箱':'inbox','机器人':'bot bot_api bot_network'
}
function matchingIcons(term) {
  const query=term.trim().toLowerCase().replace(/^psyche_/,'').replaceAll('-','_')
  const tags=Object.entries(iconTags).filter(([key])=>key.includes(query)).flatMap(entry=>entry[1].split(' '))
  return Object.keys(assets.icons).filter(key=>key.includes(query)||tags.includes(key))
}
function iconShelf() {
  const keys=matchingIcons(ui.iconQuery)
  return keys.length ? keys.map(key=>button('copyIcon:'+key,'复制 psyche_'+key,
    icon(key,25)+`<span>${key.replaceAll('_',' ')}</span>`,'glyph-item',`title="psyche_${key}"`)).join('') :
    blank('没有匹配的图标','试试「搜索」「日历」或图标的英文资源名。')
}
function iconLibrary() {
  return `<p class="intro">直接读取 App 内的 ${Object.keys(assets.icons).length} 枚矢量图标。点击图标可复制资源名称。</p>
    <div class="icon-search">${searchField('icons','搜索图标，例如「设置」或 calendar',ui.iconQuery)}</div>
    <div class="glyph-grid">${iconShelf()}</div>`
}


const sections = {
  foundation:['颜色与排版','palette'], material:['材质与层级','layers'], controls:['组件规则','grid_2x2'],
  layout:['页面布局','smartphone'], motion:['动效与触感','zap'], pattern:['任务与反馈','messages_square']
}
function dataTable(head, entries) {
  return `<div class="reference-table"><table><thead><tr>${head.map(key=>`<th scope="col">${esc(key)}</th>`).join('')}</tr></thead>
    <tbody>${entries.map(line=>`<tr>${line.map((value,i)=>i?`<td data-heading="${esc(head[i])}">${esc(value)}</td>`:`<th scope="row">${esc(value)}</th>`).join('')}</tr>`).join('')}</tbody></table></div>`
}
function guide() {
  const key=ui.guide || 'foundation'
  return `<div class="reference">${indexNav(key,sections,'guideChapter')}<article class="book manual">
    <div class="guide-title"><h1>${sections[key][0]}</h1>
    ${button('export','导出设计变量',icon('download',17)+'导出变量','export')}</div>
    ${({foundation:foundationGuide,material:materialGuide,controls:controlGuide,layout:layoutGuide,motion:motionGuide,pattern:patternGuide})[key]()}
    <div class="source-note">取值来自工作区的 iOS 源码。新提议的控件样式和行为单独列在导出文件的 <code>proposal</code> 中。</div></article></div>`
}
function foundationGuide() {
  const items=[['bgCanvas','画布'],['bgElevatedPrimary','浮层底色'],['textPrimary','主要文字'],['textSecondary','次要文字'],
    ['separator','分隔线'],['glassButtonGold','强调填充'],['glassButtonLabel','金色前景'],['messageHighlight','文字强调']]
  const palette = `<div class="swatches">${items.map(([id,label])=>{
    const item=tokens.native.colors[id]
    return `<div class="swatch"><div class="paint">${['light','dark'].map(s=>button('copyColor:'+item[s], '复制'+item[s],
      `<code>${item[s]}</code>`,'paint-chip',`style="background:${item[s]};color:${readableInk(item[s])}"`)).join('')}</div>
      <b>${label}</b><code>${id}</code></div>`
  }).join('')}</div>`
  const typeRoles=[['页面标题','headlineSmall',22,680],['分组标题','titleLarge',20,625],
    ['对话正文','bodyLarge',17,430],['说明文字','bodyMedium',15,420],['时间与附注','bodySmall',12,435]]
  return `<p class="intro">金色填充与金色文字分别取色。浅色背景上的小字使用深金，实心金色控件使用深色文字。</p>
   ${collection('语义色',`<p class="legend">左侧为浅色，右侧为深色。点按颜色即可复制色值。</p>${palette}`)}
   ${collection('文字层级',`<div class="type-samples">${typeRoles.map(([role,key,size,weight])=>
     `<div class="type-line"><span style="font-size:calc(${size}px * var(--font-scale));font-weight:${weight}">${role}</span>
     <code>${key}</code><span>${size} pt</span></div>`).join('')}</div>
     <p class="note">数值为标准字号下的示例，正文目标行高 26 pt。应用、消息、输入字号分别响应现有 FontSettings。</p>`)}
   ${collection('常用间距',`<div class="space-samples">${['xs','sm','md','lg','xl','xxl','xxxl'].map(name=>{
      const size=tokens.native.dimensions.space[name]
      return `<div><i style="width:${size}px"></i><code>${name}</code><span>${size} pt</span></div>`
    }).join('')}</div>`)}`
}
function readableInk(hex) {
  const rgb=hex.slice(1).match(/../g).map(byte=>parseInt(byte,16)/255)
  const y=rgb.reduce((sum,s,i)=>sum+[.2126,.7152,.0722][i]*(s<=.04045?s/12.92:((s+.055)/1.055)**2.4),0)
  return y>.179?'#151516':'white'
}
function materialGuide() {
  return `<p class="intro">玻璃用于覆盖内容的操作。消息、长文和设置列表在稳定的底色上阅读。</p>
    <div class="glass-example">${riverArt()}<div class="material-controls">
      ${circle('demo:返回','返回','chevron_left')+pill('demo:已完成','完成',true)+circle('demo:更多','更多','more_horizontal')}</div></div>
    <div class="inline-pref">${toggle('solid','降低透明度',ui.solid)}</div>
    ${collection('从底层到前景',dataTable(['层级','内容','约束'],[
      ['页面画布','首页、聊天、设置','浅色白底，深色使用 #141414。粒子只出现在品牌区域。'],
      ['阅读内容','文字、气泡、代码和列表','长内容不叠玻璃，链接和选中文字独立取色。'],
      ['悬浮操作','导航、输入、筛选和菜单','普通玻璃保持透明，强调动作只填充内层。'],
      ['任务面板','模型、收件箱、编辑器','同一面板共用一层材质，滚动区和固定操作区分开。'],
      ['反馈','复制、错误、授权','不遮住当前输入。待处理决定保留至有明确结果。']
    ]))}
    ${collection('表面与形状',dataTable(['用途','形状','实现建议'],[
      ['普通内容','16 pt 连续圆角','PsycheRadius.surface'],['内容卡片','24 pt 连续圆角','PsycheRadius.card'],
      ['圆形按钮','点击区域 44 pt','PsycheFloatingGlassSurface'],['主操作','3 pt 透明边，纯金内层','沿用 glassButtonGold 与 glassButtonLabel'],
      ['浮层降级','等尺寸不透明底色','响应降低透明度，保留标题和关闭方式']
    ]))}`
}
function controlGuide() {
  return `<p class="intro">每个组件明确内容、状态和动作。页面只选择用途，共享组件负责尺寸、颜色、反馈和辅助功能。</p>
    ${collection('默认与例外',dataTable(['控件','正常状态','特殊状态'],[
      ['工具按钮','清玻璃、单色图标、可读名称','不可用时停止响应，保留几何尺寸。'],
      ['确认按钮','动词说明结果，视觉强调仅一项','提交中保留宽度，防止重复触发。'],
      ['选择行','图标、文字、当前值','选中显示勾选和辅助功能状态，颜色只作补充。'],
      ['设置行','图标可选，行高随文字增长','右侧值过长时允许换行，二级页减少重复图标。'],
      ['输入栏','文字与麦克风在固定轨道上','发送键原位出现，编辑区增高时不移动底部按钮。'],
      ['Bot 头像','角色身份固定，活动驱动动作','群聊按外形分隔，聊天标题不加描边。']
    ]))}
    ${collection('组件的例子',`<div class="jump-list">${Object.entries(chapters).map(([key,[title,glyph]])=>row('jump:'+key,title,glyph)).join('')}</div>`)}`
}
function layoutGuide() {
  const dim=tokens.native.dimensions
  return `<p class="intro">导航层按屏幕安全区排布。页面保留不同的信息密度，滚动时内容可以经过工具栏下方。</p>
    ${collection('常用尺寸',dataTable(['区域','间距与尺寸','布局规则'],[
      ['首页',`侧边 ${dim.home.rowInset}，头像 ${dim.home.rowAvatarSize} / ${dim.home.starAvatarSize} pt`,'分隔线对齐文字起点。搜索时收起置顶栏。'],
      ['对话',`侧边 ${dim.bubble.rowMargin}，头像 ${dim.bubble.avatarSize} pt`,'相邻同一发送者的气泡间隔 2 pt，独立显示时间分界。'],
      ['输入栏',`单行 ${dim.composer.baseHeight}，按钮热区 ${dim.control.standard} pt`,'键盘升起后缩小外边距，超过可用高度后内部滚动。'],
      ['设置',`侧边 ${dim.settings.pageInset}，组距 ${dim.settings.sectionGap} pt`,'分组标题靠左，行内说明允许增高。'],
      ['面板',`按钮 ${dim.control.standard} pt 起`,'短任务贴合内容，长列表滚动，复杂编辑可扩展。']
    ]))}
    ${collection('如何打开下一层',dataTable(['需求','容器','关闭方式'],[
      ['进入设置或会话','NavigationStack','返回上一级，恢复滚动位置。'],
      ['一两步操作','PsycheFittedSheet','完成或关闭，键盘不改变内容基准高度。'],
      ['选择模型与成员','psychePanelPresentation','点按选项即时生效，关闭保留选择。'],
      ['多段编辑','psycheEditorPresentation','明确保存与取消，未保存修改需要保护。'],
      ['聊天中的授权','psycheFloatingGlassSheet','提交决定后显示结果，收起面板不等于拒绝。']
    ]))}
    <p class="note">四屏样板以 393 × 852 为参考。沉浸预览采用当前窗口的可用高度，原生由安全区和屏幕圆角决定边距。</p>`
}
function motionGuide() {
  return `<p class="intro">动作解释界面发生的变化。保留返回、打断和取消路径，减少动态效果后仍显示完整状态。</p>
    ${collection('弹簧参数',dataTable(['用途','响应时间','阻尼比'],
      Object.entries(tokens.native.motion).map(([name,v])=>[({house:'常规过渡',layout:'布局调整',quick:'快速反馈'})[name],v.response+' s',v.dampingFraction])))}
    <p class="note">响应时间和阻尼比分别对应 PsycheMotion 中的 response 和 dampingFraction。快速反馈的混合时长为 ${tokens.native.motion.quick.blendDuration} 秒。网页用 CSS 缓动近似，实际手感以原生为准。</p>
    ${collection('状态与动作',dataTable(['变化','动态效果','减弱动态时'],[
      ['启动进入首页','金色粒子蝶短暂消散，加载与动画解耦','直接进入首页。'],
      ['首页点按神庙','附近粒子轻微散开后返回','保留静态立面。'],
      ['Bot 开始工作','头像进入当前活动的原始动作','保留可识别的姿态和状态文字。'],
      ['新消息到达','停在底部时跟随，阅读历史时保持位置','可见范围内直接出现。'],
      ['短任务展开','面板从操作区域上移，支持拖回','直接显示面板，保留关闭按钮。']
    ]))}
    <div class="inline-pref">${toggle('motion','减弱动态效果',reduceMotion())}${row('jump:approvals','查看触感对应关系','audio_lines')}</div>`
}
function patternGuide() {
  return `<p class="intro">用户在首页、单聊、群聊和收件箱里，始终能看出是谁在工作，是否需要自己操作。</p>
    ${collection('首页状态优先级',dataTable(['状态','显示','下一步'],[
      ['等待处理','区分“等待授权”和“等你回复”','打开对应请求。'],
      ['工作中','显示正在分析、调用工具或整理文件','查看进度，允许中断。'],
      ['需要关注','保留具体失败原因','查看详情或重试。'],
      ['定时任务','显示最近一条消息，附定时标识','查看下次运行信息。'],
      ['空闲','最近消息或无消息提示','继续对话。']
    ]))}
    ${collection('单次授权',dataTable(['事件','展示','约束'],[
      ['收到请求','等待授权，列出操作、范围和影响','同一请求只计一次。'],
      ['选择允许一次','已允许本次操作','不授予长期权限，也不提前宣称执行成功。'],
      ['选择拒绝','已拒绝本次操作','本次工具不会运行。'],
      ['过期或取消','原位置展示具体结果','移除决定按钮，防止重复响应。']
    ]))}
    <div class="inline-pref">${row('jump:approvals','查看五种授权状态','shield_check')}</div>
    <p class="note">样板在本地模拟授权结果。原生由 BotApprovalCenter 处理请求，工具执行结果要另行确认。目前超时和主动取消都会返回 cancelled，只有明确收到过期原因时才单独显示“请求已过期”。</p>`
}


async function copyLiteral(value) {
  try {
    await navigator.clipboard.writeText(value)
  } catch {
    const field=document.createElement('textarea')
    field.value=value
    field.className='reader-only'
    document.body.append(field)
    field.select()
    let copied=false
    try {copied=document.execCommand('copy')} finally {field.remove()}
    if (!copied) { window.prompt('请复制这个值',value); return }
  }
  toast('已复制 '+value)
}
function libraryAction(key,value,trigger) {
  switch(key) {
    case 'guideChapter': ui.guide=value; show({top:true}); return
    case 'chapter': case 'jump': ui.tab='library'; ui.chapter=value; ui.demoPanel='closed'; show({top:true}); return
    case 'sampleTab': ui.sampleTab=value; break
    case 'sampleSwitch': ui.sampleToggle=!ui.sampleToggle; break
    case 'sampleDecision': ui.sample=value; break
    case 'sampleEffort': ui.sampleEffort=Number(value); break
    case 'chooseFace': ui.selected=value; break
    case 'sampleInsert': ui.draft='周六下午有哪些拍摄地点？'; break
    case 'sampleVoice': ui.draft='这是一段语音转写样例。'; break
    case 'sampleSend':
      if (!ui.draft?.trim()) return
      ui.lastSent=ui.draft.trim(); ui.draft=''
      break
    case 'panelDemo':
      ui.demoPanel=value
      devices.demo.panels=[value]
      Object.assign(devices.demo,{newName:'',face:Olympus.cast.find(([id])=>!person(id))?.[0]||'asteria',modelQuery:''})
      show({open:'demo'}); return
    case 'goHome': ui.tab='screens'; ui.scene='home'; ui.focus=true; devices.home.route='home'; devices.home.panels=[]; break
    case 'demo': toast(value); return
    case 'copyIcon': copyLiteral('psyche_'+value); return
    case 'copyColor': copyLiteral(value); return
    case 'export': {
      const url=URL.createObjectURL(new Blob([JSON.stringify(tokens,null,2)+'\n'],{type:'application/json'}))
      const a=document.createElement('a')
      a.download='Psyche.tokens.json'; a.href=url; a.click()
      setTimeout(()=>URL.revokeObjectURL(url),3000)
      return
    }
    default: return
  }
  show()
  if (key==='sampleInsert'||key==='sampleVoice') q('[data-input="sampleDraft"]')?.focus({preventScroll:true})
}
function libraryInput(el) {
  switch(el.dataset.input) {
    case 'icons':
      ui.iconQuery=el.value
      q('.glyph-grid').innerHTML=iconShelf()
      break
    case 'sampleSearch':
      ui.sampleInput=el.value
      q('.mini-result').innerHTML=miniSearch()
      break
    case 'pose':
      ui.pose=el.value
      show()
      q('[data-input="pose"]').focus({preventScroll:true})
      break
    case 'sampleDraft':
      ui.draft=el.value
      growField(el)
      break
  }
}
