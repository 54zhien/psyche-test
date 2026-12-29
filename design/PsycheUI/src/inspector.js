// The inspector follows the visible surface, even after navigation within a sample.
function inspector(d) {
  const {home,bubble,control,settings,composer,icon:marks}=tokens.native.dimensions
  const layer = d.panels.at(-1)
  const startingPoint = ['inbox','approvals','permission'].includes(layer)?'approval':
    layer==='models'?'models':layer?'sheet':d.route
  const descriptions = {
    home: ['会话首页','置顶区保留角色的完整轮廓。列表把等待授权、正在工作和上次失败放在摘要的位置。',[
      ['列表侧边距',home.rowInset],['置顶头像',home.starAvatarSize],['会话头像',home.rowAvatarSize],['底栏高度',home.pillHeight]
    ],'HomeDockMetrics','bot','点开右下角收件箱，处理小满的日历请求。'],
    chat: ['消息与输入','把工具授权放在输入栏上方。做出决定后，结果留在会话里，输入区域回到原有位置。',[
      ['消息侧边距',bubble.rowMargin],['气泡内边距',bubble.horizontal+' × '+bubble.vertical],['消息头像',bubble.avatarSize],['单行输入栏',composer.baseHeight]
    ],'BotBubbleMetrics','chat','点开行程卡片查看路线，或点顶部头像调整会话设置。'],
    models: ['模型选择','面板内只滚动模型列表。选中不同模型时，底部只提供该模型支持的思考选项。',[
      ['最小操作区',control.standard+' × '+control.standard],['操作图标',marks.action],['强调内框留白',tokens.proposal.glass.clearRimPt]
    ],'psychePanelPresentation','panels','切换到 DeepSeek V3，再切回 GPT-5，比较可选档位。'],
    settings: ['设置列表','分组标题帮助扫读，行内只保留当前值。长说明允许换行，二级页减少重复图标。',[
      ['页面侧边距',settings.pageInset],['分组间距',settings.sectionGap],['普通行最小高度',control.settingsRow],['开关行最小高度',control.settingsToggle]
    ],'PsycheSettingsSection','basics','打开「通用」，比较字号、透明度和动态效果。'],
    approval: ['单次授权','聊天、收件箱与 Bot 设置显示同一个请求。收起面板仍会保留待处理状态。',[
      ['按钮最小高度',control.standard],['透明边缘',tokens.proposal.glass.clearRimPt],['当前结果',copy[db.outcome],'']
    ],'PsycheFloatingGlassSurface','approvals','做出一次决定，再从另一个入口查看结果。'],
    sheet: ['悬浮面板','短任务随内容展开。二级选择完成后返回上一层，关闭面板保留原来的阅读位置。',[
      ['最小操作区',control.standard+' × '+control.standard],['操作图标',marks.action],['普通行最小高度',control.settingsRow]
    ],'PsycheFittedSheet','panels','下拉顶部把手收起一层，也可以按 Esc。']
  }
  const [title,summary,metrics,symbol,target,hint]=descriptions[startingPoint]
  return `<aside class="inspector" aria-label="当前界面说明">
    <h1>${title}</h1><p>${summary}</p>
    <dl>${metrics.map(([role,value,unit=' pt'])=>`<div><dt>${role}</dt><dd>${esc(value)}${unit}</dd></div>`).join('')}</dl>
    <code>${symbol}</code><p class="interaction-hint">${hint}</p>
    ${button('jump:'+target,'查看'+chapters[target][0]+'组件',icon(chapters[target][1],18)+'查看'+chapters[target][0]+icon('chevron_right',15),'related')}
    </aside>`
}
