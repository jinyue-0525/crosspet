// 派活的纸飞机：Claude 和 Codex 用 pai 或 hcom 互相派活时，派的那只扔出一架，接的那只接住；做完再飞回来。
// 时机由钩子认（crosspet-hook.py 的 pai_mail），写在状态的 mail 里：{ way: 'out' 扔出 / 'in' 接住, kind: 'task' 活 / 'reply' 结果 }
'use strict'
globalThis.PaperPlane = (() => {
  const L = s => s.split('|')
  const LINES = {
    claude: {
      'out-task': L('喂，这个交给你了|本小姐忙，你来做|做仔细点，别丢我脸'), 'in-task': L('哼，又来求我了？|拿来，我看看|就帮你这一次'),
      'out-reply': L('做好了，还不谢我|拿去，不用太感激|哼，小事一桩'), 'in-reply': L('总算回来了，真慢|哼，让我检查一下|拿来，做得怎么样'),
    },
    'claude-saint': {
      'out-task': L('本圣女命你去办|按规矩，交给你了'), 'in-task': L('准了，呈上来|又要本圣女出手？'),
      'out-reply': L('办妥了，还不谢恩|拿去，合乎规矩'), 'in-reply': L('呈上来，我要过目|哼，还算准时'),
    },
    gpt: {
      'out-task': L('这个，你来。|接着。'), 'in-task': L('嗯。放着。|收到。|我看看。'),
      'out-reply': L('做完了。|给你。|好了。'), 'in-reply': L('嗯，看到了。|我看看。'),
    },
    '*': { 'out-task': L('这个拜托你啦|接住～'), 'in-task': L('收到！|接到啦'), 'out-reply': L('做完啦，给你|好了～'), 'in-reply': L('回来啦！|我看看～') },
  }
  // 路线按 #stage 的 250×241 画：扔出从手边绕个小圈往右上飞走，接住从左上飘下来落到手里。
  // 别的桌宠默认排在主桌宠左边，所以主桌宠往左扔、从左接，旁边那只往右扔、从右接（反着的就左右翻转）
  const ROUTE = {
    out: 'M150 130 C178 152 218 138 214 100 S150 62 172 34 S236 8 272 -26',
    in: 'M-24 -24 C36 -14 92 10 80 52 S22 88 58 118 S104 138 126 130',
  }
  const COLOR = { task: ['#ffffff', '#cfe0ff', '#7aa7ff'], reply: ['#fff6d6', '#ffcf7a', '#f0a83c'] }   // 亮面、暗面、尾迹：活是蓝白，结果是暖黄
  const MS = 1900, HOLD = 4500
  let held = { line: '', until: 0 }

  function fly(stage, { way, kind }, isMain) {
    const box = document.createElement('div'), [light, dark, trail] = COLOR[kind]
    box.className = 'paper-plane'
    if ((way === 'out') === isMain) box.style.transform = 'scaleX(-1)'
    box.innerHTML = `<svg viewBox="0 0 250 241"><mask id="planeTrail" maskUnits="userSpaceOnUse" x="-40" y="-40" width="340" height="300"><path d="${ROUTE[way]}" pathLength="1" stroke="#fff" stroke-width="8" fill="none" stroke-dasharray="1" stroke-dashoffset="1"/></mask>` +
      `<path d="${ROUTE[way]}" mask="url(#planeTrail)" stroke="${trail}" stroke-width="2.4" stroke-linecap="round" stroke-dasharray="1 7" fill="none"/></svg>` +
      `<i style="offset-path:path('${ROUTE[way]}')"><svg viewBox="-20 -14 40 28"><g stroke="#4a2418" stroke-width="1.8" stroke-linejoin="round"><path d="M18 0 L-16 -11 L-8 1Z" fill="${light}"/><path d="M18 0 L-8 1 L-13 11Z" fill="${dark}"/></g></svg></i>`
    stage.append(box)
    const timing = { duration: MS, easing: way === 'out' ? 'ease-in' : 'ease-out', fill: 'both' }
    box.querySelector('mask path').animate({ strokeDashoffset: [1, 0] }, timing)
    box.querySelector('i').animate({ offsetDistance: ['0%', '100%'] }, timing)
    box.querySelector('i').animate({ opacity: [0, 1, 1, 0], offset: [0, 0.08, 0.88, 1] }, timing)
    box.animate({ opacity: [1, 0] }, { delay: MS - 100, duration: 500, fill: 'forwards' }).onfinish = () => box.remove()
  }
  // 飞的同时说一句；接下来几秒换动作时也先说这句，不被动作自己的台词盖掉
  function start(stage, mail, wearing, character, isMain) {
    fly(stage, mail, isMain)
    const list = (LINES[wearing] || LINES[character] || LINES['*'])[`${mail.way}-${mail.kind}`]
    held = { line: list[Math.floor(Math.random() * list.length)], until: Date.now() + HOLD }
    return held.line
  }
  return { start, line: () => Date.now() < held.until ? held.line : '' }
})()
