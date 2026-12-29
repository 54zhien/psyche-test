// Browser counterpart of BotThinkingControl. The native gallery delegates all
// rendering, drag handling and haptics to the production control itself.
const effortArt = (() => {
  const art = assets.thinking
  const clamp = t => Math.max(0, Math.min(1,t))
  const smooth = (a,b,x) => { const t=clamp((x-a)/(b-a)); return t*t*(3-2*t) }
  const fract = n => n-Math.floor(n)
  const noise = seed => fract(Math.sin(seed*13.47+.4)*32741.17)
  const path = (points,closed=false) => {
    const p = new Path2D()
    for (const [x,y] of points) p.lineTo(x,y)
    if (closed) p.closePath()
    return p
  }
  const faults = art.faults.map(([seed,anchors])=>{
    const points = [anchors[0]], joints = [0]
    function split(a,b,key,depth) {
      const dx=b[0]-a[0], dy=b[1]-a[1]
      if (dx*dx+dy*dy<2.1 || depth>6) { points.push(b); return }
      const f=.35+.28*noise(key*7.5+93), jitter=(noise(key*21.3+88)-.5)*.3
      const mid=[a[0]+dx*f+dy*jitter,a[1]+dy*f-dx*jitter]
      split(a,mid,key*2.16+.17,depth+1)
      split(mid,b,key*1.77+3,depth+1)
    }
    for (let i=1; i<anchors.length; i++) {
      split(points.at(-1),anchors[i],seed*18+11+i,0)
      joints.push(points.length-1)
    }
    return {points,joints}
  })
  function segment([key,a=0,b]) {
    if (key===-1) return [[a,b]]
    const {points,joints}=faults[key], start=joints[a], end=joints[b ?? joints.length-1]
    return start>end ? points.slice(end,start+1).reverse() : points.slice(start,end+1)
  }
  const outline = path(art.tablet,true)
  const veins = art.veins.map(([a,b,w,edge])=>({a,b,w,points:segment(edge)}))
  const shards = art.shards.map(([dx,dy,start,shade,chain])=>
    ({dx,dy,start,shade,mask:path(chain.flatMap(segment),true)}))
  const marble = new Image(), cache = new Map()
  function layer() {
    const canvas=document.createElement('canvas')
    canvas.width=canvas.height=128
    const ctx=canvas.getContext('2d')
    ctx.scale(1.28,1.28)
    ctx.lineCap=ctx.lineJoin='round'
    return ctx
  }
  function stone(rank,dark) {
    const step=3+Math.round(rank*17), key=step*2+Number(dark)
    if (cache.has(key)) return cache.get(key)
    const r=step/20, face=layer(), light=layer()
    face.clip(outline); light.clip(outline)
    face.fillStyle='#e1e0de'; face.fillRect(0,0,100,100)
    if (marble.naturalWidth) face.drawImage(marble,0,0,100,100)
    if (!dark) { face.fillStyle='rgba(99,92,74,.11)'; face.fillRect(0,0,100,100) }
    const gold=face.createLinearGradient(0,45,83,31)
    art.gradient.forEach((color,i)=>gold.addColorStop(art.locations[i],color))
    const cracks = new Path2D()
    for (const {a,b,w,points} of veins) {
      if (r<=a) continue
      const f=clamp((r-a)/(b-a)), index=f*(points.length-1), i=Math.floor(index)
      const prefix=points.slice(0,i+1)
      if (i+1<points.length) prefix.push(points[i].map((v,j)=>v+(points[i+1][j]-v)*(index-i)))
      const line=path(prefix), weight=w*(.77+.7*r)*(.72+.28*f)
      face.lineWidth=weight+.54*f; face.strokeStyle='#917534'; face.stroke(line)
      face.lineWidth=weight*.84; face.strokeStyle=gold; face.stroke(line)
      cracks.addPath(line)
    }
    light.shadowBlur=5.76; light.shadowColor='#ffad00'
    light.strokeStyle='#ffc91ee6'; light.lineWidth=1.55+2.65*r; light.stroke(cracks)
    light.shadowBlur=0; light.strokeStyle='#fffac4'; light.lineWidth=.76+.92*r; light.stroke(cracks)
    const plate=layer()
    if (r<=.42) plate.drawImage(face.canvas,0,0,100,100)
    else for (const {dx,dy,start,shade,mask} of shards) {
      const gap=.63*smooth(start,.998,r)
      plate.save(); plate.translate(dx*gap,dy*gap); plate.clip(mask)
      plate.drawImage(face.canvas,0,0,100,100)
      plate.globalCompositeOperation='source-atop'
      plate.fillStyle=shade<0?'#695940':'#fff'; plate.globalAlpha=Math.abs(shade)*gap*1.6
      plate.fillRect(0,0,100,100); plate.restore()
    }
    const entry=path([[0,50],[4,50],[7,47.8],[10.5,43.35]])
    plate.strokeStyle=dark?'#f2c238':'#cca338'; plate.lineWidth=2.26+1.25*r; plate.stroke(entry)
    plate.strokeStyle='#ffe055'; plate.lineWidth=1.16+.88*r; plate.stroke(entry)
    const result={face:plate.canvas,glow:light.canvas}
    cache.set(key,result)
    return result
  }

  // Each sampled fleck starts on a letter stroke, then follows the same curve
  // as the stream beneath it. Avoid any pixel reads during drag and animation.
  const glyphs = new Map()
  const font='bold 12px Georgia, serif'
  function specks(char) {
    if (glyphs.has(char)) return glyphs.get(char)
    const mask=document.createElement('canvas')
    mask.width=23; mask.height=19
    const ctx=mask.getContext('2d')
    ctx.translate(11.5,9.5); ctx.scale(1/.65,1/.65)
    ctx.font=font; ctx.textAlign='center'; ctx.textBaseline='middle'; ctx.fillText(char,0,0)
    const data=ctx.getImageData(0,0,23,19).data, pixels=[]
    for(let i=0;i<23*19;i+=2) if(data[4*i+3]>80) {
      pixels.push([(i%23-11)*.65,(Math.floor(i/23)-9)*.65,noise(i*1.57+63),noise(i+441)])
    }
    const points=pixels.length<=40 ? pixels : Array.from({length:40},(_,i)=>pixels[Math.floor((i+.5)*pixels.length/40)])
    glyphs.set(char,points)
    return points
  }
  const grains=Array.from({length:1024},(_,i)=>({
    start:fract(i*.61803398875+.137), height:2*noise(i*5+1)-1, speed:.96+.08*((i*37)%101)/100,
    radius:.27+.56*noise(i*5+2), opacity:.21+.74*noise(i*5+3)
  }))
  function hue(rank,count,dark) {
    const palette=dark ? [0x397aff,0xaf48ff,0xffea00,0xff8000,0xff2424] :
      [0x003cff,0x8900ff,0xa87800,0xd95a00,0xff0000]
    if (count>5) palette.splice(4,0,0xff4000)
    const n=rank*(palette.length-1), i=Math.min(Math.floor(n),palette.length-2), t=smooth(.35,.65,n-i)
    const rgb=[16,8,0].map(k=>Math.round(((palette[i]>>k)&255)*(1-t)+((palette[i+1]>>k)&255)*t))
    return 'rgb('+rgb.join(',')+')'
  }

  function drawStream(ctx,state,rank,center) {
    const {width,count,dark,distance,outflow,retreat}=state
    const end=center-9, length=Math.min(end*.68,30+28*rank), start=end-length
    const half=(Math.max(3,count)-1)*rank/2, outer=Math.max(1,half)
    const entry=Math.min(10.5,14/outer), exit=Math.min(3.8,6.2/outer)
    const bend=entry*(1.11+.13*Math.sin(distance*.024)), neck=exit*(1.08+.24*Math.cos(distance*.024))
    const fade=smooth(0,.12,retreat)*(1-smooth(.58,1,retreat))
    const fraction=x=>clamp((x-start)/length)
    const yAt=(t,lane)=>{
      const u=1-t
      return 22+lane*(u*u*(u*entry+3*t*bend)+t*t*(3*u*neck+t*exit))
    }
    const wave=x=>Math.sin(x*.043-distance*.016+.6)*(1.4+2.8*rank)+.83*Math.sin(x*.079-distance*.007)
    const lanes=[]
    for(let i=0;i<Math.ceil(half);i++) {
      const offset=half-i, opacity=smooth(0,.4,offset)
      if(opacity>.01) lanes.push([-offset,opacity],[offset,opacity])
    }
    const middle=1-smooth(0,.43,Math.abs(half-Math.round(half)))
    if (middle>.01) lanes.push([0,middle])
    lanes.sort(([a],[b])=>a-b)
    const bright=lanes.filter(([,v])=>v>=.45).map(([v])=>v)
    const channel=spread=>bright[Math.min(bright.length-1,Math.floor((spread+1)*.5*bright.length))]??0
    const layers=Array.from({length:6},()=>new Path2D())
    function dust(x,y,r,opacity,tail=0) {
      if(opacity<=.018 || r<=0) return
      const size=r*Math.min(1,opacity*10), p=layers[Math.min(5,Math.floor(opacity*6))]
      if (size<.78 && !tail) p.rect(x-.886*size,y-.886*size,1.772*size,1.772*size)
      else { p.moveTo(x+size,y); p.ellipse(x-tail*.5,y,size+tail*.5,size,0,0,Math.PI*2) }
    }
    const peak=rank**4, total=Math.min(1024,width)*(.29+.48*rank+.22*peak)
    for(let i=0;i<total;i++) {
      const p=grains[i], x=(p.start*width+distance*p.speed)%width
      if(x>=end) continue
      const t=fraction(x), pull=smooth(0,.64,t)
      const y=22+p.height*(5.2+8.4*rank)+wave(x)*.49
      const light=(.61+.22*peak+.23*pull)*(1-pull*fade)
      dust(x,y+(yAt(t,channel(p.height))-y)*pull,p.radius*(1.08+.19*peak),
        p.opacity*smooth(0,10,x)*Math.min(1,total-i)*light, i%5===0?peak*(1-pull*.8)*3:0)
    }
    const force=Math.min(1,end/18)*(1-.55*fade)
    const gold=ctx.createLinearGradient(start,22,end,22)
    ;['#fdd01700','#fdd0176b','#fdd017eb','#ffeb9c'].forEach((color,i)=>gold.addColorStop(i/3,color))
    ctx.save(); ctx.strokeStyle=gold; ctx.lineWidth=.66+.26*rank
    lanes.forEach(([lane,opacity],i)=>{
      ctx.globalAlpha=opacity*force
      ctx.beginPath(); ctx.moveTo(start,22+lane*entry)
      ctx.bezierCurveTo(start+length/3,22+lane*bend,end-length/3,22+lane*neck,end,22+lane*exit)
      ctx.stroke()
      for(let k=0;k<4;k++) {
        const p=grains[i*4+k], u=fract(p.start+distance*.012*p.speed)
        dust(start+length*u,yAt(u,lane),.49+p.radius*.58,force*opacity*(.22+u*.78),rank*1.4)
      }
    })
    if (retreat<1) for(let i=0;i<54;i++) {
      const p=grains[i], t=(retreat-p.start*.31)/.69
      if(t<=0||t>=1) continue
      const travel=t*(2-t), x=end-Math.min(end,48+18*rank)*travel*(.51+.49*p.opacity)
      const y=22+p.height*(2+10*travel)+Math.sin(t*6+p.start*7)*travel
      dust(x,y,p.radius+.26,(1-smooth(.45,1,t))*smooth(0,6,x)*(.52+p.opacity*.48))
    }
    ctx.beginPath(); ctx.rect(0,0,end,44); ctx.clip()
    ctx.font=font; ctx.textAlign='center'; ctx.textBaseline='middle'
    const ink=hue(rank,count,dark)
    for(const far of [true,false]) {
      const density=far?rank*.83-.19:1
      if(density<=0) continue
      const chars=far?art.back:art.front, spacing=far?20.5:16.4
      const travel=far?distance*.47+6:distance*.79
      for(let i=-1;i<=Math.ceil(end/spacing);i++) {
        const id=i-Math.floor(travel/spacing), seed=id+(far?15.463:.115)
        const x=i*spacing+travel%spacing+(noise(seed*19)-.5)*(far?9.6:5.4)
        if(x<=0 || x>=end) continue
        const char=chars[(id%chars.length+chars.length)%chars.length]
        const presence=far?smooth(0,.13,density-fract(seed*.61803398875)):1
        if(!presence) continue
        const depth=noise(seed*23.9), spread=2*noise(seed*37.1)-1, lane=channel(spread)
        const scatter=far?(spread<0?-1:1)*(9+4.2*Math.abs(spread)):spread*(3.35+3.45*rank)
        const t=fraction(x), pull=smooth(0,.48,t), y0=22+scatter+wave(x)*(far?.39:.84)
        const y=y0+(yAt(t,lane)-y0)*pull, size=far?.53+.21*depth:.79+.3*depth+.08*rank
        const weight=presence*smooth(0,9,x)*(far?.2+.24*depth:.65+.34*depth)*(1-pull*fade)
        const molten=smooth(.04,.34,t), shrink=1-.82*smooth(.29,.9,t)
        if(t<.83) {
          ctx.save(); ctx.translate(x,y)
          ctx.rotate((noise(seed*13)-.5)*(far?.58:.39)*(1-pull))
          ctx.scale(size*shrink,size*shrink)
          const alpha=weight*(1-smooth(.49,.83,t))
          ctx.globalAlpha=alpha*(1-molten); ctx.fillStyle=ink; ctx.fillText(char,0,0)
          ctx.globalAlpha=alpha*molten; ctx.fillStyle='#fdd017'; ctx.fillText(char,0,0)
          ctx.restore()
        }
        if(t<=.38) continue
        for(const [sx,sy,delay,drift] of specks(char)) {
          const s=smooth(.38+.15*delay,.89,t), px=x+sx*size*shrink*(1-s)+s*(1.3+5.5*drift)
          if(px>=end) continue
          const py=(y+sy*size*shrink)*(1-s)+yAt(fraction(px),lane)*s
          dust(px,py,(.47+.25*drift)*size*(1-.3*s),
            weight*smooth(.38,.64,t)*(1-.18*s)*smooth(0,2,end-px))
        }
      }
    }
    ctx.restore()
    const rim=13.6, reach=Math.min(width-center-rim,24+16*rank), n=20+24*rank
    for(let i=0;i<n;i++) {
      const p=grains[72+i], t=fract(p.start+outflow*p.speed), age=t*(1.3-.3*t)
      const angle=p.height*Math.PI/2, dx=Math.cos(angle), dy=Math.sin(angle)
      const x=center+dx*(rim+reach*age*(.58+.48*p.radius))
      const y=22+dy*(rim+6.9*age)+dx*(2*p.opacity-1)*Math.sin(Math.PI*t)*2.2
      dust(x,y,p.radius+.17,smooth(0,.09,t)*(1-smooth(.22,1,t))*Math.min(1,n-i)*(.36+.59*p.opacity))
    }
    ctx.save()
    layers.forEach((layer,i)=>{
      ctx.globalAlpha=(i+.6)/6
      ctx.fillStyle=(i%2===0 && !dark)?'#c7991c':(i===4?'#ffeb9c':'#fdd017')
      ctx.fill(layer)
    })
    ctx.restore()
  }

  const rails=new Map()
  let ticket=0
  function draw(s,now) {
    const {canvas,ctx,count,width,pad,travel,dark}=s
    if(!width) return
    const still=reduceMotion(), dt=still?0:Math.max(0,Math.min(.05,(now-s.last)/1000))
    s.last=now
    const u=still?1:clamp((now-s.start)/s.duration), tail=(1-u)**3
    const rank=s.tracking?s.tracking.rank:s.target+(s.from-s.target)*tail*(s.released?1:1+3*u)
    const center=pad+rank*travel, span=Math.max(center,Math.min(68,width))
    const speed=span*(.34+.45*rank+.14*rank**4)
    s.speed+=(speed-s.speed)*(1-(1-clamp(dt/.12))**3)
    s.distance+=dt*s.speed
    s.outflow+=dt*(.44+.5*rank)
    s.pulse+=dt*(.35+1.35*rank*rank)
    s.retreat=still?1:clamp((now-s.lowered)/440)
    s.rank=rank
    const intensity=still?rank:s.intensity+(rank-s.intensity)*Math.min(1,dt*(s.tracking?25:20))
    s.intensity=intensity
    const lift=still?1:clamp((now-s.raised)/440)
    const light=still?.55:Math.max(.5-.5*Math.cos(2*Math.PI*s.pulse),Math.sin(Math.PI*lift))
    ctx.setTransform(canvas.width/width,0,0,canvas.height/44,0,0)
    ctx.clearRect(0,0,width,44)
    ctx.fillStyle=dark?'#98989e8c':'#84848b8c'
    for (let i=1;i<count;i++) {
      const x=pad+i*s.step
      if(x>center+.1) { ctx.beginPath(); ctx.arc(x,22,2,0,Math.PI*2); ctx.fill() }
    }
    drawStream(ctx,s,rank,center)
    const frame=stone(intensity,dark)
    ctx.save(); ctx.shadowColor='rgba(0,0,0,.14)'; ctx.shadowBlur=3; ctx.shadowOffsetY=1
    ctx.drawImage(frame.face,center-16,6,32,32); ctx.restore()
    ctx.globalAlpha=s.target===1?1:clamp(.12+.45*intensity**2+light*(.25+.14*intensity)+(s.tracking?.06:0))
    ctx.drawImage(frame.glow,center-16,6,32,32); ctx.globalAlpha=1
  }
  function measure(s) {
    const width=s.canvas.clientWidth, available=Math.max(0,width-32)
    const margin=Math.min(44,available*.145,Math.max(Math.min(27,available*.105),(available-(s.count-1)*44)/2))
    s.width=width; s.pad=16+margin; s.travel=Math.max(0,width-2*s.pad)
    s.step=s.travel/(s.count-1)
    const scale=Math.min(4,Math.max(2,devicePixelRatio))
    s.canvas.width=Math.round(width*scale); s.canvas.height=Math.round(44*scale)
    s.labels.forEach((button,i)=>{
      button.style.left=(s.pad+i*s.step)+'px'
      button.style.width=Math.max(24,Math.min(2*s.pad,s.step))+'px'
    })
    draw(s,performance.now())
  }
  function retarget(s,index,drag,release=false) {
    const now=performance.now(), next=index/(s.count-1)
    if(next>s.target) { s.raised=now; s.lowered=-Infinity }
    if(next<s.target) { s.lowered=now; s.raised=-Infinity }
    s.tracking=drag; s.from=s.rank; s.target=next; s.start=now; s.released=release
    s.duration=release?160:270+140*Math.abs(next-s.from)
    draw(s,now)
  }
  function choose(s,index,drag=null,release=false) {
    const input=s.input
    if(Number(input.value)!==index) {
      input.value=String(index)
      input.dispatchEvent(new Event('input',{bubbles:true}))
    }
    // The light/dark pair shares the live position, including sub-detent motion.
    for(const other of rails.values()) if(other.input.dataset.input===input.dataset.input &&
        other.input.dataset.model===input.dataset.model) retarget(other,index,drag,release)
  }
  function bind(s) {
    const {canvas,input,count}=s
    s.labels.forEach((label,i)=>label.addEventListener('click',e=>{
      e.stopPropagation(); choose(s,i)
    }))
    canvas.onpointerdown=event=>{
      if(!event.isPrimary || event.button!==0 || !s.step || canvas.hasPointerCapture(event.pointerId)) return
      event.preventDefault()
      input.focus({preventScroll:true})
      canvas.setPointerCapture(event.pointerId)
      const xAt=e=>(e.clientX-canvas.getBoundingClientRect().left)*s.width/canvas.getBoundingClientRect().width
      const start=xAt(event), initial=Number(input.value), delta=start-s.pad-initial*s.step
      const offset=Math.abs(delta)<=Math.min(20,s.step*.45)?delta:0
      let time=event.timeStamp, prev=start, speed=0, moving=false, stop=initial
      function move(e,ending=false) {
        if(e.pointerId!==event.pointerId) return
        const x=xAt(e)
        if(!moving && Math.abs(x-start)<5) {
          if(ending && Math.abs(e.clientY-event.clientY)<12)
            choose(s,Math.round(clamp((x-s.pad)/s.travel)*(count-1)))
          return
        }
        moving=true
        const dt=(e.timeStamp-time)/1000
        if(dt>0) speed+=(Math.abs(x-prev)/Math.max(dt,1/240)-speed)*Math.min(1,dt/.035)
        time=e.timeStamp; prev=x
        const raw=clamp((x-offset-s.pad)/s.travel)*(count-1), fast=clamp((speed-100)/460)
        const margin=Math.min(.075,4/s.step)*(1-.7*fast)
        if(raw>stop+.5+margin) stop=Math.round(raw-margin)
        else if(raw<stop-.5-margin) stop=Math.round(raw+margin)
        const distance=(raw-Math.round(raw))*s.step
        const u=clamp(Math.abs(distance)/Math.min(26,.5*s.step))
        const pull=.78*(1-.86*fast)*distance*(1-u*u)**2
        choose(s,stop,ending?null:{rank:(raw-pull/s.step)/(count-1)},ending)
      }
      canvas.onpointermove=e=>move(e)
      canvas.onpointerup=e=>move(e,true)
      canvas.onlostpointercapture=()=>{
        if(s.tracking) choose(s,Number(input.value),null,true)
        canvas.onpointermove=canvas.onpointerup=canvas.onlostpointercapture=null
      }
    }
  }
  const resize=new ResizeObserver(entries=>{
    for(const {target} of entries) if(rails.has(target)) measure(rails.get(target))
  })
  const visible=new IntersectionObserver(entries=>{
    for(const {target,isIntersecting} of entries) if(rails.has(target)) rails.get(target).visible=isIntersecting
    schedule()
  })
  function schedule() {
    if(!ticket && !document.hidden && !reduceMotion() && [...rails.values()].some(s=>s.visible))
      ticket=requestAnimationFrame(tick)
  }
  function tick(now) {
    ticket=0
    if(document.hidden || reduceMotion()) return
    for(const s of rails.values()) if(s.visible && s.canvas.isConnected) draw(s,now)
    schedule()
  }
  document.addEventListener('visibilitychange', schedule)
  marble.onload=()=>{
    cache.clear()
    for(const s of rails.values()) draw(s,performance.now())
  }
  marble.src=art.marble
  return {
    refresh() {
      visible.disconnect(); resize.disconnect(); rails.clear()
      for (const canvas of document.querySelectorAll('canvas[data-rail]')) {
        const parent=canvas.parentElement, input=parent.querySelector('input')
        const count=Number(input.max)+1, rank=Number(input.value)/(count-1)
        const dark=canvas.closest('[data-scheme]').dataset.scheme==='dark'
        const state={canvas,input,count,dark,labels:parent.querySelectorAll('.stops button'),ctx:canvas.getContext('2d'),
          speed:0,distance:12,outflow:0,pulse:0,lowered:-Infinity,raised:-Infinity,
          from:rank,target:rank,intensity:rank,rank,last:performance.now(),start:0,duration:1}
        rails.set(canvas,state)
        bind(state); measure(state); resize.observe(canvas); visible.observe(canvas)
      }
    },
    select(input,index) {
      const s=rails.get(input.parentElement.querySelector('canvas'))
      if(s) retarget(s,index,null)
    }
  }
})()
