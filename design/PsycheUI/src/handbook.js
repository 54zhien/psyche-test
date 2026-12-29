'use strict'
const get = id => document.getElementById(id)
const pages = Array.from(document.querySelectorAll('article'))
const sections = Array.from(document.querySelectorAll('#links a'))
const tabs = Array.from(document.querySelectorAll('#tabs button'))
const rail = document.querySelector('aside')
const input = get('query')
const small = matchMedia('(max-width:760px)')
const labels = {guide:'设计准则',code:'组件用法',palette:'色板'}
const text = pages.map(node => node.textContent.toLocaleLowerCase())
let current = pages[0], timer

for (const table of document.querySelectorAll('table')) {
  const names = Array.from(table.querySelectorAll('th'), th=>th.textContent)
  table.querySelectorAll('td').forEach(cell=>{
    cell.dataset.label=names[cell.cellIndex]
    const content=document.createElement('span')
    content.append(...cell.childNodes)
    cell.append(content)
  })
}

function mode(dark) {
  document.documentElement.toggleAttribute('data-dark',dark)
  get('theme').setAttribute('aria-label',dark?'切换至浅色':'切换至深色')
}
mode(matchMedia('(prefers-color-scheme: dark)').matches)
get('theme').onclick=()=>mode(!document.documentElement.hasAttribute('data-dark'))

function contents(open) {
  rail.classList.toggle('open',open)
  get('menu').setAttribute('aria-expanded',String(open))
  get('menu').textContent=open?'收起':'目录'
}
function filter() {
  const tokens = input.value.trim().toLocaleLowerCase().split(/\s+/).filter(Boolean)
  const searching=tokens.length>0
  let total=0
  sections.forEach((a,i)=>{
    const show=searching?tokens.every(term=>text[i].includes(term)):a.dataset.group===current.dataset.group
    a.hidden=!show
    if(show)total++
  })
  get('empty').hidden=total>0
  get('clear').hidden=!searching
  document.querySelector('kbd').hidden=searching
  get('label').textContent=searching?'全册找到 '+total+' 节':labels[current.dataset.group]+' · '+total
}

function pageChange(focus) {
  current = pages.find(article=>'#'+article.id===location.hash) || pages[0]
  const index=pages.indexOf(current)
  for(const tab of tabs)tab.setAttribute('aria-pressed', String(tab.dataset.tab===current.dataset.group))
  pages.forEach((article,i)=>{
    article.hidden=article!==current
    if(article===current)sections[i].setAttribute('aria-current','page')
    else sections[i].removeAttribute('aria-current')
  })
  function step(id, target, dir) {
    const node=get(id)
    node.hidden=!target
    if(!target)return
    const name=target.querySelector('h1').textContent
    node.textContent=dir==='prev'?'← '+name:name+' →'
    node.hash=target.id
  }
  step('prev', pages[index-1],'prev')
  step('next', pages[index+1],'next')
  contents(false)
  filter()
  const active=sections[index], pane=get('contents')
  if(!small.matches&&(active.offsetTop < pane.scrollTop || active.offsetTop+active.offsetHeight>pane.scrollTop+pane.clientHeight)){
    pane.scrollTop=Math.max(active.offsetTop-pane.clientHeight/3,0)
  }
  const heading=current.querySelector('h1')
  document.title=heading.textContent+' · Psyche UI'
  if(focus)heading.focus({preventScroll:true})
  window.scrollTo({top:0,behavior:'instant'})
}
function visit(page){
  input.value=''
  if(location.hash==='#'+page.id)pageChange(true)
  else location.hash=page.id
}
tabs.forEach(tab=>tab.onclick=()=>visit(pages.find(article=>article.dataset.group===tab.dataset.tab)))
get('menu').onclick=()=>contents(!rail.classList.contains('open'))
get('clear').onclick=()=>{input.value='';filter();input.focus()}
input.oninput=()=>{filter();contents(true);get('contents').scrollTop=0}
input.onkeydown=event=>{
  if(event.key==='Enter'){
    const first=sections.find(a=>!a.hidden)
    if(first)visit(get(first.hash.slice(1)))
  }else if(event.key==='ArrowDown'){
    event.preventDefault()
    contents(true)
    sections.find(a=>!a.hidden)?.focus()
  }
}
document.addEventListener('keydown',event=>{
  if(event.key==='Escape'){
    input.value='';filter();contents(false);input.blur()
  }else if((event.key==='/'&&event.target!==input)||((event.metaKey||event.ctrlKey)&&event.key.toLowerCase()==='k')){
    event.preventDefault();contents(true);input.focus();input.select()
  }
})
document.addEventListener('click',async event=>{
  const a=event.target.closest('a[href^="#"]')
  if(a&&!event.ctrlKey&&!event.metaKey&&!event.shiftKey){
    event.preventDefault()
    visit(get(a.hash.slice(1)))
    return
  }
  const button=event.target.closest('[data-copy],[data-example]')
  if(!button)return
  const value=button.dataset.copy||button.closest('.codecard').querySelector('code').textContent
  let ok=false
  try{await navigator.clipboard.writeText(value);ok=true}catch{
    const node=document.createElement('textarea')
    node.value=value
    node.style.position='fixed'
    node.style.opacity='0'
    document.body.append(node)
    node.select()
    try{ok=document.execCommand('copy')}catch{}
    node.remove()
    button.focus({preventScroll:true})
  }
  get('notice').textContent=ok?'已复制':'请选中文本手动复制'
  clearTimeout(timer)
  timer=setTimeout(()=>{get('notice').textContent=''},2400)
})
addEventListener('hashchange',()=>pageChange(true))
pageChange(false)
