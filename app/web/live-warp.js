// 会动的动作图：不拆图，把整张立绘在显卡里轻轻变形——头发飘、呼吸、歪头、转头、眨眼、眼神移动、裙摆轻晃。
// Claude、GPT 和豆包的每套衣服、和她们有关的彩蛋都用它，只有 Claude 原版待机除外（live-pose.js 有拆层的）。live/<角色>/<动作>.js 是由立绘生成的：
// 图（data: 地址，file:// 的图进不了 WebGL）+ 下巴、双眼的位置，lids.js 是闭着的眼睛；没有对应文件的立绘照旧不动
window.LiveWarp = (() => {
  const URLS = /\/characters\/((?:egg-)?(?:claude|gpt|doubao)(?:-\w+)?|egg-deepseek-(?:feed|star))\/([\w-]+)\.webp/
  const PAD = 48, FULL = 30, REST = 20, KEEP = 8   // 四周留边（立绘像素）；帧率：平时、闲着久了或省电；留着几张图
  // 心情决定怎么动。pace 头发快慢，hair 飘的幅度，breath 呼吸周期（秒）和深浅，roll 歪头、sway 晃身子、turn 转头的幅度，
  // look 眼神（wander 四处看、stare 盯着、read 一行行看、dart 来回扫），blink 隔几秒眨一次，shake 发抖（像素），nod 打瞌睡点头，kick 一上来先一惊
  const CALM = { pace: 1, hair: 1, breath: [3.6, 1], roll: 1, sway: 1, turn: 1, look: 'wander', blink: 4.1, shake: 0 }
  const MOODS = Object.entries({
    sleepy: [{ pace: .65, hair: .7, breath: [5.4, 1.9], roll: .5, sway: .5, turn: 0, look: 'stare', blink: 2.6, nod: true }, 'sleeping tired yawn greet_dawn greet_night'],
    angry: [{ pace: 1.9, hair: .75, breath: [1.7, 1.2], roll: .35, sway: .3, turn: .15, look: 'stare', blink: 6, shake: 1.1 }, 'annoyed puffed redhot'],
    happy: [{ pace: 1.3, hair: 1.35, breath: [2.6, 1.2], roll: 1.45, sway: 2, turn: 1, look: 'wander', blink: 3.4 },
      'happy proud hum pat clawd starspin forgiven stretch update bye roll_call friend_up pop escape greet_morning fest_ reset'],
    focus: [{ pace: .8, hair: .75, breath: [4.2, .9], roll: .4, sway: .4, turn: .3, look: 'read', blink: 5 }, 'thinking reading writing drawing searching'],
    busy: [{ pace: 1.7, hair: 1.2, breath: [1.9, 1.1], roll: .9, sway: 1.3, turn: .8, look: 'dart', blink: 2 }, 'running busy_ swamped_ compact'],
    shock: [{ pace: 1.35, hair: 1.1, breath: [2, 1.3], roll: .6, sway: .6, turn: .4, look: 'stare', blink: 2.4, shake: .45, kick: true }, 'surprised oops dizzy caught'],
  }).flatMap(([, [mood, names]]) => names.split(' ').map(n => [n, { ...CALM, ...mood }]))
  const moodOf = pose => MOODS.find(([n]) => pose.startsWith(n))?.[1] || CALM
  const figure = document.getElementById('figure'), body = document.getElementById('body')
  const lids = {}           // 每套衣服闭着的眼睛
  const cache = new Map()   // 立绘地址 → 准备好的图；null = 这张没有会动的
  let gl = null, canvas = null, U = null, model = null, url = '', limits = { hidden: false, slow: false }, aside = 0   // aside：往旁边看，-1 左、1 右
  let raf = 0, last = 0, clock = Math.random() * 100, born = 0, timer = 0, incoming = null, queue = Promise.resolve()

  const VERT = `#version 300 es
in vec2 a; uniform vec2 size; uniform float pad; out vec2 p;
void main() { p = vec2(a.x, 1. - a.y) * (size + 2. * pad) - pad; gl_Position = vec4(a * 2. - 1., 0, 1); }`
  const FRAG = `#version 300 es
precision highp float;
in vec2 p; out vec4 o;
uniform sampler2D art, mask, lids;
uniform vec2 size, chin, face, turn, gaze, pin; uniform float s, amp, t, wave, shake, breath, roll, swing, sway, blink;
uniform vec4 eyes[2];   // x, y, 倾斜；0 闭着、1 只动眼神、2 还会眨眼
uniform vec2 lidAt[2], lidSize;   // 闭眼图里双眼的位置（取自待机的眨眼立绘，按这张图里眼睛的位置和倾斜贴上去）
vec2 shift(vec2 q) {
  vec2 d = vec2(0);
  float H = size.y, hair = texture(mask, q / size).r, high = 1. - q.y / H;
  d.x += sway * 7. * high * high + shake * high;
  d.y -= breath * 3.2 * (1. - smoothstep(chin.y, chin.y + 150. * s, q.y));
  float head = 1. - smoothstep(chin.y - 20., chin.y + 55. * s, q.y);
  float hang = mix(head, 1. - smoothstep(chin.y - 20., H, q.y), hair);
  vec2 r = q - chin;
  d += roll * vec2(-min(r.y, 0.) * head, r.x * hang);
  vec2 f = (q - face) / (vec2(165, 140) * s);
  d += turn * vec2(9, 6) * s * exp(-dot(f, f) * 1.1) * head;
  float k = clamp((q.y - chin.y + 90. * s) / (H - chin.y + 90. * s), 0., 1.), tip = pow(k, 1.4) * hair * wave;
  d.x += tip * (9. * sin(t * 1.55 - k * 3. + q.x * .006) + 4. * sin(t * 2.6 - k * 5.5 + q.x * .013) + swing);
  d.y += tip * 2.4 * sin(t * 1.9 - k * 3. + q.x * .01);
  d.x += 3.2 * sin(t * 1.3 - 1.) * smoothstep(.66, .92, q.y / H) * smoothstep(.1, .34, abs(q.x - chin.x) / size.x) * (1. - hair);
  // 贴着屏幕边、被裁平的那一侧不能离开边
  d.x *= mix(1., smoothstep(0., 120., q.x), pin.x) * mix(1., smoothstep(0., 120., size.x - q.x), pin.y);
  return d * amp;
}
void main() {
  vec2 q = p - shift(p); q = p - shift(q);
  vec4 shut = vec4(0);
  for (int i = 0; i < 2; i++) {
    vec4 e = eyes[i];
    if (e.w < .5) continue;
    float c = cos(e.z), n = sin(e.z);
    vec2 u = mat2(c, -n, n, c) * (q - e.xy) / s, v = u;
    vec4 lid = texture(lids, (lidAt[i] + u) / lidSize) * blink * step(1.5, e.w);
    v -= gaze * amp * (1. - smoothstep(9., 25., length(v - vec2(0, 1))));
    q += mat2(c, n, -n, c) * (v - u) * s;
    if (abs(u.x) < 60. && abs(u.y) < 50.) shut = lid;
  }
  vec2 w = q / size;
  o = any(lessThan(w, vec2(0))) || any(greaterThan(w, vec2(1))) ? vec4(0) : texture(art, w);
  shut *= o.a;   // 眼睛贴着切边时，闭眼图不画到边外
  o = o * (1. - shut.a) + shut;
}`

  function setup() {
    canvas = document.createElement('canvas'); canvas.id = 'warp'
    gl = canvas.getContext('webgl2', { alpha: true, premultipliedAlpha: true })
    const prog = gl.createProgram()
    for (const [type, src] of [[gl.VERTEX_SHADER, VERT], [gl.FRAGMENT_SHADER, FRAG]]) {
      const sh = gl.createShader(type); gl.shaderSource(sh, src); gl.compileShader(sh); gl.attachShader(prog, sh)
    }
    gl.linkProgram(prog); gl.useProgram(prog)
    U = new Proxy({}, { get: (o, n) => o[n] ??= gl.getUniformLocation(prog, n) })
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer())
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0, 1, 0, 0, 1, 1, 1]), gl.STATIC_DRAW)
    const a = gl.getAttribLocation(prog, 'a')
    gl.enableVertexAttribArray(a); gl.vertexAttribPointer(a, 2, gl.FLOAT, false, 0, 0)
    gl.uniform1i(U.mask, 1); gl.uniform1i(U.lids, 2)
    body.append(canvas)
  }
  function texture(unit, src) {
    const x = gl.createTexture()
    gl.activeTexture(gl.TEXTURE0 + unit); gl.bindTexture(gl.TEXTURE_2D, x)
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true)
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, src)
    for (const k of [gl.TEXTURE_WRAP_S, gl.TEXTURE_WRAP_T]) gl.texParameteri(gl.TEXTURE_2D, k, gl.CLAMP_TO_EDGE)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
    return x
  }
  // 哪里是头发：按发色找，再抹匀，头发和身体之间就不会扯出缝。顺便看左右两边是不是被裁平的。
  // 豆包的头发从紫到青，blue 写数字表示放宽到多紫；衣服也有蓝的，下巴以下只算身体两侧。
  // 头发和衣服都是白的（pale）分不出来：身体两侧浅色的都算，头发、翅膀、尾巴一起飘，中间的身子不动
  function survey(img, { blue, pale, chin, s }) {
    const k = 8, w = Math.ceil(img.width / k), h = Math.ceil(img.height / k), c = document.createElement('canvas')
    c.width = w; c.height = h
    const x = c.getContext('2d', { willReadFrequently: true })
    x.drawImage(img, 0, 0, w, h)
    const im = x.getImageData(0, 0, w, h), d = im.data, solid = [0, 0]
    for (let i = 0; i < w * h; i++) {
      const r = d[4 * i], g = d[4 * i + 1], b = d[4 * i + 2], hue = 60 * (g - b) / (r - b || 1)
      if (d[4 * i + 3] > 200) { if (i % w === 0) solid[0]++; if (i % w === w - 1) solid[1]++ }
      const hair = d[4 * i + 3] < 40 || r > 120 && r - b > r * .5 && hue > 6 && hue < 32 || blue && b > 90 && b - r > b * (blue === true ? .35 : blue)   // 透明处也算，发梢才能往外飘
      let much = hair ? 1 : 0
      if (pale && !hair && Math.min(r, g, b) > 150) much = Math.max(0, Math.min(1, (Math.abs((i % w) * k - chin[0]) / s - 55) / 70))
      if (blue !== true && blue && (i / w | 0) * k > chin[1]) much *= Math.max(0, Math.min(1, (Math.abs((i % w) * k - chin[0]) / s - 55) / 70))
      if (pale || blue) much *= Math.max(0, Math.min(1, (.97 - (i / w | 0) / h) / .13))   // 脚边和拖在地上的不动
      d[4 * i] = d[4 * i + 1] = d[4 * i + 2] = much * 255; d[4 * i + 3] = 255
    }
    let from = new Float32Array(w * h), to = new Float32Array(w * h)
    for (let i = 0; i < w * h; i++) from[i] = d[4 * i]
    for (let n = 0; n < 3; n++) {
      for (let y = 0; y < h; y++) for (let X = 0; X < w; X++) {
        let sum = 0
        for (let v = -1; v < 2; v++) for (let u = -1; u < 2; u++) sum += from[Math.min(h - 1, Math.max(0, y + v)) * w + Math.min(w - 1, Math.max(0, X + u))]
        to[y * w + X] = sum / 9
      }
      [from, to] = [to, from]
    }
    for (let i = 0; i < w * h; i++) d[4 * i] = from[i]
    x.putImageData(im, 0, 0)
    return { mask: c, pin: solid.map(n => n > h * .3 ? 1 : 0) }
  }

  const run = src => new Promise(ok => { const s = document.createElement('script'); s.src = src; s.onload = s.onerror = () => { s.remove(); ok() }; document.head.append(s) })
  function prepare(u) {
    return queue = queue.then(async () => {
      if (cache.has(u)) return
      const [, who, pose] = u.match(URLS)
      incoming = null
      await run(`live/${who}/${pose}.js`)
      if (!incoming) { cache.set(u, null); return }
      const d = incoming, img = new Image
      img.src = d.src; await img.decode()
      if (!gl) setup()
      const eyesOf = d.lids || who   // 彩蛋借别人的闭眼
      if (!lids[eyesOf]) {
        await run(`live/${eyesOf}/lids.js`)
        const l = incoming, eye = new Image
        eye.src = l.src; await eye.decode()
        lids[eyesOf] = { at: l.at.flat(), size: [eye.width, eye.height], art: texture(2, eye) }
      }
      const { mask, pin } = survey(img, d)
      cache.set(u, { ...d, mood: moodOf(pose), lids: lids[eyesOf], w: img.width, h: img.height, pin, art: texture(0, img), hair: texture(1, mask) })
      for (const [k, m] of cache) if (cache.size > KEEP && m && m !== model && k !== u) { gl.deleteTexture(m.art); gl.deleteTexture(m.hair); cache.delete(k) }
    })
  }

  // 头和眼神隔几秒换个方向，弹簧跟过去；头发比头慢半拍
  const ease = x => { x = Math.max(0, Math.min(1, x)); return x * x * (3 - 2 * x) }
  const m = { next: 0, tx: 0, ty: 0, x: 0, y: 0, vx: 0, vy: 0, gx: 0, gy: 0, swing: 0, vs: 0, blinkAt: 2, lastRoll: 0, time: clock, air: 0, line: 0 }
  function draw(dt) {
    const { w, h, chin, s, eyes, pin, mood } = model, t = clock, age = (performance.now() - born) / 1000
    m.time += dt * mood.pace
    m.air += dt * 2 * Math.PI / mood.breath[0]
    if (t > m.next || m.next - t > 9) {
      m.next = t + (mood.look === 'dart' ? .5 + Math.random() * .9 : 2 + Math.random() * 3.5)
      const home = Math.random() < .35
      m.tx = home ? 0 : Math.random() * 2 - 1; m.ty = home ? 0 : Math.random() * 1.4 - .7
    }
    if (aside && mood.look !== 'read' && !mood.nod) { m.tx = aside; m.ty = .2 }
    // 打瞌睡：头慢慢往下点，点到底轻轻一抬
    const doze = (t % 7) / 7, nod = mood.nod ? ease(doze / .86) - ease((doze - .86) / .14) : 0
    m.vx += ((m.tx * mood.turn - m.x) * 14 - m.vx * 6.5) * dt; m.x += m.vx * dt
    m.vy += ((m.ty * mood.turn + nod * 2.6 - m.y) * 14 - m.vy * 6.5) * dt; m.y += m.vy * dt
    let gx = m.tx, gy = m.ty
    if (mood.look === 'stare' && !aside) gx = gy = 0
    if (mood.look === 'read') { m.line = (m.line + dt / 2.8) % 1; gx = m.line * 1.7 - .85; gy = .55 }
    m.gx += (gx - m.gx) * Math.min(1, dt * 11); m.gy += (gy - m.gy) * Math.min(1, dt * 11)
    const kick = mood.kick ? Math.exp(-age * 3.5) : 0
    const roll = (.017 * Math.sin(m.time * .83) + .009 * Math.sin(m.time * 1.37 + 1)) * mood.roll + m.x * .012 + kick * .05 * Math.sin(age * 15)
    const pull = dt ? Math.max(-40, Math.min(40, -(roll - m.lastRoll) / dt * 170 - m.vx * 5)) : 0
    m.lastRoll = roll
    m.vs += ((pull - m.swing) * 30 - m.vs * 5) * dt; m.swing += m.vs * dt
    if (t > m.blinkAt + .24 || m.blinkAt - t > 9) m.blinkAt = t + (Math.random() < .15 ? .1 : mood.blink * (.6 + Math.random() * .8))
    const b = (t - m.blinkAt) / .24, blink = b > 0 && b < 1 ? Math.min(1, Math.sin(b * Math.PI) * 2.2) : 0

    const box = body.querySelector('img'), k = Math.min(box.clientWidth / w, box.clientHeight / h)
    const cls = document.documentElement.classList, side = !cls.contains('tucked-art') ? .5 : cls.contains('tucked-left') ? 0 : 1   // 贴边时立绘靠边对齐
    const cw = (w + 2 * PAD) * k, ch = (h + 2 * PAD) * k, left = box.offsetLeft + (box.clientWidth - w * k) * side - PAD * k
    const css = `width:${cw}px;height:${ch}px;left:${left}px;bottom:${-PAD * k}px`
    if (canvas.dataset.box !== css) { canvas.dataset.box = css; canvas.style.cssText = css }
    const pw = Math.round(cw * devicePixelRatio), ph = Math.round(ch * devicePixelRatio)
    if (canvas.width !== pw || canvas.height !== ph) { canvas.width = pw; canvas.height = ph }
    gl.viewport(0, 0, pw, ph)
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, model.art)
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, model.hair)
    gl.activeTexture(gl.TEXTURE2); gl.bindTexture(gl.TEXTURE_2D, model.lids.art)
    gl.uniform2fv(U.lidAt, model.lids.at); gl.uniform2f(U.lidSize, ...model.lids.size)
    gl.uniform2f(U.size, w, h); gl.uniform1f(U.pad, PAD); gl.uniform2f(U.chin, ...chin); gl.uniform1f(U.s, s)
    gl.uniform2f(U.face, (eyes[0][0] + eyes[1][0]) / 2, (eyes[0][1] + eyes[1][1]) / 2)
    gl.uniform4fv(U.eyes, eyes.flat()); gl.uniform2f(U.pin, ...pin)
    gl.uniform1f(U.amp, ease(age / (mood.kick ? .15 : .9)))
    gl.uniform1f(U.t, m.time); gl.uniform1f(U.breath, (.5 - .5 * Math.cos(m.air)) * mood.breath[1] + kick * 3)
    gl.uniform1f(U.roll, roll); gl.uniform1f(U.swing, Math.max(-14, Math.min(14, m.swing)))
    gl.uniform1f(U.sway, Math.sin(m.time * .61) * mood.sway)
    gl.uniform1f(U.wave, mood.hair); gl.uniform1f(U.shake, mood.shake * (Math.sin(t * 53) + .6 * Math.sin(t * 37)))
    gl.uniform2f(U.turn, m.x, m.y); gl.uniform2f(U.gaze, m.gx * 4, m.gy * 2.5)
    gl.uniform1f(U.blink, blink)
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4)
  }
  function loop(now) {
    raf = requestAnimationFrame(loop)
    const gap = now - last
    if (gap < 1000 / (limits.slow ? REST : FULL) - 4) return
    last = now
    const dt = Math.min(.05, gap / 1000)
    clock += dt
    draw(dt)
  }
  function sync() {
    const go = figure.classList.contains('warp') && !limits.hidden
    if (go && !raf) { last = performance.now(); raf = requestAnimationFrame(loop) }
    if (!go && raf) { cancelAnimationFrame(raf); raf = 0 }
  }
  return {
    data(d) { incoming = d },
    // 画面换成了哪张立绘。先淡出上一张；等新立绘自己淡入完，再原位换成会动的（起手幅度是 0，看不出换过）
    show(u) {
      url = u
      clearTimeout(timer)
      figure.classList.remove('warp')
      // 换动作时轻轻一蹲再弹起来，两张图就在这一下里换掉。贴着屏幕边、看不见时不做
      if (URLS.test(u) && !limits.hidden && !document.documentElement.classList.contains('tucked-art')) {
        body.animate({ scale: ['1 1', '1.035 .94', '.98 1.03', '1.006 .993', '1 1'], offset: [0, .3, .62, .84, 1] }, { duration: 520, easing: 'ease-in-out' })
      }
      const shown = performance.now()
      if (!URLS.test(u)) { sync(); return }
      prepare(u).then(() => {
        if (url !== u || !cache.get(u)) return
        timer = setTimeout(() => {
          model = cache.get(u); born = performance.now()
          draw(0)
          figure.classList.add('warp'); sync()
        }, Math.max(0, 420 - (performance.now() - shown)))
      })
      setTimeout(sync, 360)
    },
    look(side) { aside = side },
    limit(hidden, slow) { limits = { hidden, slow }; sync() },
  }
})()
