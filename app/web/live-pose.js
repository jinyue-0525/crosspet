// 会动的待机（Live2D 那种）：显示的正好是待机立绘时，盖上一层拆开的图，头发飘、呼吸、眨眼、轻轻转头、眼神四处看；
// 切到别的动作就淡出，露出原来的立绘。图层和骨架在 live/claude/idle-rig.js（由立绘拆层生成；Windows 版的立绘目录只给图片，脚本要放在网页目录），
// 骨架、变形、绘制用 vendor/anime25drig（MIT）。只有原版待机的第一张有，其他立绘用 live-warp.js
window.LivePose = (() => {
  const URLS = /\/characters\/claude\/idle\.webp/
  const LIBS = ['runtime', 'shapes', 'hair', 'mesh', 'deformer', 'motion', 'renderer'].map(n => `vendor/anime25drig/${n}.js`)
  const PAD = 72, FULL = 30, REST = 20   // 四周留边（模型像素）；帧率：平时、闲着久了或省电
  const RANGE = { angleX: [-1, 1], angleY: [-1, 1], angleZ: [-1, 1], body: [-1, 1], bodyTurn: [-1, 1], eyeX: [-1, 1], eyeY: [-1, 1], eyeOpenL: [0, 1], eyeOpenR: [0, 1] }
  const REST_POSE = { angleX: 0, angleY: 0, angleZ: 0, eyeOpenL: 1, eyeOpenR: 1, eyeX: 0, eyeY: 0, brow: 0, mouthOpen: 0, mouthForm: 0, mouthCY: 0, body: 0,
    physAmp: 2, soft: 2, browAngL: 0, browAngR: 0, browAngSym: 0, bangL: 0, bangC: 0, bangR: 0, armY: 0, armPos: 0, bust: 0, bustY: 0, irisScale: 1,
    mouthEase: .72, eyeEase: .3, fhAmp: 2, fhSoft: .4, eyeCY: 0, eyeCAng: 0, mouthCAng: 0, eyeScaleL: 1, eyeScaleR: 1, mouthScale: 1, accAmp: 1,
    bodyTurn: 0, volume: 1, mouthWide: 0, wind: 1.6 }
  const figure = document.getElementById('figure'), body = document.getElementById('body')
  let loading = null, model = null, wanted = false, limits = { hidden: false, slow: false }, raf = 0, last = 0, clock = 0, aside = 0

  const script = src => new Promise((ok, fail) => { const s = document.createElement('script'); s.src = src; s.onload = ok; s.onerror = fail; document.head.append(s) })
  let data = null
  async function load(url) {
    for (const src of LIBS) await script(src)
    await script('live/claude/idle-rig.js')
    const canvas = document.createElement('canvas')
    canvas.id = 'live'
    const gl = canvas.getContext('webgl2', { alpha: true, antialias: true, premultipliedAlpha: true })
    const renderer = RigRenderer.create(gl), size = data.canvas.w
    const layers = await Promise.all(data.layers.map(async ({ src, ...l }) => {
      const img = new Image; img.src = src; await img.decode()
      const c = document.createElement('canvas'); c.width = img.width; c.height = img.height
      const ctx = c.getContext('2d'); ctx.drawImage(img, 0, 0)
      const image = ctx.getImageData(0, 0, c.width, c.height)
      // 桌宠显示得小，网格比原工具粗一倍，省一多半计算
      const bn = l.name.replace(/_(l|r)$/, ''), mesh = RigMesh.build({ ...l, img: image }, RigMesh.cellFor(bn, size) * 2)
      const L = { ...l, bn, defaultDepth: l.depth, defaultOpacity: l.opacity, base: mesh.positions, cur: new Float32Array(mesh.positions) }
      renderer.upload(L, { positions: L.cur, uvs: mesh.uvs, indices: mesh.indices, image })
      return L
    }))
    const a = data.anchors, fh = a.face.y1 - a.face.y0, deformer = RigDeformer.create(data.canvas)
    deformer.setModel(layers, data.shapes)
    deformer.setAnchors(a, a, { cx: a.neckPivot.cx, cy: a.neckBottom + fh * .6, rx: (a.face.x1 - a.face.x0) * .6, ry: fh * .45 })
    // 画布比立绘四周各多出 PAD，按同样的比例放大，人物和原来的立绘完全重合
    const k = 100 * (size + 2 * PAD) / size, over = 100 * PAD / size
    canvas.style.cssText = `height:${k}%;bottom:${-over}%`
    body.append(canvas)
    model = { canvas, renderer, layers, deformer, size, motion: RigMotion.create(), cur: { ...REST_POSE } }
    data = null
    sync()
  }

  const smooth = t => { t = Math.max(0, Math.min(1, t)); return t * t * (3 - 2 * t) }
  function draw(dt) {
    const { canvas, renderer, layers, deformer, size, motion, cur } = model
    const t = clock, target = { ...REST_POSE }
    motion.idle(t, target); motion.wander(t, target); motion.blinking(t, dt, target, false)
    if (aside) { target.angleX = aside * .8 + target.angleX * .15; target.eyeX = aside * .6; target.eyeY = .15 }
    target.bodyTurn += Math.max(-1, Math.min(1, target.angleX)) * .4   // 身子跟着头转，慢一点、少一点
    motion.track(target, cur, RANGE, dt)
    const e = { ...cur, physics: true }
    motion.irisSpring(dt, e)
    const phase = t * 2 * Math.PI / 3.6
    e.breath = .5 + .5 * Math.sin(phase + .35 * Math.sin(phase))
    e.breathHead = .5 + .5 * Math.sin(phase - .6)
    deformer.begin(e); deformer.simulate(e, t, dt, true)
    const items = [], masks = [], swap = RigDeformer.eyeSwap(e.eyeEase)
    for (const L of layers) {
      const v = L.side === 'L' ? e.eyeOpenL : e.eyeOpenR
      const alpha = L.fade === 'eyeOpen' ? smooth((v - swap) / .1) : L.fade === 'eyeClose' ? 1 - smooth((v - swap - .05) / .1) : 1
      const isMask = L.bn === 'eyewhite'
      if (alpha < .004 && !isMask) continue
      deformer.deform(L, e); renderer.positions(L, L.cur)
      if (isMask) masks.push({ L, side: L.side })
      if (alpha >= .004) items.push({ L, alpha: alpha * L.opacity, clip: L.bn === 'irides' ? L.side : null })
    }
    const px = Math.round(canvas.clientHeight * devicePixelRatio)   // 按实际显示的大小画，不多画
    if (canvas.width !== px) canvas.width = canvas.height = px
    renderer.draw({ width: size, height: size, pw: px, ph: px, pad: PAD, masks, items })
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
    const on = wanted && !!model
    if (on && !figure.classList.contains('live')) draw(0)
    figure.classList.toggle('live', on)
    const run = on && !limits.hidden
    if (run && !raf) { last = performance.now(); raf = requestAnimationFrame(loop) }
    if (!run && raf) { cancelAnimationFrame(raf); raf = 0 }
  }
  return {
    data(d) { data = d },
    // 画面换成了哪张立绘
    show(url) {
      wanted = URLS.test(url)
      if (wanted && !loading) loading = load(url)
      sync()
    },
    // 往旁边看：-1 左、1 右、0 照常四处看
    look(side) { aside = side },
    // 看不见时停下；闲着久了、省电时放慢
    limit(hidden, slow) { limits = { hidden, slow }; sync() },
  }
})()
