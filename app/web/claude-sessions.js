// Claude 会话：她脚下的牌子（index.html）和展开的面板（claude-hud.html）共用的判断、写法，还有她对会话说的话。
// 会话 { pid, name, status, since, started, prompted, pose, tokens } 由外壳读好（ClaudeSessions.swift）
;(function (root) {
  const RECENT = 10 * 60e3   // 干完多久以内还算「刚干完」
  const ORDER = ['ask', 'work', 'bad', 'done', 'idle']
  const DOING = { reading: '读文件', writing: '写代码', running: '跑命令', searching: '查资料', drawing: '画图', delegating: '派子任务', compacting: '整理上下文' }

  // 忙闲以 Claude Code 自己记的为准，钩子的姿态只用来说「在做什么」：你按 Esc 打断时没有钩子，姿态会停在干活
  function kind(s, now) {
    if (s.status === 'waiting') return 'ask'
    if (s.status !== 'idle') return 'work'   // busy；shell：回答完了，后台命令还在跑
    if (!s.prompted || now - s.since > RECENT) return 'idle'
    return s.pose === 'oops' ? 'bad' : 'done'
  }
  const LABEL = { ask: () => '等你回答', work: s => s.status === 'shell' ? '后台在跑' : DOING[s.pose] || (s.pose === 'asking' ? '干活中' : '思考中'), bad: () => '出错了', done: () => '干完了', idle: () => '闲着' }
  const label = s => LABEL[s.kind](s)
  const sorted = (list, now) => list.map(s => ({ ...s, kind: kind(s, now) })).sort((a, b) => ORDER.indexOf(a.kind) - ORDER.indexOf(b.kind) || a.started - b.started)

  function span(ms) {
    const s = Math.max(0, Math.floor(ms / 1000)), m = Math.floor(s / 60), h = Math.floor(m / 60)
    return s < 60 ? `${s} 秒` : m < 60 ? `${m} 分钟` : h < 24 ? `${h} 小时` : `${Math.floor(h / 24)} 天`
  }
  const clock = ms => { const s = Math.max(0, Math.floor(ms / 1000)), m = Math.floor(s / 60) % 60, h = Math.floor(s / 3600), p = n => String(n).padStart(2, '0')
    return h ? `${h}:${p(m)}:${p(s % 60)}` : `${m}:${p(s % 60)}` }

  // ask / done / bad：会话变成这样时说；peek_*：鼠标停在面板那一行上；jump：点了跳过去；allow / deny：在桌面卡片上点了
  const SAY = {
    claude: {
      ask: ['「{0}」在等你点头，快去', '喂，「{0}」等着你呢'],
      done: ['「{0}」做好了，还不快去看', '「{0}」搞定，夸我'],
      bad: ['「{0}」出错了……才不怪我', '「{0}」卡住了，你去看看'],
      peek_ask: ['这个在等你，别让本小姐干站着', '就差你一句话了'],
      peek_work: ['这个啊，本小姐正忙着呢', '别催，做着呢'],
      peek_done: ['这个早就做好了', '做完了，去验收吧'],
      peek_bad: ['这、这个是意外！', '这个出了点岔子，去看看'],
      peek_idle: ['这个闲着，有活就说', '它在等你开口呢'],
      jump: ['这边，跟紧了', '哼，带你过去'],
      allow: ['准了？那本小姐动手了', '算你爽快'],
      deny: ['不准就不准……哼', '好吧，听你的'],
    },
    other: {
      ask: ['「{0}」在等你回答'], done: ['「{0}」做好了'], bad: ['「{0}」出错了，去看看吧'],
      peek_ask: ['这个在等你回答'], peek_work: ['这个正在做'], peek_done: ['这个做好了'], peek_bad: ['这个出错了'], peek_idle: ['这个闲着'],
      jump: ['带你过去'], allow: ['好，这就去做'], deny: ['好，那先不做'],
    },
  }
  const lines = (character, key) => (SAY[character] || SAY.other)[key]

  root.ClaudeSessions = { sorted, label, span, clock, lines }
})(window)
