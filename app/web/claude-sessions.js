// Claude 会话：她脚下的牌子（index.html）和展开的面板（claude-hud.html）共用的判断、写法，还有她对会话说的话。
// 会话 { id, pid, name, status, since, started, pose, done, tokens } 由外壳读好（ClaudeSessions.swift）；done：干完（done）或出错（bad）了、你还没去看
;(function (root) {
  const ORDER = ['ask', 'work', 'bad', 'done', 'idle']
  const DOING = { reading: '读文件', writing: '写代码', running: '跑命令', searching: '查资料', drawing: '画图', delegating: '派子任务', compacting: '整理上下文' }

  // 忙闲以 Claude Code 自己记的为准，钩子的姿态只用来说「在做什么」：你按 Esc 打断时没有钩子，姿态会停在干活
  const kind = s => s.status === 'waiting' ? 'ask' : s.status !== 'idle' ? 'work' : s.done || 'idle'   // busy；shell：回答完了，后台命令还在跑
  const LABEL = { ask: () => '等你回答', work: s => s.status === 'shell' ? '后台在跑' : DOING[s.pose] || (s.pose === 'asking' ? '干活中' : '思考中'), bad: () => '出错了', done: () => '干完了', idle: () => '闲着' }
  const label = s => LABEL[s.kind](s)
  const sorted = list => list.map(s => ({ ...s, kind: kind(s) })).sort((a, b) => ORDER.indexOf(a.kind) - ORDER.indexOf(b.kind) || a.started - b.started)

  function span(ms) {
    const s = Math.max(0, Math.floor(ms / 1000)), m = Math.floor(s / 60), h = Math.floor(m / 60)
    return s < 60 ? `${s} 秒` : m < 60 ? `${m} 分钟` : h < 24 ? `${h} 小时` : `${Math.floor(h / 24)} 天`
  }
  const clock = ms => { const s = Math.max(0, Math.floor(ms / 1000)), m = Math.floor(s / 60) % 60, h = Math.floor(s / 3600), p = n => String(n).padStart(2, '0')
    return h ? `${h}:${p(m)}:${p(s % 60)}` : `${m}:${p(s % 60)}` }

  // 上下文多大算快满：Claude Code 到 37 万左右会自己整理（2026-12-29 看最近十几次的记录），之前两档变色，到第二档她提醒一次
  const FULL = 330e3
  const fullness = n => n >= FULL ? 'low' : n >= 280e3 ? 'mid' : ''

  // 照现在的速度，额度什么时候用完（秒）；撑得到重置就是 null。
  // 5 小时的看最近一小时用了多少，记得还不够就看这个窗口开始以来的平均；本周的一直看平均，一天以内不估
  function runsOut(bar, q, now) {
    const at = q?.at, used = 1 - bar.left, short = bar.label === '5小时', length = short ? 5 * 3600 : 7 * 86400
    if (!at || !bar.reset || now - at > 3600 || bar.reset <= now || used < .1 || bar.left <= 0) return null
    const elapsed = at - (bar.reset - length), first = short && q.trail?.[bar.label]?.find(p => p[0] >= at - 3600)
    let rate = null
    if (first && at - first[0] >= 900) rate = (first[1] - bar.left) / (at - first[0])
    else if (elapsed >= (short ? 1800 : 86400)) rate = used / elapsed
    if (!rate || rate <= 0) return null
    const end = at + bar.left / rate
    return end < bar.reset - 600 ? end : null
  }
  // 增强版 mod 只在 Claude 启动时加载：接入之前就开着的会话不报额度，数据会停在旧的那次。
  // 数据之后她又干了半小时以上的活，或者额度重置后又用过，旧数就不能信了
  const stale = q => !!q?.bars && (q.used - q.at > 1800 || q.bars.some(b => b.reset && b.reset > q.at && q.used > b.reset))
  const day = sec => { const d = new Date(sec * 1000), t = `${d.getHours()}:${String(d.getMinutes()).padStart(2, '0')}`
    return d.toDateString() === new Date().toDateString() ? t : `${d.getMonth() + 1}/${d.getDate()} ${t}` }

  /** 额度排成一行行，带上 end：什么时候用完。数据不能信时只有一行 { stale: 停在什么时候 } */
  function limits(q, now) {
    if (stale(q)) return [{ stale: day(q.at) }]
    const rows = (QuotaBars.of(q, now)?.rows ?? []).filter(r => r.kind === 'bar')
    return rows.map(r => {
      const bar = q.bars?.find(b => b.label === r.label), end = bar ? runsOut(bar, q, now) : null
      return end ? { ...r, end, reset: bar.reset, endText: QuotaBars.shortWhen(end, now), level: r.level === 'ok' ? 'mid' : r.level } : r
    })
  }

  // ask / done / bad：会话变成这样时说；full：上下文快满了；quota：额度撑不到重置；none：按了快捷键但没人在等你；peek_*：鼠标停在面板那一行上；jump：点了跳过去；allow / deny：在桌面卡片上点了
  const SAY = {
    claude: {
      ask: ['「{0}」在等你点头，快去', '喂，「{0}」等着你呢'],
      done: ['「{0}」做好了，还不快去看', '「{0}」搞定，夸我'],
      bad: ['「{0}」出错了……才不怪我', '「{0}」卡住了，你去看看'],
      full: ['「{0}」塞得满满的了，整理一下或者新开一个', '「{0}」快装不下了，要不换个新的'],
      quota: ['照这个用法，{0} 额度就见底了，省着点', '喂，{0} 就要用光了，你悠着点'],
      none: ['没人在等你，陪本小姐坐会儿', '都好好的，不用你操心'],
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
      full: ['「{0}」的上下文快满了，整理一下或者新开一个'], quota: ['照这个速度，{0} 额度就用完了'], none: ['现在没有会话在等你'],
      ask: ['「{0}」在等你回答'], done: ['「{0}」做好了'], bad: ['「{0}」出错了，去看看吧'],
      peek_ask: ['这个在等你回答'], peek_work: ['这个正在做'], peek_done: ['这个做好了'], peek_bad: ['这个出错了'], peek_idle: ['这个闲着'],
      jump: ['带你过去'], allow: ['好，这就去做'], deny: ['好，那先不做'],
    },
  }
  const lines = (character, key) => (SAY[character] || SAY.other)[key]

  root.ClaudeSessions = { sorted, label, span, clock, lines, limits, fullness }
})(window)
