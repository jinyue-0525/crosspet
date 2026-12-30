# Claude · 驯鹿暖冬 · eat_icecream · 吃冰淇淋

- 保存到：`art/任务/2026-12-29-驯鹿暖冬-新动作-3-吃东西/成品/claude-antlers__eat_icecream__vN.png`：N 换成下一个没用过的数字（还没有就是 v1，已经有 v1、v2 就存 v3）。**每画一次都存新的一版，不要覆盖、删除、挪走旧的**（PNG，透明背景，生图时开 `transparent_background: true`）
- 附件（按顺序附上）：
  1. `characters/claude-antlers/idle.webp`（设计参考）
  2. `characters/claude-antlers/portrait.webp`（设计参考）

## 上次退回的原因（这次一定要改掉）

- 围巾画错了：参考图里围巾只有一头垂下来，垂在画面右侧（viewer's right，和发饰同一边）。这次必须只有这一头，画面左侧不能有垂下来的围巾。另外舌头伸得太长太夸张：只露一点点舌尖去舔，保持大小姐的样子
- v2 的嘴被冰淇淋挡住，舌尖成了贴在冰淇淋边上的小粉点，和嘴接不上。这次冰淇淋举在嘴的旁边，不挡脸；嘴完整露出来，微微张开，不画舌头（这条优先于 ACTION 里关于舔的那句）。围巾照 v2：只有一头，垂在画面右侧

## 提示词

```text
Draw this character exactly as she looks in the attached reference: the same art style, head-to-body proportions, face, line weight, colors and shading. The reference image decides how she looks, not this text. Change only what the ACTION asks for; anything it does not mention stays as in the reference.

FORMAT: one character, the whole figure inside the frame, at the same size and position as in the reference. Leave clearly visible empty transparent space (about 5% of the image height) above the top of her hair; nothing touches the top border. Square PNG with a real transparent background (transparent_background: true), at least 1024x1024. No floor, shadow, glow, frame, text or floating effects (no ?, !, hearts, notes, Zzz, sparkles). Anything she holds touches her hands or body. If a reference has a white background, do not copy it.

ACTION (eat_icecream): Standing, holding a waffle cone with two scoops, orange and cream, in one hand; it is melting, a drip runs down the cone onto her fingers and she hurries to lick the side. Slightly panicked wide eyes, tip of the tongue out. The other arm holds her closed dark brown book far out of reach of the drips.

Save as: claude-antlers__eat_icecream__vN.png
```
