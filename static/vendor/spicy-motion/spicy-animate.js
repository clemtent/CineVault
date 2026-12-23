/* Complete original Spicy Lyrics Animate + Emphasize at 0ecf3925aac0e9b76b9095ee23b6d5118d9a18cc.
 * AGPL-3.0: see NOTICE.txt, LICENSE-AGPL-3.0.txt, ./source/, and build.cjs.
 * TypeScript/import/export syntax, CSS scoping and palette RGB ink are adapted.
 * No Spotify, account, provider or network service is loaded by this component. */
(function(global){'use strict';
global.CvSpicyAnimate=Object.freeze({revision:'0ecf3925aac0e9b76b9095ee23b6d5118d9a18cc',css:()=>":root {\n  --SpicyLyrics-LineSpacing: 1cqw 0;\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .letterGroup,\n  .cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .line\n  .dot {\n  will-change: transform, opacity, text-shadow, scale, background-image;\n} */\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller.HideLineBlur .line {\n  --BlurAmount: 0px !important;\n}\n\n/* --DefaultLyricsSize is an unregistered var holding cqw, so every element that\n   reads it (each word and letter, through the animator's per-frame\n   translate3d(0, calc(var(--DefaultLyricsSize) * n), 0)) resolves container\n   units on its own. Blink recomputes all such elements whenever Spotify's\n   .Root (an inline-size container) is laid out, i.e. every frame of any NPV\n   layout animation: the canvas expand/compact dropped to ~15fps with the card\n   open. Resolving it once per line as a registered <length> and handing the\n   descendants plain px keeps the value identical (nothing between a line and\n   its words is a container) and leaves only the lines container-dependent. */\n@property --SL-LineLyricsSize {\n  syntax: '<length>';\n  inherits: true;\n  initial-value: 0px;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line {\n  --SL-LineLyricsSize: var(--DefaultLyricsSize);\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line * {\n  --DefaultLyricsSize: var(--SL-LineLyricsSize);\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line {\n  --font-size: var(--DefaultLyricsSize);\n  display: flex;\n  flex-wrap: wrap;\n  transition: opacity 0.2s cubic-bezier(0.61, 1, 0.88, 1);\n  font-size: var(--font-size) !important;\n  will-change: transform, opacity;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line {\n  cursor: pointer;\n  font-weight: 700 !important;\n  -webkit-text-fill-color: transparent;\n  background-clip: text;\n  position: relative;\n}\n\n/* Only the active line's words move, so only they get their own compositor\n   layer. A layer for every word on the page cost more per frame in layer\n   bookkeeping than it saved; the words of a line that just finished repaint\n   for the few frames their springs take to settle instead. */\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active .letterGroup,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active .letter {\n  will-change: transform, scale, opacity;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .letter {\n  --gradient-position: -20%;\n  --gradient-color: 255;\n  --gradient-alpha: 0.85;\n  --gradient-alpha-end: 0.5;\n  --gradient-degrees: 90deg;\n  --gradient-offset: 0%;\n}\n\n@property --SLM_GradientPosition {\n  syntax: \"<percentage>\";\n  inherits: false;\n  initial-value: -50%;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode .cv-al-scroller .line,\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode .cv-al-scroller .line .word,\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode .cv-al-scroller .line .letter {\n  --gradient-alpha: 1;\n  --gradient-alpha-end: 0.3;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode\n  .cv-al-scroller\n  .line\n  .word:not(.dot),\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode .cv-al-scroller .line .letter {\n  --SLM_GradientPosition: -50%;\n  --gradient-position: var(--SLM_GradientPosition, -50%) !important;\n  --gradient-offset: 30% !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.static {\n  background-image: linear-gradient(\n    var(--gradient-degrees),\n    rgb(from var(--cv-al-ink) r g b / var(--gradient-alpha)) var(--gradient-position),\n    rgb(from var(--cv-al-ink) r g b / var(--gradient-alpha-end))\n      calc(var(--gradient-position) + 20% + var(--gradient-offset))\n  );\n}\n\n/* Syllable words paint their own gradient. A gradient clipped to their parent\n   paints the same glyphs again while the words move. The interlude dots paint\n   their own too, in every lyrics type: left on the line, its gradient drew a\n   dim copy of each dot at its resting place while the dot bounced. */\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .SpicyLyricsScrollContainer[data-lyrics-type=\"Syllable\"]\n  .line.Active,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.musical-line.Active {\n  background-image: none;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung .letter {\n  text-shadow: 0 0 var(--BlurAmount, 0)\n    rgb(from var(--cv-al-ink) r g b / var(--gradient-alpha-end));\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Sung,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Sung .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Sung .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .SpicyLyricsScrollContainer[data-lyrics-type=\"Static\"]\n  .line {\n  text-shadow: 0 0 var(--BlurAmount, 0)\n    rgb(from var(--cv-al-ink) r g b / var(--gradient-alpha));\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer.Podcast .cv-al-scroller .line,\n.cv-al-root[data-upstream=true].SpicyRenderer.Podcast .cv-al-scroller .line .word {\n  background-image: linear-gradient(var(--gradient-degrees), rgb(from var(--cv-al-ink) r g b / var(--gradient-alpha)) var(--gradient-position), rgba(0, 0, 0, var(--gradient-alpha-end)) calc(var(--gradient-position) + 20% + var(--gradient-offset))) !important;\n} */\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line {\n  --BlurAmount: 0px;\n\n  --DefaultLyricsScale: 0.95;\n  --DefaultEmphasisLyricsScale: 0.95;\n  --DefaultLineScale: 1;\n\n  --Vocal-NotSung-opacity: 0.51;\n  --Vocal-Active-opacity: 1;\n  --Vocal-Sung-opacity: 0.497;\n\n  --Vocal-Hover-opacity: 1;\n  --gradient-degrees: 180deg !important;\n  --gradient-alpha-end: 0.35 !important;\n\n  letter-spacing: 0;\n  --lyrics-line-height: 1.1818181818;\n  line-height: var(--lyrics-line-height) !important;\n  direction: ltr;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode .cv-al-scroller .line {\n  --Vocal-NotSung-opacity: 0.45;\n  --Vocal-Sung-opacity: 0.35;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.rtl {\n  direction: rtl !important;\n  transform-origin: right center !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.rtl .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.rtl .letter {\n  --gradient-degrees: -90deg !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.rtl,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.rtl .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.rtl .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.rtl .letterGroup {\n  --bottom: 1.25cqw;\n  --top: 1.15cqw;\n  padding-bottom: var(--bottom);\n  padding-top: var(--top);\n  margin-bottom: calc(var(--bottom) * -1 * 2);\n  margin-top: calc(var(--top) * -1 * 2);\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .letterGroup {\n  transform-origin: center center;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .word.PartOfWord,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .letterGroup.PartOfWord {\n  transform-origin: right center;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .line\n  .word.PartOfWord\n  + :is(.word.PartOfWord, .letterGroup.PartOfWord),\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .line\n  .letterGroup.PartOfWord\n  + :is(.word.PartOfWord, .letterGroup.PartOfWord) {\n  transform-origin: center center;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .line\n  .word.PartOfWord\n  + :is(.word, .letterGroup),\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .line\n  .letterGroup.PartOfWord\n  + :is(.word, .letterGroup) {\n  transform-origin: left center;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.rtl .word.PartOfWord,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.rtl .letterGroup.PartOfWord {\n  transform-origin: left center;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.rtl .word.PartOfWord + :is(.word, .letterGroup),\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.rtl .letterGroup.PartOfWord + :is(.word, .letterGroup) {\n  transform-origin: right center;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .word,\n/* .cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .dotGroup,  */\n  .cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .line\n  .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .letterGroup {\n  --text-shadow-blur-radius: 4px;\n  --text-shadow-opacity: 0%;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line:not(.musical-line) .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .letterGroup {\n  display: inline-block;\n}\n\n/* A letter that is just whitespace collapses to a 0px inline-block, which glues\n   multi-word syllables together. Keep the space rendered and give it a floor. */\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .letter.SpaceLetter {\n  white-space: pre;\n  min-width: 0.3ch;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active .letterGroup {\n  text-shadow: 0 0 var(--text-shadow-blur-radius) rgb(from var(--cv-al-ink) r g b / var(--text-shadow-opacity));\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.bg-line .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.bg-line .letterGroup .letter {\n  --gradient-alpha: 0.6;\n  --gradient-alpha-end: 0.3;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.OppositeAligned {\n  justify-content: flex-end;\n  text-align: end;\n  column-gap: 0.32ch;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .line.OppositeAligned\n  .word:not(.PartOfWord, .dot, .LastWordInLine)::after,\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .line.OppositeAligned\n  .letterGroup:not(.PartOfWord, .dot, .LastWordInLine)::after {\n  margin-right: 0;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Sung {\n  opacity: var(--Vocal-Sung-opacity);\n  --gradient-position: 100% !important;\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer.Podcast .cv-al-scroller .line.Sung {\n  opacity: .3 !important;\n}\n */\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Sung,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung {\n  scale: var(--DefaultLineScale);\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung {\n  opacity: var(--Vocal-NotSung-opacity);\n  --gradient-position: -20% !important;\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer.Podcast .cv-al-scroller .line.NotSung {\n  opacity: .34 !important;\n}\n */\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung:hover,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung:hover .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung:hover .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Sung:hover,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Sung:hover .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Sung:hover .letter {\n  opacity: var(--Vocal-Hover-opacity, 1) !important;\n  --BlurAmount: 0px !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .line\n  .word:not(.PartOfWord, .dot, .LastWordInLine)::after,\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .line\n  .letterGroup:not(.PartOfWord, .dot, .LastWordInLine)::after {\n  content: \"\";\n  margin-right: 0.32ch;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung .letter {\n  --text-shadow-blur-radius: 4px !important;\n  --text-shadow-opacity: 0% !important;\n  --gradient-position: -20% !important;\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung .word {\n  transform: translateY(calc(var(--DefaultLyricsSize) * 0.01)) !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung .letterGroup,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung .letter {\n  transform: translateY(calc(var(--DefaultLyricsSize) * 0.02)) !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.NotSung .letterGroup {\n  scale: var(--DefaultEmphasisLyricsScale);\n} */\n\n.cv-al-root[data-upstream=true].SpicyRenderer .word-group {\n  display: inline-flex;\n  white-space: nowrap;\n  flex-wrap: wrap;\n  justify-content: flex-start;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .OppositeAligned .word-group {\n  justify-content: flex-end;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Sung .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Sung .letter {\n  --gradient-position: 100% !important;\n  /*   --text-shadow-blur-radius: 4px !important;\n  --text-shadow-opacity: 0% !important;\n  transform: translateY(0) !important;\n  scale: 1 !important; */\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.FeelSung .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.FeelSung .letter {\n  --text-shadow-blur-radius: 4px !important;\n  --text-shadow-opacity: 0% !important;\n  transform: translateY(0) !important;\n  scale: 1 !important;\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Sung .letterGroup {\n  transform: translateY(0) !important;\n} */\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line .letterGroup {\n  display: inline-flex;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.UseSpicyFont .cv-al-scroller .line.bg-line,\n.cv-al-root[data-upstream=true].SpicyRenderer.UseSpicyFont .cv-al-scroller .line.bg-line .word,\n.cv-al-root[data-upstream=true].SpicyRenderer.UseSpicyFont\n  .cv-al-scroller\n  .line.bg-line\n  .letterGroup,\n.cv-al-root[data-upstream=true].SpicyRenderer.UseSpicyFont\n  .cv-al-scroller\n  .line.bg-line\n  .letterGroup\n  .letter {\n  font-family: SpicyLyrics, sans-serif;\n}\n\n/* @keyframes MusicalLineScaleLoop {\n  0% {\n    scale: 0.98;\n    --ScaleFillDotGap: 0.0007rem;\n  }\n  50% {\n    scale: 1;\n    --ScaleFillDotGap: 0.2rem;\n  }\n  100% {\n    scale: 0.98;\n    --ScaleFillDotGap: 0.0007rem;\n  }\n} */\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.bg-line {\n  margin: -1cqw 0 1cqw !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.musical-line .dotGroup {\n  --dot-gap: clamp(0.005rem, 1.7cqw, 0.18rem);\n  display: flex;\n  flex-direction: row;\n  gap: var(--dot-gap);\n  /* animation: MusicalLineScaleLoop 5s cubic-bezier(.35,.29,.51,1.11) infinite; */\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode\n  .cv-al-scroller\n  .line.musical-line\n  .dotGroup {\n  --dot-gap: clamp(0.0067rem, 1.76cqw, 0.32rem);\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.musical-line .dotGroup .dot {\n  --font-size: calc(var(--DefaultLyricsSize) * 1.3);\n  --opacity-size: 0.35;\n  border-radius: 50%;\n  scale: 0.75;\n  font-size: var(--font-size) !important;\n  opacity: var(--opacity-size);\n  --gradient-position: 100%;\n  line-height: 0.65;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode\n  .cv-al-scroller\n  .line.musical-line\n  .dotGroup\n  .dot {\n  --opacity-size: 0.27;\n  scale: 1;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active {\n  opacity: 1;\n  --BlurAmount: 0px !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active .letterGroup,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.Active .letterGroup .letter {\n  opacity: 1;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.static {\n  cursor: default;\n  --gradient-position: 100%;\n  --gradient-alpha: 1;\n  --gradient-alpha-end: 1;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller.offline {\n  display: flex;\n  align-items: center;\n  justify-content: center;\n  flex-direction: column;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line:not(.musical-line) {\n  margin: var(--SpicyLyrics-LineSpacing, 1cqw 0);\n  /*   margin-left: 18cqw;\n  margin-right: 30cqw; */\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.OppositeAligned {\n  margin-right: 16cqw;\n  margin-left: 30cqw;\n} */\n\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .SongInfo {\n  /* Sizing scheme: see the .Credits note. */\n  font-size: clamp(0.75rem, 3.3cqw, max(0.35em, 0.9375rem)) !important;\n  font-weight: 600;\n  margin: max(1cqw, 0.5em) 0 0 !important;\n  color:var(--cv-al-ink);\n  scale: 1;\n  display: flex;\n  flex-direction: column;\n  gap: 0.3em;\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller:has(.Credits.Active) .SongInfo {\n  opacity: 1;\n  scale: 1.02;\n} */\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .SongInfo .Uploader,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .SongInfo .Maker {\n  font-size: 1em !important;\n  display: flex;\n  flex-direction: row;\n  align-items: center;\n}\n\n/* Avatars are sized in `em` so they stay proportional to the name beside them. */\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .SongInfo .Uploader img,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .SongInfo .Maker img {\n  width: 1.3em;\n  height: 1.3em;\n  border-radius: 50%;\n  margin-left: 0.3em;\n  vertical-align: middle;\n  position: relative;\n  top: -0.08em;\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .Credits.Active {\n  color:var(--cv-al-ink);\n} */\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .SpicyLyricsScrollContainer[data-lyrics-type=\"Line\"]\n  .line {\n  --text-shadow-blur-radius: 4px;\n  --text-shadow-opacity: 0%;\n  transform-origin: left center;\n  transition:\n    scale 0.2s cubic-bezier(0.37, 0, 0.63, 1),\n    opacity 0.2s cubic-bezier(0.37, 0, 0.63, 1) !important;\n  margin: var(--SpicyLyrics-LineSpacing, 2cqw 0);\n  /*   text-shadow: 0 0 var(--text-shadow-blur-radius) rgb(from var(--cv-al-ink) r g b / var(--text-shadow-opacity)); */\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .SpicyLyricsScrollContainer[data-lyrics-type=\"Line\"]\n  .line:not(.Active) {\n  --text-shadow-blur-radius: 4px !important;\n  --text-shadow-opacity: 0% !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .SpicyLyricsScrollContainer[data-lyrics-type=\"Line\"]\n  .line.OppositeAligned {\n  transform-origin: right center;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer:not(.Fullscreen.MinimalLyricsMode)\n  .SpicyLyricsScrollContainer[data-lyrics-type=\"Line\"]\n  .line.Active:not(.musical-line) {\n  scale: 1.05;\n  /* text-shadow: var(--ActiveTextGlowDef) !important; */\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .SpicyLyricsScrollContainer[data-lyrics-type=\"Static\"] {\n  --DefaultLyricsSize: clamp(0.8rem, calc(1cqw * 5), 2.5rem);\n}\n\n/* Popup (PiP) static lyrics: kept intentionally a touch smaller than synced\n   lines, but bumped well above the default static floor so they stay\n   readable in the small popup window. Specificity (1,5,0) beats the base\n   static rule above (1,4,0). */\n.pip-root .cv-al-root[data-upstream=true].SpicyRenderer\n  .SpicyLyricsScrollContainer[data-lyrics-type=\"Static\"] {\n  /* Bounded by height and narrow widths the same way as the synced popup\n     size (Lyrics/main.css). */\n  --DefaultLyricsSize: clamp(\n    1rem,\n    min(max(1.4rem, 6vw), 7vh, 7vw),\n    2.3rem\n  );\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .SpicyLyricsScrollContainer[data-lyrics-type=\"Static\"]\n  .line {\n  font-weight: 500 !important;\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer.Podcast .cv-al-scroller .line.Sung .word {\n  scale: 1 !important;\n  transform: translateY(calc(var(--DefaultLyricsSize) * 0)) !important;\n} */\n\n/* Exp_DuetLinePadding — how far a duet line is inset on the side it leans away\n   from. On, the inset is wide enough that the two voices read as separate\n   columns; off, duet lines keep the same slight padding every other line gets. */\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .SpicyLyricsScrollContainer.HasDuetLines {\n  --DuetLineInset: 5cqw;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.Exp_DuetLinePadding\n  .cv-al-scroller\n  .SpicyLyricsScrollContainer.HasDuetLines {\n  --DuetLineInset: 15cqw;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .SpicyLyricsScrollContainer.HasDuetLines\n  .line.OppositeAligned:not(.rtl) {\n  padding-left: var(--DuetLineInset);\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .SpicyLyricsScrollContainer.HasDuetLines\n  .line:not(.OppositeAligned, .rtl) {\n  padding-right: var(--DuetLineInset);\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .SpicyLyricsScrollContainer.HasDuetLines.HasRtlLines\n  .line.OppositeAligned.rtl {\n  padding-right: var(--DuetLineInset);\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .SpicyLyricsScrollContainer.HasDuetLines.HasRtlLines\n  .line.rtl:not(.OppositeAligned) {\n  padding-left: var(--DuetLineInset);\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .SpicyLyricsScrollContainer:not(.HasDuetLines) .line {\n  padding-right: 5cqw;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer\n  .cv-al-scroller\n  .SpicyLyricsScrollContainer:not(.HasDuetLines)\n  .line.rtl {\n  padding-left: 5cqw;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.musical-line {\n  transition:\n    transform 0.14s,\n    opacity 0.14s !important;\n  position: relative;\n  transform-origin: center center !important;\n  font-family: SpicyLyrics !important;\n  z-index: -1;\n  opacity: 0;\n  /* Collapsed to zero height when inactive so the virtualizer measures 0 and\n     allocates no gap between the surrounding lyrics lines. */\n  height: 0 !important;\n  line-height: 0 !important;\n  overflow: hidden !important;\n  margin: 0 !important;\n  padding: 0 !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.musical-line .dotGroup {\n  transition: scale 0.3s !important;\n  font-family: SpicyLyrics !important;\n  transform-origin: center center;\n  scale: 1;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.musical-line:is(.pre-hidden, :not(.Active)) .dotGroup {\n  transition: scale 0.4s linear(0, -0.006 9.4%, -0.029 18%, -0.157 43.3%, -0.185 51.4%, -0.189 55.9%, -0.182 60%, -0.163 63.9%, -0.133 67.6%, -0.074 72.3%, 0.006 76.7%, 0.238 85%, 0.566 92.7%, 1) !important;\n  scale: 0;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.musical-line.Active {\n  opacity: 1;\n  /* Restore natural height when active so the virtualizer can remeasure it\n     via the MutationObserver in LyricsVirtualizer.ts.\n     The old `margin: -1.3cqw 0` had no effect with absolute positioning. */\n  overflow: visible !important;\n  height: auto !important;\n  line-height: var(--lyrics-line-height) !important;\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode .cv-al-scroller .line,\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode .cv-al-scroller .line .word,\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode .cv-al-scroller .line .letterGroup,\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode .cv-al-scroller .line .letterGroup .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode .cv-al-scroller .line .dotGroup,\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode .cv-al-scroller .line .dotGroup .dot {\n  --BlurAmount: 0px !important;\n} */\n\n.cv-al-root[data-upstream=true].SpicyRenderer.Fullscreen.MinimalLyricsMode:not(.CompactMode)\n  .cv-al-scroller\n  .line:not(.musical-line) {\n  transform-origin: left center;\n  transition:\n    scale 0.4s ease-in-out,\n    opacity 0.4s linear !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.Fullscreen.MinimalLyricsMode:not(.CompactMode)\n  .cv-al-scroller\n  .line.OppositeAligned:not(.musical-line) {\n  transform-origin: right center;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.Fullscreen.MinimalLyricsMode:not(.CompactMode)\n  .cv-al-scroller\n  .line.rtl:not(.musical-line) {\n  transform-origin: right center;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.Fullscreen.MinimalLyricsMode:not(.CompactMode)\n  .cv-al-scroller\n  .line.rtl.OppositeAligned:not(.musical-line) {\n  transform-origin: left center;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.Fullscreen.MinimalLyricsMode:not(.CompactMode)\n  .cv-al-scroller\n  .line.Active:not(.musical-line) {\n  scale: 1;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.Fullscreen.MinimalLyricsMode:not(.CompactMode)\n  .cv-al-scroller:not(.HideLineBlur)\n  .line.Sung:not(.musical-line) {\n  scale: 0.95;\n  opacity: 0;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.Fullscreen.MinimalLyricsMode:not(.CompactMode)\n  .cv-al-scroller:not(.HideLineBlur)\n  .line.NotSung:not(.musical-line) {\n  scale: 0.965;\n  opacity: 0.5;\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer.Fullscreen.MinimalLyricsMode .cv-al-scroller:not(.HideLineBlur) .line.NotInViewport {\n  display: none !important;\n} */\n\n.cv-al-root[data-upstream=true].SpicyRenderer.Fullscreen.MinimalLyricsMode:not(.CompactMode)\n  .cv-al-scroller.LinesAllSung\n  .line:not(.musical-line):not(.static) {\n  scale: 1;\n  opacity: var(--Vocal-Sung-opacity, 0.5);\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer.Fullscreen.MinimalLyricsMode .cv-al-scroller:not(.HideLineBlur) .line.Sung:has(+ .line.Active) {\n  opacity: 0.2;\n} */\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer.MinimalLyricsMode .cv-al-scroller:not(.HideLineBlur) .line.NotSung {\n  scale: var(--scale-amount, 1);\n  margin-bottom: calc(var(--scale-amount)* 7.5px) !important;\n  margin: 0;\n} */\n\n.cv-al-root[data-upstream=true].SpicyRenderer.SimpleLyricsMode\n  .cv-al-scroller\n  .SpicyLyricsScrollContainer[data-lyrics-type=\"Line\"]\n  .line {\n  --gradient-position: 100% !important;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer.Fullscreen.MinimalLyricsMode:not(.CompactMode)\n  .cv-al-scroller:not(.HideLineBlur)\n  .line.Active\n  + .line.Sung:not(.musical-line) {\n  opacity: 0.45 !important;\n}\n\n/* .cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line:not(.Active):not(.musical-line) .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line:not(.Active):not(.musical-line) .letter,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line:not(.Active):not(.musical-line) .letterGroup {\n  transition: text-shadow .2s linear !important;\n} */\n\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.bg-line,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.bg-line .word,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.bg-line .letterGroup,\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line.bg-line .letterGroup .letter {\n  --font-size: calc(var(--DefaultLyricsSize) * 0.75);\n  font-size: var(--font-size) !important;\n  font-weight: 600 !important;\n}\n\n\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .Credits {\n  /* Follows the .cv-al-scroller width (`cqw`, it's a size container), capped at\n     a ratio of the lyrics size. `em` is the parent's font-size, which the\n     scroll container inherits as var(--DefaultLyricsSize) from .cv-al-scroller.\n     A plain `em` ratio doesn't work in narrow views (sidebar card, popup): the\n     lyrics sit at their clamp floor there, which left the credits oversized.\n     The rem inside max() keeps that cap from undercutting the cqw value when\n     the lyrics are small. .SongInfo and .LyricsProvider follow the same scheme. */\n  font-size: clamp(0.8rem, 3.7cqw, max(0.47em, 1rem)) !important;\n  font-weight: 600 !important;\n  opacity: 0.6;\n  margin: max(1cqw, 0.5em) 0 0 !important;\n  scale: 1;\n  color:var(--cv-al-ink);\n}\n\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .LyricsProvider {\n  /* Sizing scheme: see the .Credits note. */\n  font-size: clamp(0.7rem, 3cqw, max(0.34em, 0.875rem)) !important;\n  font-weight: 600 !important;\n  opacity: 0.5;\n  margin: max(.75cqw, 0.4em) 1px 0 !important;\n  scale: 1;\n  color:var(--cv-al-ink);\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .SongInfo .song-info-profile-section {\n  font-weight: 700;\n  opacity: 0.55;\n  transition: opacity 0.21s;\n  text-decoration: underline;\n  cursor: pointer;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .SongInfo .song-info-profile-section:hover {\n  opacity: 1;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer:not(.NoLineHoverBackground) .cv-al-scroller .SpicyLyricsScrollContainer:not([data-lyrics-type=\"Static\"]) .line:not(.musical-line)::before {\n  content: \"\";\n  position: absolute;\n  top: 50%;\n  transform: translate(calc((.25cqw * 2) * -1), -50%);\n  width: calc(100% + .25cqw * 2);\n  height: calc(100% + .85cqw * 2);\n  background-color: rgb(from var(--cv-al-ink) r g b / 0.1);\n  /* The blur is only applied while hovered (see below). Left on at rest, every\n     line carried an invisible backdrop-filter layer the compositor still had\n     to process each frame. It fades with the opacity, so nothing pops. */\n  backdrop-filter: none;\n  opacity: 0;\n  scale: 0.9;\n  border-radius: 16px;\n  transition: opacity .25s ease, backdrop-filter .25s ease, scale .4s linear(0, 0.013 1%, 0.051 2.2%, 0.404 9.8%, 0.51 12.6%, 0.602 15.5%, 0.683 18.7%, 0.754 22.2%, 0.813 26%, 0.861 30.2%, 0.9 34.8%, 0.931 40%, 0.972 52.7%, 0.992 70.2%, 1);\n  transform-origin: center center;\n}\n\n.cv-al-root[data-upstream=true].SpicyRenderer:not(.NoLineHoverBackground) .cv-al-scroller .SpicyLyricsScrollContainer:not([data-lyrics-type=\"Static\"]) .line:hover::before {\n  opacity: 1;\n  scale: 1.05;\n  backdrop-filter: blur(2px);\n}\n.cv-al-root[data-upstream=true] .cv-al-scroller{--DefaultLyricsSize:var(--cv-al-size)!important}\n.cv-al-root[data-upstream=true][data-reduce-motion=true] .line,.cv-al-root[data-upstream=true][data-reduce-motion=true] .word,.cv-al-root[data-upstream=true][data-reduce-motion=true] .letter,.cv-al-root[data-upstream=true][data-reduce-motion=true] .letterGroup{transform:none!important;scale:1!important;animation:none!important;transition:none!important}\n@media(prefers-reduced-motion:reduce){.cv-al-root[data-upstream=true]:not([data-respect-system-motion=false]) .line,.cv-al-root[data-upstream=true]:not([data-respect-system-motion=false]) .word,.cv-al-root[data-upstream=true]:not([data-respect-system-motion=false]) .letter,.cv-al-root[data-upstream=true]:not([data-respect-system-motion=false]) .letterGroup{transform:none!important;scale:1!important;animation:none!important;transition:none!important}}\n",create(env){
 const {Spring,Spline}=global.CvSpicyMotion,performance=env.performance,document=env.document;
 var pi = Math.PI,
    halfPi = pi / 2;

function sinIn(t) {
  return (+t === 1) ? 1 : 1 - Math.cos(t * halfPi);
}

function sinOut(t) {
  return Math.sin(t * halfPi);
}

function sinInOut(t) {
  return (1 - Math.cos(pi * t)) / 2;
}

 const easeSinOut=sinOut;
 const makeStore=value=>{const listeners=new Set();return{get:()=>value,set:next=>{value=next;listeners.forEach(fn=>fn(value))},subscribe:fn=>{listeners.add(fn);fn(value);return()=>listeners.delete(fn)},clear:()=>listeners.clear()}};
 const $currentLyricsType=makeStore('Syllable'),$simpleLyricsMode=makeStore(false),$simpleLyricsModeRenderingType=makeStore('calculate');
 const LyricsObject={Types:{Syllable:{Lines:[]},Line:{Lines:[]},Static:{Lines:[]}}};
 const SimpleLyricsMode_LetterEffectsStrengthConfig={LongerThan:1500,Longer:{Glow:.4,YOffset:.45,Scale:1.103},Shorter:{Glow:.285,YOffset:.1,Scale:1.09}};
 const preHiddenDotLineMs=500,BlurMultiplier=1.25,timeOffset=0,IdleEmphasisLyricsScale=.95,ConvertTime=value=>value*1000,ArabicPersianRegex=/[\u0600-\u06ff]/;
 let onMounted=()=>{},CurrentLineLyricsObject=-1;
 const setOnNewElementMounted=fn=>{onMounted=fn};
 // @ts-ignore pkg has no @types on npm
/* import { CurveInterpolator } from "curve-interpolator"; */

const getSLMAnimation = (duration        ) => {
  return `SLM_Animation ${duration}ms linear forwards`;
};

const getPreSLMAnimation = (duration        ) => {
  return `Pre_SLM_GradientAnimation ${duration}ms linear forwards`;
};

// Define types for animation ranges
                                 
               
                
 

// Methods
const GetSpline = (range                  ) => {
  const times = range.map((value) => value.Time);
  const values = range.map((value) => value.Value);

  return new Spline(times, values);
};

const Clamp = (value        , min        , max        )         => {
  return Math.max(min, Math.min(value, max));
};

const LetterGlowMultiplier_Opacity = 185;

const ScaleRange = [
  { Time: 0, Value: 0.95 },
  { Time: 0.7, Value: 1.0505 /* 1.025 */ },
  { Time: 1, Value: 1 },
];

const LetterScaleRange = [
  { Time: 0, Value: 0.95 },
  { Time: 0.7, Value: 1.175 /* 1.025 */ },
  { Time: 1, Value: 1 },
];

const SimpleLetterScaleRange = [
  { Time: 0, Value: 0.95 },
  { Time: 0.7, Value: 1.07 },
  { Time: 1, Value: 1 },
];

const YOffsetRange = [
  { Time: 0, Value: 1 / 100 },
  { Time: 0.9, Value: -(1 / 60) },
  { Time: 1, Value: 0 },
];

const GlowRange = [
  { Time: 0, Value: 0 },
  { Time: 0.15, Value: 1 },
  { Time: 0.6, Value: 1 },
  { Time: 1, Value: 0 },
];

const SimpleYOffsetRange = [
  { Time: 0, Value: 1 / 100 },
  { Time: 1, Value: -0.033 },
];

const ScaleSpline = GetSpline(ScaleRange);
let LetterScaleSpline = GetSpline(
  $simpleLyricsMode.get() ? SimpleLetterScaleRange : LetterScaleRange
);
let YOffsetSpline = GetSpline(
  $simpleLyricsMode.get() ? SimpleYOffsetRange : YOffsetRange
);

const LetterYOffsetRange = [
  { Time: 0, Value: 1 / 100 },
  { Time: 0.9, Value: -(1 / 56) },
  { Time: 1, Value: 0 },
];


const SimpleLetterYOffsetRange = [
  { Time: 0, Value: 1 / 100 },
  { Time: 0.9, Value: -(1 / 62) },
  { Time: 1, Value: 0 },
];


let LetterYOffsetSpline = GetSpline(
  $simpleLyricsMode.get() ? SimpleLetterYOffsetRange : LetterYOffsetRange
);

const GlowSpline = GetSpline(GlowRange);

const YOffsetDamping = 0.4;
// const YOffsetFrequency = 1.25;
// const ScaleDamping = 0.6;
// const ScaleFrequency = 0.7;
// const GlowDamping = 0.5;
// const GlowFrequency = 1;
const YOffsetFrequency = 1.45;
const ScaleDamping = 0.64;
const ScaleFrequency = 0.88;
const GlowDamping = 0.56;
const GlowFrequency = 1.18;

const getDotOpacityRange = (simpleLyricsMode         ) => [
  // Controls element opacity
  { Time: 0, Value: simpleLyricsMode ? 0.27 : 0.35 }, // Resting (NotSung)
  { Time: 0.6, Value: 1 }, // Peak animation
  { Time: 1, Value: 1 }, // End (Sung)
];

// NEW Dot Animation Constants
const DotAnimations = {
  YOffsetDamping: 0.4,
  YOffsetFrequency: 1.25,
  ScaleDamping: 0.6,
  ScaleFrequency: 0.7,
  GlowDamping: 0.5,
  GlowFrequency: 1,
  OpacityDamping: 0.5,
  OpacityFrequency: 1,

  ScaleRange: [
    { Time: 0, Value: 0.75 }, // Resting (NotSung)
    { Time: 0.7, Value: 1.05 }, // Peak animation
    { Time: 1, Value: 1 }, // End (Sung)
  ],
  YOffsetRange: [
    // Relative to font-size
    { Time: 0, Value: 0 }, // Resting (NotSung)
    { Time: 0.9, Value: -0.12 }, // Peak animation
    { Time: 1, Value: 0 }, // End (Sung)
  ],
  GlowRange: [
    // Controls --text-shadow-opacity and --text-shadow-blur-radius indirectly
    { Time: 0, Value: 0 }, // Resting (NotSung)
    { Time: 0.6, Value: 1 }, // Peak animation
    { Time: 1, Value: 1 }, // End (Sung) - Note: Inspiration code ends at 1, might need adjustment based on visual needs
  ],
};

// DotGroup Animation Constants
const DotGroupAnimations = {
  YOffsetDamping: 0.4,
  YOffsetFrequency: 1.25,
  ScaleDamping: 0.7, // 0.6
  ScaleFrequency: 5, // 4

  ScaleRange: [
    // Time is actually real-time (so in seconds)
    {
      Time: 0,
      Value: 0,
    },
    {
      Time: 0.2,
      Value: 1.05,
    },
    {
      Time: -0.075,
      Value: 1.15,
    },
    {
      Time: -0,
      Value: 0,
    }, // Rest
  ],
  OpacityRange: [
    {
      Time: 0,
      Value: 0,
    },
    {
      Time: 0.5,
      Value: 1,
    },
    {
      Time: -0.075,
      Value: 1,
    },
    {
      Time: -0,
      Value: 0,
    }, // Rest
  ],
  YOffsetRange: [
    // This is relative to the font-size
    {
      Time: 0,
      Value: 1 / 100,
    }, // Lowest
    {
      Time: 0.9,
      Value: -(1 / 60),
    }, // Highest
    {
      Time: 1,
      Value: 0,
    }, // Rest
  ],
};

const DotScaleSpline = GetSpline(DotAnimations.ScaleRange);
const DotYOffsetSpline = GetSpline(DotAnimations.YOffsetRange);
const DotGlowSpline = GetSpline(DotAnimations.GlowRange);
let DotOpacitySpline = GetSpline(getDotOpacityRange($simpleLyricsMode.get()));

const createLetterSprings = () => {
  return {
    Scale: new Spring(LetterScaleSpline.at(0), ScaleFrequency, ScaleDamping),
    YOffset: new Spring(LetterYOffsetSpline.at(0), YOffsetFrequency, YOffsetDamping),
    Glow: new Spring(GlowSpline.at(0), GlowFrequency, GlowDamping),
  };
};

$simpleLyricsMode.subscribe((simpleLyricsMode) => {
  YOffsetSpline = GetSpline(simpleLyricsMode ? SimpleYOffsetRange : YOffsetRange);
  DotOpacitySpline = GetSpline(getDotOpacityRange(simpleLyricsMode));
  LetterYOffsetSpline = GetSpline(simpleLyricsMode? SimpleLetterYOffsetRange : LetterYOffsetRange);
  LetterScaleSpline = GetSpline(simpleLyricsMode ? SimpleLetterScaleRange : LetterScaleRange);
});

// DotGroup splines
//const DotGroupScaleSpline = GetSpline(DotGroupAnimations.ScaleRange);
/* const DotGroupYOffsetSpline = new CurveInterpolator(
	DotGroupAnimations.YOffsetRange.map((metadata) => [metadata.Time, metadata.Value])
); */
//const DotGroupOpacitySpline = GetSpline(DotGroupAnimations.OpacityRange);

const SungLetterGlow = 0.2;

// Promote an element to its own compositor layer for GPU-accelerated animations.
// Only lines go through here. Words, letters and dots get their layer from CSS
// (Mixed.css) while their line is Active: an inline will-change on every word
// kept a few hundred layers alive, and the compositor paid for each of them on
// every frame even though only the active line's words move.
function promoteToGPU(el             )       {
  // Hint to the browser that transform and opacity will change frequently
  el.style.willChange = "transform, opacity, text-shadow, scale";
  // Avoid costly repaints due to backface rendering
  el.style.backfaceVisibility = "hidden";
}

const _gpuPromotedLines = new WeakSet             ();

// Lines blur through text-shadow, never `filter`: hinting filter only bought
// each line an extra offscreen render pass.
function promoteLineToGPU(el             )       {
  if (_gpuPromotedLines.has(el)) return;
  promoteToGPU(el);
  _gpuPromotedLines.add(el);
}

// Last written value per property: a number when comparable, else the raw string.
const _styleCache = new WeakMap                                           ();
// Queue for batched style writes
const _styleQueue = new Map                                  ();

function queueStyle(el             , prop        , value        )       {
  let props = _styleQueue.get(el);
  if (!props) {
    props = new Map                ();
    _styleQueue.set(el, props);
  }
  props.set(prop, value);
}

// `compareValue` is the number behind values parseFloat can't read, like
// translate3d(); without it those fall back to exact string equality and a
// spring's endless sub-pixel decay rewrites the style every frame.
function setStyleIfChanged(
  el             ,
  prop        ,
  value        ,
  epsilon = 0,
  compareValue         
)       {
  let map = _styleCache.get(el);
  if (!map) {
    map = new Map();
    _styleCache.set(el, map);
  }
  let next                  = compareValue ?? parseFloat(value);
  if (Number.isNaN(next)) next = value;
  const prev = map.get(prop);
  if (prev !== undefined) {
    if (typeof prev === "number" && typeof next === "number") {
      if (Math.abs(prev - next) <= epsilon) return;
    } else if (prev === next) {
      return;
    }
  }
  queueStyle(el, prop, value);
  map.set(prop, next);
}

// classList.add/remove queue a MutationObserver record even when nothing changes.
function setClass(el             , cls        , on         )       {
  if (el.classList.contains(cls) !== on) el.classList.toggle(cls, on);
}

function flushStyleBatch()       {
  if (_styleQueue.size === 0) return;
  for (const [el, props] of _styleQueue) {
    for (const [prop, value] of props) {
      el.style.setProperty(prop, value);
    }
  }
  _styleQueue.clear();
}

const createWordSprings = () => {
  if ($simpleLyricsMode.get()) {
    return {
      Scale: {
        Step: () => {},
        SetGoal: () => {},
      },
      /* YOffset: {
        Step: () => {},
        SetGoal: () => {},
      }, */
      YOffset: new Spring(YOffsetSpline.at(0), YOffsetFrequency, YOffsetDamping),
      Glow: {
        Step: () => {},
        SetGoal: () => {},
      },
    };
  }
  return {
    Scale: new Spring(ScaleSpline.at(0), ScaleFrequency, ScaleDamping),
    YOffset: new Spring(YOffsetSpline.at(0), YOffsetFrequency, YOffsetDamping),
    Glow: new Spring(GlowSpline.at(0), GlowFrequency, GlowDamping),
  };
};

// NEW Dot Springs Function
const createDotSprings = () => {
  if ($simpleLyricsMode.get()) {
    return {
      Scale: {
        Step: () => {},
        SetGoal: () => {},
      },
      YOffset: {
        Step: () => {},
        SetGoal: () => {},
      },
      Glow: {
        Step: () => {},
        SetGoal: () => {},
      },
      Opacity: new Spring(
        DotOpacitySpline.at(0),
        DotAnimations.OpacityFrequency,
        DotAnimations.OpacityDamping
      ),
    };
  }
  return {
    Scale: new Spring(
      DotScaleSpline.at(0),
      DotAnimations.ScaleFrequency,
      DotAnimations.ScaleDamping
    ),
    YOffset: new Spring(
      DotYOffsetSpline.at(0),
      DotAnimations.YOffsetFrequency,
      DotAnimations.YOffsetDamping
    ),
    Glow: new Spring(DotGlowSpline.at(0), DotAnimations.GlowFrequency, DotAnimations.GlowDamping),
    Opacity: new Spring(
      DotOpacitySpline.at(0),
      DotAnimations.OpacityFrequency,
      DotAnimations.OpacityDamping
    ),
  };
};

// DotGroup Springs Function - for animating the entire dotGroup element
// eslint-disable-next-line @typescript-eslint/no-unused-vars
const _createDotGroupSprings = () => {
  /*   if ($simpleLyricsMode.get()) {
    return {
      Scale: {
        Step: () => {},
        SetGoal: () => {},
      },
      YOffset: {
        Step: () => {},
        SetGoal: () => {},
      },
      Opacity: {
        Step: () => {},
        SetGoal: () => {},
      },
    }
  } */
  return {
    Scale: new Spring(0, DotGroupAnimations.ScaleFrequency, DotGroupAnimations.ScaleDamping),
    YOffset: new Spring(0, DotGroupAnimations.YOffsetFrequency, DotGroupAnimations.YOffsetDamping),
    Opacity: new Spring(0, DotGroupAnimations.YOffsetFrequency, DotGroupAnimations.YOffsetDamping),
  };
};

// Visual Constants
const LineGlowRange = [
  {
    Time: 0,
    Value: 0,
  },
  {
    Time: 0.5,
    Value: 1,
  },
  {
    Time: 1,
    Value: 0,
  },
];
const LineGlowSpline = GetSpline(LineGlowRange);

const LineGlowDamping = 0.5;
const LineGlowFrequency = 1;

const createLineSprings = () => {
  if ($simpleLyricsMode.get()) {
    return {
      Glow: {
        Step: () => {},
        SetGoal: () => {},
      },
    };
  }
  return {
    Glow: new Spring(LineGlowSpline.at(0), LineGlowFrequency, LineGlowDamping),
  };
};

let Blurring_LastLine                = null;
//const SKIP_ANIMATING_ACTIVE_WORD_DURATION = 235;
let lastFrameTime = performance.now();

// When the virtualizer mounts a previously off-screen element, reset
// Blurring_LastLine so that applyBlur runs on the next animation frame and
// writes the correct --BlurAmount to the freshly connected element.
setOnNewElementMounted(() => {
  Blurring_LastLine = null;
});

function findActiveElement(currentTime        )      {
  const ProcessedPosition = currentTime + timeOffset;
  const CurrentLyricsType = $currentLyricsType.get();

  if (!CurrentLyricsType || CurrentLyricsType === "None") return null;

  if (CurrentLyricsType === "Syllable") {
    const lines = LyricsObject.Types.Syllable.Lines;
    for (const line of lines) {
      if (getElementState(ProcessedPosition, line.StartTime, line.EndTime) === "Active") {
        if (line.DotLine && line.Syllables?.Lead) {
          const dotArray = line.Syllables.Lead;
          for (const dot of dotArray) {
            if (getElementState(ProcessedPosition, dot.StartTime, dot.EndTime) === "Active") {
              return [dot, "dot"];
            }
          }
        } else if (line.Syllables?.Lead) {
          const words = line.Syllables.Lead;
          for (const word of words) {
            if (word.Dot) continue;
            if (getElementState(ProcessedPosition, word.StartTime, word.EndTime) === "Active") {
              if (word.LetterGroup && word.Letters) {
                for (const letter of word.Letters) {
                  if (
                    getElementState(ProcessedPosition, letter.StartTime, letter.EndTime) ===
                    "Active"
                  ) {
                    return [letter, "letter"];
                  }
                }
              }
              return [word, word.LetterGroup ? "letterGroup" : "word"];
            }
          }
        }
        return [line, "line"];
      }
    }
  } else if (CurrentLyricsType === "Line") {
    const lines = LyricsObject.Types.Line.Lines;
    for (const line of lines) {
      if (getElementState(ProcessedPosition, line.StartTime, line.EndTime) === "Active") {
        if (line.DotLine && line.Syllables?.Lead) {
          const dotArray = line.Syllables.Lead;
          for (const dot of dotArray) {
            if (getElementState(ProcessedPosition, dot.StartTime, dot.EndTime) === "Active") {
              return [dot, "dot"];
            }
          }
        }
        return [line, "line"];
      }
    }
  }

  return null;
}

function setBlurringLastLine(c               ) {
  Blurring_LastLine = c;
}

function getElementState(
  currentTime        ,
  startTime        ,
  endTime        
)                                {
  if (currentTime < startTime) return "NotSung";
  if (currentTime >= endTime) return "Sung";
  return "Active";
}

function getProgressPercentage(currentTime        , startTime        , endTime        )         {
  if (currentTime <= startTime) return 0;
  if (currentTime >= endTime) return 1;
  return (currentTime - startTime) / (endTime - startTime);
}

let lastAnimateFrameTime = 0;

function Animate(position        )       {
  const ProcessedPosition = position + timeOffset - ($simpleLyricsMode.get() ? 33.5 : 0);

  const now = performance.now();

  const deltaTime = (now - lastFrameTime) / 1000;
  lastFrameTime = now;
  lastAnimateFrameTime = now;

  const CurrentLyricsType = $currentLyricsType.get();

  if (!CurrentLyricsType || CurrentLyricsType === "None") return;

  // Define proper types for the arrays and indices
  const applyBlur = (
    arr                                                                         ,
    activeIndex        ,
    blurMultiplierValue        
  )       => {
    if (!arr[activeIndex]) return;

    // Promote line elements for filter changes
    promoteLineToGPU(arr[activeIndex].HTMLElement);

    const max = BlurMultiplier * 5 + BlurMultiplier * 0.465;

    for (let i = 0; i < arr.length; i++) {
      const el = arr[i].HTMLElement;
      // The virtualizer only mounts a small window of elements at a time.
      // Skip elements that are not in the DOM — writing styles to detached
      // elements is wasteful: it populates _styleQueue with hundreds of entries
      // that flushStyleBatch() then has to flush (style.setProperty on each),
      // creating a large burst of DOM work every time the active line changes.
      // When an off-screen element is later mounted, the next active-line change
      // will call applyBlur again and catch it with the correct values.
      if (!el.isConnected) continue;
      const state = getElementState(ProcessedPosition, arr[i].StartTime, arr[i].EndTime);
      const distance = Math.abs(i - activeIndex);
      const blurAmount = distance === 0 ? 0 : Math.min(blurMultiplierValue * distance, max);

      // Active elements and the active line get zero blur
      const value = state === "Active" || distance === 0 ? "0px" : `${blurAmount}px`;

      // Cache + batch style writes to avoid thrash
      setStyleIfChanged(el, "--BlurAmount", value, 0.25);

      // Hint filter changes to the compositor
      promoteLineToGPU(el);
    }
  };

  /* const applyDistance = (arr: Array<{HTMLElement: HTMLElement; StartTime: number; EndTime: number}>,
                     activeIndex: number): void => {
      if (!arr[activeIndex]) return;

      arr[activeIndex].HTMLElement.style.setProperty("--active-line-distance", "0");

      for (let i = activeIndex + 1; i < arr.length; i++) {
          if (getElementState(ProcessedPosition, arr[i].StartTime, arr[i].EndTime) === "Active") {
            arr[i].HTMLElement.style.setProperty("--active-line-distance", "0");
          } else {
            const maxDist = arr.length - 1 - activeIndex;
            const dist = i - activeIndex;
            const newDist = maxDist - dist + 1;
            arr[i].HTMLElement.style.setProperty("--active-line-distance", `${newDist}`);
          }
      }

      for (let i = activeIndex - 1; i >= 0; i--) {
          if (getElementState(ProcessedPosition, arr[i].StartTime, arr[i].EndTime) === "Active") {
            arr[i].HTMLElement.style.setProperty("--active-line-distance", "0");
          } else {
            const maxDist = activeIndex;
            const dist = activeIndex - i;
            const newDist = maxDist - dist + 1;
            arr[i].HTMLElement.style.setProperty("--active-line-distance", `${newDist}`);
          }
      }
  }; */

  /* const applyScale = (arr: Array<{HTMLElement: HTMLElement; StartTime: number; EndTime: number}>,
                     activeIndex: number): void => {
      if (!arr[activeIndex]) return;

      arr[activeIndex].HTMLElement.style.setProperty("--scale-amount", "0");

      const baseScale = 0.95;
      const falloff = 0.018;

      for (let i = activeIndex + 1; i < arr.length; i++) {
          const distance = i - activeIndex;
          const amount = Math.max(0, baseScale - (falloff * distance));
          if (getElementState(ProcessedPosition, arr[i].StartTime, arr[i].EndTime) === "Active") {
              arr[i].HTMLElement.style.setProperty("--scale-amount", "0");
          } else {
              arr[i].HTMLElement.style.setProperty("--scale-amount", `${amount}`);
          }
      }

      for (let i = activeIndex - 1; i >= 0; i--) {
          const distance = activeIndex - i;
          const amount = Math.max(0, baseScale - (falloff * distance));
          if (getElementState(ProcessedPosition, arr[i].StartTime, arr[i].EndTime) === "Active") {
            arr[i].HTMLElement.style.setProperty("--scale-amount", `0`);
          } else {
            arr[i].HTMLElement.style.setProperty("--scale-amount", `${amount}`);
          }
      }
  }; */

  // Whether every mounted line has been sung, for LinesAllSung below.
  let mountedLine                     = null;
  let anyLineUnsung = false;

  if (CurrentLyricsType === "Syllable") {
    const arr = LyricsObject.Types.Syllable.Lines;

    for (let index = 0; index < arr.length; index++) {
      const line = arr[index];
      if (!line.HTMLElement.isConnected) continue;
      const lineState = getElementState(ProcessedPosition, line.StartTime, line.EndTime);
      mountedLine ??= line.HTMLElement;
      if (lineState !== "Sung") anyLineUnsung = true;

      if (lineState === "Active") {
        if (Blurring_LastLine !== index) {
          applyBlur(arr, index, BlurMultiplier);
          //applyScale(arr, index);
          Blurring_LastLine = index;
        }

        if (!line.HTMLElement.classList.contains("Active")) {
          line.HTMLElement.classList.add("Active");
        }

        if (line.HTMLElement.classList.contains("NotSung")) {
          line.HTMLElement.classList.remove("NotSung");
        }

        if (line.HTMLElement.classList.contains("Sung")) {
          line.HTMLElement.classList.remove("Sung");
        }

        if (line.DotLine) {
          if (ProcessedPosition > line.EndTime - preHiddenDotLineMs) {
            if (!line.HTMLElement.classList.contains("pre-hidden")) {
              line.HTMLElement.classList.add("pre-hidden");
            }
          } else {
            if (line.HTMLElement.classList.contains("pre-hidden")) {
              line.HTMLElement.classList.remove("pre-hidden");
            }
          }
        }

        /* if (line.HTMLElement.classList.contains("FeelSung")) {
                  line.HTMLElement.classList.remove("FeelSung");
              } */

        // Check if Syllables exists and has Lead property
        if (!line.Syllables?.Lead) {
          console.warn("Line has no Syllables.Lead array");
          continue;
        }

        const words = line.Syllables.Lead;
        for (let wordIndex = 0; wordIndex < words.length; wordIndex++) {
          const word = words[wordIndex];
          const wordState = getElementState(ProcessedPosition, word.StartTime, word.EndTime);
          const percentage = getProgressPercentage(ProcessedPosition, word.StartTime, word.EndTime);

          const isLetterGroup = word?.LetterGroup;
          const isDot = word?.Dot;

          if (!isDot) {
            if (!word.AnimatorStore) {
              word.AnimatorStore = createWordSprings();
              word.AnimatorStore.Scale.SetGoal(ScaleSpline.at(0), true);
              word.AnimatorStore.YOffset.SetGoal(YOffsetSpline.at(0), true);
              word.AnimatorStore.Glow.SetGoal(GlowSpline.at(0), true);
            }

            let targetScale        ;
            let targetYOffset        ;
            let targetGlow        ;
            let targetGradientPos        ;

            // eslint-disable-next-line @typescript-eslint/no-unused-vars
            const totalDuration = word.EndTime - word.StartTime; // Kept for future reference

            if (wordState === "Active") {
              targetScale = ScaleSpline.at(percentage);
              targetYOffset = YOffsetSpline.at(percentage);
              targetGlow = GlowSpline.at(percentage);
              if ($simpleLyricsMode.get()) {
                targetGradientPos = -50 + 120 * percentage;
              } else {
                targetGradientPos = -20 + 120 * percentage;
              }
            } else if (wordState === "NotSung") {
              targetScale = ScaleSpline.at(0);
              targetYOffset = YOffsetSpline.at(0);
              targetGlow = GlowSpline.at(0);
              if ($simpleLyricsMode.get()) {
                targetGradientPos = -50;
              } else {
                targetGradientPos = -20;
              }
            } else {
              // Sung
              targetScale = ScaleSpline.at(1);
              targetYOffset = YOffsetSpline.at(1);
              targetGlow = GlowSpline.at(1);
              targetGradientPos = 100;
            }

            word.AnimatorStore.Scale.SetGoal(targetScale);
            word.AnimatorStore.YOffset.SetGoal(targetYOffset);
            word.AnimatorStore.Glow.SetGoal(targetGlow);

            const currentScale = word.AnimatorStore.Scale.Step(deltaTime);
            const currentYOffset = word.AnimatorStore.YOffset.Step(deltaTime);
            const currentGlow = word.AnimatorStore.Glow.Step(deltaTime);

            setStyleIfChanged(word.HTMLElement, "scale", `${currentScale}`, 0.001);
            // Use translate3d to ensure GPU-accelerated transforms
            setStyleIfChanged(
              word.HTMLElement,
              "transform",
              `translate3d(0, calc(var(--DefaultLyricsSize) * ${currentYOffset}), 0)`,
              0.0001,
              currentYOffset
            );
            if (isLetterGroup) {
              if ($simpleLyricsMode.get()) {
                if (wordState === "Active") {
                  if ($simpleLyricsModeRenderingType.get() === "animate") {
                    const nextWord = words[wordIndex + 1];
                    if (nextWord && !nextWord?.LetterGroup) {
                      if (!nextWord.PreSLMAnimated) {
                        nextWord.PreSLMAnimated = true;
                        nextWord.HTMLElement.style.removeProperty("--SLM_GradientPosition");
                        setTimeout(
                          () => {
                            nextWord.HTMLElement.style.animation = getPreSLMAnimation(250);
                          },
                          Number(totalDuration * 0.845 - 130) ?? totalDuration
                        );
                      }
                    }
                  }
                }
              }
            }
            if (!isLetterGroup) {
              if ($simpleLyricsMode.get()) {
                if (wordState === "Active" && !word.SLMAnimated) {
                  if ($simpleLyricsModeRenderingType.get() === "calculate") {
                    word.HTMLElement.style.setProperty(
                      "--SLM_GradientPosition",
                      `${targetGradientPos}%`
                    );
                  } else {
                    word.HTMLElement.style.removeProperty("--SLM_GradientPosition");
                    //word.HTMLElement.style.removeProperty("--SLM_TranslateY");
                    word.HTMLElement.style.animation = getSLMAnimation(totalDuration);
                    word.SLMAnimated = true;
                    word.PreSLMAnimated = false;
                    const nextWord = words[wordIndex + 1];
                    if (nextWord) {
                      if (!nextWord.PreSLMAnimated) {
                        nextWord.PreSLMAnimated = true;
                        nextWord.HTMLElement.style.removeProperty("--SLM_GradientPosition");
                        setTimeout(
                          () => {
                            nextWord.HTMLElement.style.animation = getPreSLMAnimation(125);
                          },
                          Number(totalDuration * 0.6 - 22) ?? totalDuration
                        );
                      }
                    }
                  }
                }
                if (wordState === "NotSung") {
                  if ($simpleLyricsModeRenderingType.get() === "calculate") {
                    word.HTMLElement.style.setProperty(
                      "--SLM_GradientPosition",
                      `${targetGradientPos}%`
                    );
                  } else {
                    if (!word.PreSLMAnimated) {
                      word.HTMLElement.style.animation = "none";
                      word.HTMLElement.style.setProperty("--SLM_GradientPosition", "-50%");
                      //word.HTMLElement.style.setProperty("--SLM_TranslateY", "0.01");
                    }
                    word.SLMAnimated = false;
                    /* word.PreSLMAnimated = false; */
                  }
                }
                if (wordState === "Sung") {
                  if ($simpleLyricsModeRenderingType.get() === "calculate") {
                    word.HTMLElement.style.setProperty(
                      "--SLM_GradientPosition",
                      `${targetGradientPos}%`
                    );
                  } else {
                    word.HTMLElement.style.animation = "none";
                    word.HTMLElement.style.setProperty("--SLM_GradientPosition", "100%");
                    //word.HTMLElement.style.setProperty("--SLM_TranslateY", "-0.03");
                    //word.HTMLElement.style.animation = getSLMAnimation(0);
                    word.SLMAnimated = false;
                    word.PreSLMAnimated = false;
                  }
                }
              } else {
                setStyleIfChanged(word.HTMLElement, "--gradient-position", `${targetGradientPos}%`);
              }
              // Reduce redundant writes using thresholds for smoother performance
              setStyleIfChanged(
                word.HTMLElement,
                "--text-shadow-blur-radius",
                `${4 + 2 * currentGlow * 1}px`,
                0.5
              );
              setStyleIfChanged(
                word.HTMLElement,
                "--text-shadow-opacity",
                `${Math.min(currentGlow * 35, 100)}%`,
                1
              );
            }
          } else if (isDot && !isLetterGroup) {
            // DotGroup
            // (still undone)
            /* {

                        // const dotGroupPercentage = getProgressPercentage(ProcessedPosition, dotGroup.StartTime, dotGroup.EndTime);

                        const relativeTime = ((ProcessedPosition / 1000) - dotGroup.StartTime)
		                    const timeScale = Clamp((relativeTime / dotGroup.TotalTime), 0, 1)

                        let yOffset: number;
                        if (dotGroupState === 'Sung') {
                          yOffset = DotGroupYOffsetSpline.getPointAt(1)[1]
                        } else {
                          yOffset = DotGroupYOffsetSpline.getPointAt(timeScale)[1]
                        }

                        // Find our scale/opacity points
                        const scaleIntersections = ((line as any).MainScaleSpline.getIntersects(timeScale) as number[][])
                        const opacityIntersections = ((line as any).MainOpacitySpline.getIntersects(timeScale) as number[][])
                        const scale = (
                          (scaleIntersections.length === 0) ? 1
                          : scaleIntersections[scaleIntersections.length - 1][1]
                        );
                        
                        const opacity = (
                          (opacityIntersections.length === 0) ? 1
                          : opacityIntersections[opacityIntersections.length - 1][1]
                        ) as any;

                        (line.AnimatorStore as any).Scale.SetGoal(scale);
                        (line.AnimatorStore as any).YOffset.SetGoal(yOffset);
                        (line.AnimatorStore as any).Opacity.SetGoal(opacity);

                        const currentScale = (line.AnimatorStore as any).Scale.Step(deltaTime);
                        const currentYOffset = (line.AnimatorStore as any).YOffset.Step(deltaTime);
                        const currentOpacity = (line.AnimatorStore as any).Opacity.Step(deltaTime);

                        dotGroup.HTMLElement.style.transform = `translateY(calc(var(--DefaultLyricsSize) * ${currentYOffset}))`;
                        dotGroup.HTMLElement.style.scale = currentScale.toString();
                        dotGroup.HTMLElement.style.opacity = currentOpacity.toString();
                      } */

            // Refactored Dot Animation using Springs
            if (!word.AnimatorStore) {
              word.AnimatorStore = createDotSprings();
              word.AnimatorStore.Scale.SetGoal(DotScaleSpline.at(0), true);
              word.AnimatorStore.YOffset.SetGoal(DotYOffsetSpline.at(0), true);
              word.AnimatorStore.Glow.SetGoal(DotGlowSpline.at(0), true);
              word.AnimatorStore.Opacity.SetGoal(DotOpacitySpline.at(0), true);
            }

            let targetScale        ;
            let targetYOffset        ;
            let targetGlow        ;
            let targetOpacity        ;

            if (wordState === "Active") {
              targetScale = DotScaleSpline.at(percentage);
              targetYOffset = DotYOffsetSpline.at(percentage);
              targetGlow = DotGlowSpline.at(percentage);
              targetOpacity = DotOpacitySpline.at(percentage);
            } else if (wordState === "NotSung") {
              targetScale = DotScaleSpline.at(0);
              targetYOffset = DotYOffsetSpline.at(0);
              targetGlow = DotGlowSpline.at(0);
              targetOpacity = DotOpacitySpline.at(0);
            } else {
              // Sung
              targetScale = DotScaleSpline.at(1);
              targetYOffset = DotYOffsetSpline.at(1);
              targetGlow = DotGlowSpline.at(1);
              targetOpacity = DotOpacitySpline.at(1);
            }

            word.AnimatorStore.Scale.SetGoal(targetScale);
            word.AnimatorStore.YOffset.SetGoal(targetYOffset);
            word.AnimatorStore.Glow.SetGoal(targetGlow);
            word.AnimatorStore.Opacity.SetGoal(targetOpacity);

            const currentScale = word.AnimatorStore.Scale.Step(deltaTime);
            const currentYOffset = word.AnimatorStore.YOffset.Step(deltaTime);
            const currentGlow = word.AnimatorStore.Glow.Step(deltaTime);
            const currentOpacity = word.AnimatorStore.Opacity.Step(deltaTime);

            // Use translate3d to ensure GPU-accelerated transforms
            setStyleIfChanged(
              word.HTMLElement,
              "transform",
              `translate3d(0, calc(var(--DefaultLyricsSize) * ${currentYOffset ?? 0}), 0)`,
              0.0001,
              currentYOffset ?? 0
            ); // Use --DefaultLyricsSize
            setStyleIfChanged(word.HTMLElement, "scale", `${currentScale}`, 0.001);
            setStyleIfChanged(word.HTMLElement, "opacity", `${currentOpacity}`, 0.001);
            setStyleIfChanged(
              word.HTMLElement,
              "--text-shadow-blur-radius",
              `${4 + 6 * currentGlow}px`,
              0.5
            ); // Match inspiration
            setStyleIfChanged(
              word.HTMLElement,
              "--text-shadow-opacity",
              `${currentGlow * 90}%`,
              1
            ); // Match inspiration
          }

          if (isLetterGroup && word.Letters) {
            if (wordState === "Active") {
              for (let k = 0; k < word.Letters.length; k++) {
                const letter = word.Letters[k];

                if (!letter.AnimatorStore) {
                  letter.AnimatorStore = createLetterSprings();
                  letter.AnimatorStore.Scale.SetGoal(LetterScaleSpline.at(0), true);
                  letter.AnimatorStore.YOffset.SetGoal(LetterYOffsetSpline.at(0), true);
                  letter.AnimatorStore.Glow.SetGoal(GlowSpline.at(0), true);
                }

                let targetScale        ,
                  targetYOffset        ,
                  targetGlow        ,
                  targetGradient        ;

                // Find active letter info (needed only for Active state calculation)
                let activeLetterIndex = -1;
                let activeLetterPercentage = 0;
                if (wordState === "Active" && word.Letters) {
                  for (let i = 0; i < word.Letters.length; i++) {
                    if (
                      getElementState(
                        ProcessedPosition,
                        word.Letters[i].StartTime,
                        word.Letters[i].EndTime
                      ) === "Active"
                    ) {
                      activeLetterIndex = i;
                      activeLetterPercentage = getProgressPercentage(
                        ProcessedPosition,
                        word.Letters[i].StartTime,
                        word.Letters[i].EndTime
                      );
                      break;
                    }
                  }
                }

                // Determine initial targets based on word state
                // wordState is Active - Default to resting, then apply proximity-based animation
                targetScale = LetterScaleSpline.at(0); // Default active state target is resting
                targetYOffset = LetterYOffsetSpline.at(0);
                targetGlow = GlowSpline.at(0);

                // --- Handle individual letter states ---
                const letterState = getElementState(
                  ProcessedPosition,
                  letter.StartTime,
                  letter.EndTime
                );

                // Apply proximity-based animation if an active letter is found
                if (activeLetterIndex !== -1) {
                  // Get the base animation values for the active letter
                  const percentageCount = $simpleLyricsMode.get()
                    ? getProgressPercentage(ProcessedPosition, word.StartTime, word.EndTime)
                    : activeLetterPercentage;

                  const config = SimpleLyricsMode_LetterEffectsStrengthConfig;
                  const baseScale =
                  LetterScaleSpline.at(percentageCount) *
                    ($simpleLyricsMode.get()
                      ? word.TotalTime > config.LongerThan
                        ? config.Longer.Scale
                        : config.Shorter.Scale
                      : 1);
                  const baseYOffset =
                    LetterYOffsetSpline.at(percentageCount) *
                    ($simpleLyricsMode.get()
                      ? word.TotalTime > config.LongerThan
                        ? config.Longer.YOffset
                        : config.Shorter.YOffset
                      : 1);
                  const baseGlow =
                    GlowSpline.at(percentageCount) *
                    ($simpleLyricsMode.get()
                      ? word.TotalTime > config.LongerThan
                        ? config.Longer.Glow
                        : config.Shorter.Glow
                      : 1);

                  // Get the resting values
                  const restingScale = LetterScaleSpline.at(0);
                  const restingYOffset = LetterYOffsetSpline.at(0);
                  const restingGlow = GlowSpline.at(0);

                  // Calculate distance from active letter and apply smooth falloff
                  const distance = Math.abs(k - activeLetterIndex);

                  // Use a steeper falloff curve for proximity effect
                  // This creates a more pronounced difference between the active letter and others
                  // Make the falloff much steeper for a bolder active letter scaling
                  const falloff = Math.max(0, 1 / (1 + Math.pow(distance, 2.8)));
                  const glowFalloff = Math.max(0, 1 / (1 + distance * 0.9));
          
                  // Apply the proximity-based animation values
                  targetScale = restingScale + (baseScale - restingScale) * falloff;
                  targetYOffset = restingYOffset + (baseYOffset - restingYOffset) * falloff;
                  targetGlow = restingGlow + (baseGlow - restingGlow) * glowFalloff;
                } // else - if no active letter, targets remain at resting state set above

                // Only override values for NotSung letters or for letters in a non-Active word
                if (letterState === "NotSung" && !$simpleLyricsMode.get()) {
                  // NotSung letters always use resting values
                  targetScale = LetterScaleSpline.at(0);
                  targetYOffset = LetterYOffsetSpline.at(0);
                  targetGlow = GlowSpline.at(0);
                } else if (letterState === "Sung" && activeLetterIndex === -1) {
                  // Only apply SungLetterGlow to letters in words that don't have an active letter
                  // This preserves our proximity-based animation for active words
                  targetGlow = GlowSpline.at(SungLetterGlow);
                }

                // --- Determine Gradient based on individual letter state ---
                if (letterState === "NotSung") {
                  if ($simpleLyricsMode.get()) {
                    targetGradient = -50;
                  } else {
                    targetGradient = -20;
                  }
                } else if (letterState === "Sung") {
                  targetGradient = 100;
                } else {
                  // Active
                  // Only the *actual* active letter gets the animated gradient
                  targetGradient =
                    k === activeLetterIndex ? -20 + 120 * easeSinOut(activeLetterPercentage) : -20;
                  if ($simpleLyricsMode.get()) {
                    targetGradient =
                      k === activeLetterIndex
                        ? -50 + 120 * easeSinOut(activeLetterPercentage)
                        : -50;
                  } else {
                    targetGradient =
                      k === activeLetterIndex
                        ? -20 + 120 * easeSinOut(activeLetterPercentage)
                        : -20;
                  }
                }

                // Set spring goals (smooth animation)
                letter.AnimatorStore.Scale.SetGoal(targetScale);
                letter.AnimatorStore.YOffset.SetGoal(targetYOffset);
                letter.AnimatorStore.Glow.SetGoal(targetGlow);

                // Step springs
                const currentScale = letter.AnimatorStore.Scale.Step(deltaTime);
                const currentYOffset = letter.AnimatorStore.YOffset.Step(deltaTime);
                const currentGlow = letter.AnimatorStore.Glow.Step(deltaTime);

                const totalDuration = letter.EndTime - letter.StartTime;
                // Apply styles from springs and calculated gradient
                if ($simpleLyricsMode.get()) {
                  if ($simpleLyricsModeRenderingType.get() === "calculate") {
                    letter.HTMLElement.style.setProperty(
                      "--SLM_GradientPosition",
                      `${targetGradient}%`
                    );
                  } else {
                    if (letterState === "Active" && !letter.SLMAnimated) {
                      letter.HTMLElement.style.removeProperty("--SLM_GradientPosition");
                      letter.HTMLElement.style.animation = getSLMAnimation(totalDuration);
                      letter.SLMAnimated = true;
                    }
                    if (letterState === "NotSung") {
                      if (!letter.PreSLMAnimated) {
                        letter.HTMLElement.style.animation = "none";
                        letter.HTMLElement.style.setProperty("--SLM_GradientPosition", "-50%");
                      }
                      letter.SLMAnimated = false;
                    }
                    if (letterState === "Sung") {
                      letter.HTMLElement.style.animation = "none";
                      letter.HTMLElement.style.setProperty("--SLM_GradientPosition", "100%");
                      // letter.HTMLElement.style.animation = getSLMAnimation(0);
                      letter.SLMAnimated = false;
                    }
                  }
                } else {
                  setStyleIfChanged(letter.HTMLElement, "--gradient-position", `${targetGradient}%`);
                }
                // Use translate3d to ensure GPU-accelerated transforms
                setStyleIfChanged(
                  letter.HTMLElement,
                  "transform",
                  `translate3d(0, calc(var(--DefaultLyricsSize) * ${currentYOffset * 2}), 0)`,
                  0.0001,
                  currentYOffset * 2
                );
                setStyleIfChanged(letter.HTMLElement, "scale", `${currentScale}`, 0.001);
                setStyleIfChanged(
                  letter.HTMLElement,
                  "--text-shadow-blur-radius",
                  `${4 + 12 * currentGlow}px`,
                  0.5
                );
                setStyleIfChanged(
                  letter.HTMLElement,
                  "--text-shadow-opacity",
                  `${currentGlow * LetterGlowMultiplier_Opacity}%`,
                  1
                );
              }
            } else if (wordState === "NotSung" && word.Letters) {
              for (let k = 0; k < word.Letters.length; k++) {
                const letter = word.Letters[k];

                if (!letter.AnimatorStore) {
                  letter.AnimatorStore = createLetterSprings();
                  letter.AnimatorStore.Scale.SetGoal(LetterScaleSpline.at(0), true);
                  letter.AnimatorStore.YOffset.SetGoal(LetterYOffsetSpline.at(0), true);
                  letter.AnimatorStore.Glow.SetGoal(GlowSpline.at(0), true);
                }

                letter.AnimatorStore.Scale.SetGoal(LetterScaleSpline.at(0));
                letter.AnimatorStore.YOffset.SetGoal(LetterYOffsetSpline.at(0));
                letter.AnimatorStore.Glow.SetGoal(GlowSpline.at(0));

                const currentScale = letter.AnimatorStore.Scale.Step(deltaTime);
                const currentYOffset = letter.AnimatorStore.YOffset.Step(deltaTime);
                const currentGlow = letter.AnimatorStore.Glow.Step(deltaTime);

                if ($simpleLyricsMode.get()) {
                  letter.HTMLElement.style.animation = "none";
                  letter.HTMLElement.style.setProperty("--SLM_GradientPosition", "-50%");
                } else {
                  setStyleIfChanged(letter.HTMLElement, "--gradient-position", `-20%`);
                }

                setStyleIfChanged(
                  letter.HTMLElement,
                  "transform",
                  `translate3d(0, calc(var(--DefaultLyricsSize) * ${currentYOffset * 2}), 0)`,
                  0.0001,
                  currentYOffset * 2
                );
                setStyleIfChanged(letter.HTMLElement, "scale", `${currentScale}`, 0.001);
                setStyleIfChanged(
                  letter.HTMLElement,
                  "--text-shadow-blur-radius",
                  `${4 + 12 * currentGlow}px`,
                  0.5
                );
                setStyleIfChanged(
                  letter.HTMLElement,
                  "--text-shadow-opacity",
                  `${currentGlow * LetterGlowMultiplier_Opacity}%`,
                  1
                );
              }
            } else if (wordState === "Sung" && word.Letters) {
              for (let k = 0; k < word.Letters.length; k++) {
                const letter = word.Letters[k];

                if (!letter.AnimatorStore) {
                  letter.AnimatorStore = createLetterSprings();
                  letter.AnimatorStore.Scale.SetGoal(LetterScaleSpline.at(0), true);
                  letter.AnimatorStore.YOffset.SetGoal(LetterYOffsetSpline.at(0), true);
                  letter.AnimatorStore.Glow.SetGoal(GlowSpline.at(0), true);
                }

                letter.AnimatorStore.Scale.SetGoal(LetterScaleSpline.at(1));
                letter.AnimatorStore.YOffset.SetGoal(LetterYOffsetSpline.at(1));
                letter.AnimatorStore.Glow.SetGoal(GlowSpline.at(1));

                const currentScale = letter.AnimatorStore.Scale.Step(deltaTime);
                const currentYOffset = letter.AnimatorStore.YOffset.Step(deltaTime);
                const currentGlow = letter.AnimatorStore.Glow.Step(deltaTime);

                if ($simpleLyricsMode.get()) {
                  letter.HTMLElement.style.animation = "none";
                  letter.HTMLElement.style.setProperty("--SLM_GradientPosition", "100%");
                } else {
                  setStyleIfChanged(letter.HTMLElement, "--gradient-position", `100%`);
                }
                setStyleIfChanged(
                  letter.HTMLElement,
                  "transform",
                  `translate3d(0, calc(var(--DefaultLyricsSize) * ${currentYOffset * 2}), 0)`,
                  0.0001,
                  currentYOffset * 2
                );
                setStyleIfChanged(letter.HTMLElement, "scale", `${currentScale}`, 0.001);
                setStyleIfChanged(
                  letter.HTMLElement,
                  "--text-shadow-blur-radius",
                  `${4 + 12 * currentGlow}px`,
                  0.5
                );
                setStyleIfChanged(
                  letter.HTMLElement,
                  "--text-shadow-opacity",
                  `${currentGlow * LetterGlowMultiplier_Opacity}%`,
                  1
                );
              }
            }
          }
        }
      } else if (lineState === "NotSung") {
        setClass(line.HTMLElement, "NotSung", true);
        setClass(line.HTMLElement, "Sung", false);
        if (line.HTMLElement.classList.contains("Active")) {
          line.HTMLElement.classList.remove("Active");
        }
        if (line.DotLine && !line.HTMLElement.classList.contains("pre-hidden")) {
          line.HTMLElement.classList.add("pre-hidden");
        }
        /* const words = line.Syllables.Lead;
              for (const word of words) {
                  if (word.AnimatorStore && !word.Dot) {
                       word.AnimatorStore.Scale.SetGoal(ScaleSpline.at(0));
                       word.AnimatorStore.YOffset.SetGoal(YOffsetSpline.at(0));
                       word.AnimatorStore.Glow.SetGoal(GlowSpline.at(0));
                        const currentScale = word.AnimatorStore.Scale.Step(deltaTime);
                        const currentYOffset = word.AnimatorStore.YOffset.Step(deltaTime);
                        const currentGlow = word.AnimatorStore.Glow.Step(deltaTime);
                        word.HTMLElement.style.transform = `translateY(calc(var(--DefaultLyricsSize) * ${currentYOffset}))`;
                        word.HTMLElement.style.scale = `${currentScale}`;
                        if (!word.LetterGroup) {
                          word.HTMLElement.style.setProperty("--gradient-position", `-20%`);
                          word.HTMLElement.style.setProperty("--text-shadow-blur-radius", `${4 + (2 * currentGlow * 1)}px`);
                          word.HTMLElement.style.setProperty("--text-shadow-opacity", `${Math.min(currentGlow * 35, 100)}%`);
                        }
                  } else if (word.AnimatorStore && word.Dot && !word.LetterGroup) { // Handle dot reset
                      word.AnimatorStore.Scale.SetGoal(DotScaleSpline.at(0));
                      word.AnimatorStore.YOffset.SetGoal(DotYOffsetSpline.at(0));
                      word.AnimatorStore.Glow.SetGoal(DotGlowSpline.at(0));
                      word.AnimatorStore.Opacity.SetGoal(DotOpacitySpline.at(0));

                      const currentScale = word.AnimatorStore.Scale.Step(deltaTime);
                      const currentYOffset = word.AnimatorStore.YOffset.Step(deltaTime);
                      const currentGlow = word.AnimatorStore.Glow.Step(deltaTime);
                      const currentOpacity = word.AnimatorStore.Opacity.Step(deltaTime);

                      word.HTMLElement.style.transform = `translateY(calc(var(--DefaultLyricsSize) * ${currentYOffset}))`;
                      word.HTMLElement.style.scale = `${currentScale}`;
                      word.HTMLElement.style.opacity = `${currentOpacity}`;
                      word.HTMLElement.style.setProperty("--text-shadow-blur-radius", `${4 + (6 * currentGlow)}px`);
                      word.HTMLElement.style.setProperty("--text-shadow-opacity", `${currentGlow * 90}%`);
                  } else if (word.LetterGroup) {
                     for (let k = 0; k < word.Letters.length; k++) {
                      const letter = word.Letters[k];

                      if (!letter.AnimatorStore) {
                        letter.AnimatorStore = createLetterSprings();
                        letter.AnimatorStore.Scale.SetGoal(ScaleSpline.at(0), true);
                        letter.AnimatorStore.YOffset.SetGoal(YOffsetSpline.at(0), true);
                        letter.AnimatorStore.Glow.SetGoal(GlowSpline.at(0), true);
                      }

                      letter.AnimatorStore.Scale.SetGoal(ScaleSpline.at(0));
                      letter.AnimatorStore.YOffset.SetGoal(YOffsetSpline.at(0));
                      letter.AnimatorStore.Glow.SetGoal(GlowSpline.at(0));

                      const currentScale = letter.AnimatorStore.Scale.Step(deltaTime);
                      const currentYOffset = letter.AnimatorStore.YOffset.Step(deltaTime);
                      const currentGlow = letter.AnimatorStore.Glow.Step(deltaTime);

                      letter.HTMLElement.style.setProperty("--gradient-position", `-20%`);
                      letter.HTMLElement.style.transform = `translateY(calc(var(--DefaultLyricsSize) * ${currentYOffset * 2}))`;
                      letter.HTMLElement.style.scale = `${currentScale}`;
                      letter.HTMLElement.style.setProperty("--text-shadow-blur-radius", `${4 + (8 * currentGlow)}px`);
                      letter.HTMLElement.style.setProperty("--text-shadow-opacity", `${currentGlow * LetterGlowMultiplier_Opacity}%`);
                    }
                  }
              } */
      } else if (lineState === "Sung") {
        setClass(line.HTMLElement, "Sung", true);
        setClass(line.HTMLElement, "Active", false);
        setClass(line.HTMLElement, "NotSung", false);
        if (line.DotLine && line.HTMLElement.classList.contains("pre-hidden")) {
          line.HTMLElement.classList.remove("pre-hidden");
        }

        /* // Apply FeelSung class to lines that are at a distance of 2 or more from the active line
              // Only for non-dot lines (regular lyrics lines)
              if (activeLineIndex !== -1) {
                  // Calculate distance from active line
                  const distance = activeLineIndex - index;

                  // If this is a Sung line that comes before the active line
                  // and is not the line directly before the active line
                  if (distance >= 2) {
                      line.HTMLElement.classList.add("FeelSung");
                  } else {
                      line.HTMLElement.classList.remove("FeelSung");
                  }
              } else {
                  line.HTMLElement.classList.remove("FeelSung");
              } */

        if (arr.length === index + 1) {
          /* if (Credits && !Credits.classList.contains("Active")) {
            Credits.classList.add("Active");
          } */
        }

        const checkNextLine = () => {
          const words = line.Syllables?.Lead;
          if (!words) return;
          for (let i = 0; i < words.length; i++) {
            const word = words[i];
            if (word.AnimatorStore && !word.Dot) {
              word.AnimatorStore.Scale.SetGoal(ScaleSpline.at(1));
              word.AnimatorStore.YOffset.SetGoal(YOffsetSpline.at(1));
              word.AnimatorStore.Glow.SetGoal(GlowSpline.at(1));
              const currentScale = word.AnimatorStore.Scale.Step(deltaTime);
              const currentYOffset = word.AnimatorStore.YOffset.Step(deltaTime);
              const currentGlow = word.AnimatorStore.Glow.Step(deltaTime);
              //if (!$simpleLyricsMode.get()) {
              // Use translate3d to ensure GPU-accelerated transforms
              setStyleIfChanged(
                word.HTMLElement,
                "transform",
                `translate3d(0, calc(var(--DefaultLyricsSize) * ${currentYOffset}), 0)`,
                0.0001,
                currentYOffset
              );
              setStyleIfChanged(word.HTMLElement, "scale", `${currentScale}`, 0.001);
              //}
              if (!word.LetterGroup) {
                if ($simpleLyricsMode.get()) {
                  word.HTMLElement.style.animation = "none";
                  word.HTMLElement.style.setProperty("--SLM_GradientPosition", "100%");
                } else {
                  setStyleIfChanged(word.HTMLElement, "--gradient-position", "100%");
                }
                setStyleIfChanged(
                  word.HTMLElement,
                  "--text-shadow-blur-radius",
                  `${4 + 2 * currentGlow * 1}px`,
                  0.5
                );
                setStyleIfChanged(
                  word.HTMLElement,
                  "--text-shadow-opacity",
                  `${Math.min(currentGlow * 35, 100)}%`,
                  1
                );
              }
            } else if (word.AnimatorStore && word.Dot && !word.LetterGroup) {
              // Handle dot sung state

              // Again - undone
              /* {
                        const dotGroup = {
                          HTMLElement: word.HTMLElement.parentElement,
                          StartTime: words[0].StartTime,
                          EndTime: words[words.length - 1].EndTime,
                          TotalTime: words[words.length - 1].EndTime - words[0].StartTime,
                        }
                        if (!dotGroup.HTMLElement) return;

                        const dotGroupState = getElementState(ProcessedPosition, words[0].StartTime, words[words.length - 1].EndTime);
                        const percentage = getProgressPercentage(ProcessedPosition, words[0].StartTime, words[words.length - 1].EndTime);

                        if (!line.AnimatorStore) {
                          if (!(line as any).MainScaleRange) {
                            (line as any).MainScaleRange = DotGroupAnimations.ScaleRange.map(
                              (point) => {
                                return {
                                  Time: point.Time,
                                  Value: point.Value
                                }
                              }
                            );

                            (line as any).MainScaleRange[2].Time += dotGroup.TotalTime;
                            (line as any).MainScaleRange[3].Time = dotGroup.TotalTime;

                            {
                              const startPoint = (line as any).MainScaleRange[1]
                              const endPoint = (line as any).MainScaleRange[2]
                          
                              const deltaTime = (endPoint.Time - startPoint.Time)

                              const PulseInterval = 2.25;
                              const DownPulse = 0.95;
                              const UpPulse = 1.05;
                          
                              for (let iteration = Math.floor(deltaTime / PulseInterval); iteration > 0; iteration -= 1) {
                                const time = (startPoint.Time + (iteration * PulseInterval))
                                const value = ((iteration % 2 === 0) ? UpPulse : DownPulse) as any;
                          
                                (line as any).MainScaleRange.splice(
                                  2, 0,
                                  {
                                    Time: time,
                                    Value: value
                                  }
                                )
                              }
                            }

                            for (const range of (line as any).MainScaleRange) {
                              range.Time /= dotGroup.TotalTime
                            }

                            (line as any).MainScaleSpline = new CurveInterpolator(
                              (line as any).MainScaleRange.map((metadata: any) => [metadata.Time, metadata.Value])
                            )
                          }

                          if (!(line as any).MainOpacityRange) {
                            (line as any).MainOpacityRange = DotGroupAnimations.OpacityRange.map(
                              (point) => {
                                return {
                                  Time: point.Time,
                                  Value: point.Value
                                }
                              }
                            );

                            (line as any).MainOpacityRange[2].Time += dotGroup.TotalTime;
                            (line as any).MainOpacityRange[3].Time = dotGroup.TotalTime;

                            for (const range of (line as any).MainOpacityRange) {
                              range.Time /= dotGroup.TotalTime
                            }

                            (line as any).MainOpacitySpline = new CurveInterpolator(
                              (line as any).MainOpacityRange.map((metadata: any) => [metadata.Time, metadata.Value])
                            )
                          }

                          (line.AnimatorStore as any) = createDotGroupSprings();
                          if (!line.AnimatorStore) return;
                          (line.AnimatorStore as any).Scale.SetGoal(0, true);
                          (line.AnimatorStore as any).YOffset.SetGoal(0, true);
                          (line.AnimatorStore as any).Opacity.SetGoal(0, true);
                        }
                        const relativeTime = ((ProcessedPosition * 1000) - dotGroup.StartTime)
		                    const timeScale = Clamp((relativeTime / dotGroup.TotalTime), 0, 1)

                        let yOffset: number;
                        if (dotGroupState === 'Sung') {
                          yOffset = DotGroupYOffsetSpline.getPointAt(1)[1]
                        } else {
                          yOffset = DotGroupYOffsetSpline.getPointAt(timeScale)[1]
                        }

                        // Find our scale/opacity points
                        const scaleIntersections = ((line as any).MainScaleSpline.getIntersects(timeScale) as number[][])
                        const opacityIntersections = ((line as any).MainOpacitySpline.getIntersects(timeScale) as number[][])
                        const scale = (
                          (scaleIntersections.length === 0) ? 1
                          : scaleIntersections[scaleIntersections.length - 1][1]
                        )
                        const opacity = (
                          (opacityIntersections.length === 0) ? 1
                          : opacityIntersections[opacityIntersections.length - 1][1]
                        ) as any;

                        (line.AnimatorStore as any).Scale.SetGoal(scale);
                        (line.AnimatorStore as any).YOffset.SetGoal(yOffset);
                        (line.AnimatorStore as any).Opacity.SetGoal(opacity);

                        const currentScale = (line.AnimatorStore as any).Scale.Step(deltaTime);
                        const currentYOffset = (line.AnimatorStore as any).YOffset.Step(deltaTime);
                        const currentOpacity = (line.AnimatorStore as any).Opacity.Step(deltaTime);

                        dotGroup.HTMLElement.style.transform = `translateY(calc(var(--DefaultLyricsSize) * ${currentYOffset}))`;
                        dotGroup.HTMLElement.style.scale = `${currentScale}`;
                        dotGroup.HTMLElement.style.opacity = easeSinOut(currentOpacity).toString();
                      } */

              word.AnimatorStore.Scale.SetGoal(DotScaleSpline.at(1));
              word.AnimatorStore.YOffset.SetGoal(DotYOffsetSpline.at(1));
              word.AnimatorStore.Glow.SetGoal(DotGlowSpline.at(1));
              word.AnimatorStore.Opacity.SetGoal(DotOpacitySpline.at(1));

              const currentScale = word.AnimatorStore.Scale.Step(deltaTime);
              const currentYOffset = word.AnimatorStore.YOffset.Step(deltaTime);
              const currentGlow = word.AnimatorStore.Glow.Step(deltaTime);
              const currentOpacity = word.AnimatorStore.Opacity.Step(deltaTime);

              setStyleIfChanged(
                word.HTMLElement,
                "transform",
                `translate3d(0, calc(var(--DefaultLyricsSize) * ${currentYOffset ?? 0}), 0)`,
                0.0001,
                currentYOffset ?? 0
              );
              setStyleIfChanged(word.HTMLElement, "scale", `${currentScale}`, 0.001);
              setStyleIfChanged(word.HTMLElement, "opacity", `${currentOpacity}`, 0.001);
              setStyleIfChanged(
                word.HTMLElement,
                "--text-shadow-blur-radius",
                `${4 + 6 * currentGlow}px`,
                0.5
              );
              setStyleIfChanged(
                word.HTMLElement,
                "--text-shadow-opacity",
                `${currentGlow * 90}%`,
                1
              );
            }
            if (word.LetterGroup && word.Letters) {
              for (let k = 0; k < word.Letters.length; k++) {
                const letter = word.Letters[k];

                if (!letter.AnimatorStore) {
                  letter.AnimatorStore = createLetterSprings();
                  letter.AnimatorStore.Scale.SetGoal(LetterScaleSpline.at(0), true);
                  letter.AnimatorStore.YOffset.SetGoal(LetterYOffsetSpline.at(0), true);
                  letter.AnimatorStore.Glow.SetGoal(GlowSpline.at(0), true);
                }

                letter.AnimatorStore.Scale.SetGoal(LetterScaleSpline.at(1));
                letter.AnimatorStore.YOffset.SetGoal(LetterYOffsetSpline.at(1));
                letter.AnimatorStore.Glow.SetGoal(GlowSpline.at(1));

                const currentScale = letter.AnimatorStore.Scale.Step(deltaTime);
                const currentYOffset = letter.AnimatorStore.YOffset.Step(deltaTime);
                const currentGlow = letter.AnimatorStore.Glow.Step(deltaTime);

                if ($simpleLyricsMode.get()) {
                  letter.HTMLElement.style.animation = "none";
                  letter.HTMLElement.style.setProperty("--SLM_GradientPosition", "100%");
                } else {
                  setStyleIfChanged(letter.HTMLElement, "--gradient-position", `100%`);
                }
                setStyleIfChanged(
                  letter.HTMLElement,
                  "transform",
                  `translate3d(0, calc(var(--DefaultLyricsSize) * ${currentYOffset * 2}), 0)`,
                  0.0001,
                  currentYOffset * 2
                );
                setStyleIfChanged(letter.HTMLElement, "scale", `${currentScale}`, 0.001);
                setStyleIfChanged(
                  letter.HTMLElement,
                  "--text-shadow-blur-radius",
                  `${4 + 12 * currentGlow}px`,
                  0.5
                );
                setStyleIfChanged(
                  letter.HTMLElement,
                  "--text-shadow-opacity",
                  `${currentGlow * LetterGlowMultiplier_Opacity}%`,
                  1
                );
              }
            }
          }
        };

        {
          const NextLine = arr[index + 1];
          if (NextLine) {
            const nextLineStatus = getElementState(
              ProcessedPosition,
              NextLine.StartTime,
              NextLine.EndTime
            );
            if (nextLineStatus === "NotSung" || nextLineStatus === "Active") {
              checkNextLine();
            }
          } else if (!NextLine) {
            checkNextLine();
          }
        }
      }
    }
  } else if (CurrentLyricsType === "Line") {
    const arr = LyricsObject.Types.Line.Lines;

    for (let index = 0; index < arr.length; index++) {
      const line = arr[index];
      if (!line.HTMLElement.isConnected) continue;
      const lineState = getElementState(ProcessedPosition, line.StartTime, line.EndTime);
      mountedLine ??= line.HTMLElement;
      if (lineState !== "Sung") anyLineUnsung = true;

      if (lineState === "Active") {
        if (Blurring_LastLine !== index) {
          applyBlur(arr, index, BlurMultiplier);
          //applyScale(arr, index);
          Blurring_LastLine = index;
        }

        if (!line.HTMLElement.classList.contains("Active")) {
          line.HTMLElement.classList.add("Active");
        }

        if (line.HTMLElement.classList.contains("NotSung")) {
          line.HTMLElement.classList.remove("NotSung");
        }

        if (line.HTMLElement.classList.contains("Sung")) {
          line.HTMLElement.classList.remove("Sung");
        }

        if (line.DotLine) {
          if (ProcessedPosition > line.EndTime - preHiddenDotLineMs) {
            if (!line.HTMLElement.classList.contains("pre-hidden")) {
              line.HTMLElement.classList.add("pre-hidden");
            }
          } else {
            if (line.HTMLElement.classList.contains("pre-hidden")) {
              line.HTMLElement.classList.remove("pre-hidden");
            }
          }
        }

        const percentage = getProgressPercentage(ProcessedPosition, line.StartTime, line.EndTime);

        if (line.DotLine && line.Syllables?.Lead) {
          const dotArray = line.Syllables.Lead; // Assuming Syllables.Lead holds the dots for DotLine
          for (let i = 0; i < dotArray.length; i++) {
            const dot = dotArray[i];
            const dotState = getElementState(ProcessedPosition, dot.StartTime, dot.EndTime);
            const dotPercentage = getProgressPercentage(
              ProcessedPosition,
              dot.StartTime,
              dot.EndTime
            );

            // Refactored Dot Animation using Springs for Line Type
            if (!dot.AnimatorStore) {
              dot.AnimatorStore = createDotSprings();
              dot.AnimatorStore.Scale.SetGoal(DotScaleSpline.at(0), true);
              dot.AnimatorStore.YOffset.SetGoal(DotYOffsetSpline.at(0), true);
              dot.AnimatorStore.Glow.SetGoal(DotGlowSpline.at(0), true);
              dot.AnimatorStore.Opacity.SetGoal(DotOpacitySpline.at(0), true);
            }

            let targetScale        ;
            let targetYOffset        ;
            let targetGlow        ;
            let targetOpacity        ;

            if (dotState === "Active") {
              targetScale = DotScaleSpline.at(dotPercentage);
              targetYOffset = DotYOffsetSpline.at(dotPercentage);
              targetGlow = DotGlowSpline.at(dotPercentage);
              targetOpacity = DotOpacitySpline.at(dotPercentage);
            } else if (dotState === "NotSung") {
              targetScale = DotScaleSpline.at(0);
              targetYOffset = DotYOffsetSpline.at(0);
              targetGlow = DotGlowSpline.at(0);
              targetOpacity = DotOpacitySpline.at(0);
            } else {
              // Sung
              targetScale = DotScaleSpline.at(1);
              targetYOffset = DotYOffsetSpline.at(1);
              targetGlow = DotGlowSpline.at(1);
              targetOpacity = DotOpacitySpline.at(1);
            }

            dot.AnimatorStore.Scale.SetGoal(targetScale);
            dot.AnimatorStore.YOffset.SetGoal(targetYOffset);
            dot.AnimatorStore.Glow.SetGoal(targetGlow);
            dot.AnimatorStore.Opacity.SetGoal(targetOpacity);

            const currentScale = dot.AnimatorStore.Scale.Step(deltaTime);
            const currentYOffset = dot.AnimatorStore.YOffset.Step(deltaTime);
            const currentGlow = dot.AnimatorStore.Glow.Step(deltaTime);
            const currentOpacity = dot.AnimatorStore.Opacity.Step(deltaTime);

            // Use translate3d to ensure GPU-accelerated transforms
            setStyleIfChanged(
              dot.HTMLElement,
              "transform",
              `translate3d(0, calc(var(--DefaultLyricsSize) * ${currentYOffset ?? 0}), 0)`,
              0.0001,
              currentYOffset ?? 0
            ); // Use --DefaultLyricsSize?
            setStyleIfChanged(dot.HTMLElement, "scale", `${currentScale}`, 0.001);
            setStyleIfChanged(dot.HTMLElement, "opacity", `${currentOpacity}`, 0.001);
            setStyleIfChanged(
              dot.HTMLElement,
              "--text-shadow-blur-radius",
              `${4 + 6 * currentGlow}px`,
              0.5
            );
            setStyleIfChanged(
              dot.HTMLElement,
              "--text-shadow-opacity",
              `${currentGlow * 90}%`,
              1
            );
          }
        } else {
          // Existing Line animation (non-dot) -> Refactored to use Spring
          if (!line.AnimatorStore) {
            line.AnimatorStore = createLineSprings();
            line.AnimatorStore.Glow.SetGoal(LineGlowSpline.at(0), true);
          }

          let targetGlow        ;
          let targetGradientPos        ;

          if (lineState === "Active") {
            targetGlow = LineGlowSpline.at(percentage);
            targetGradientPos = percentage * 100; // Keep gradient separate from spring for now
          } else if (lineState === "NotSung") {
            targetGlow = LineGlowSpline.at(0);
            targetGradientPos = -20;
          } else {
            // Sung
            targetGlow = LineGlowSpline.at(1);
            targetGradientPos = 100;
          }

          line.AnimatorStore.Glow.SetGoal(targetGlow);
          const currentGlow = line.AnimatorStore.Glow.Step(deltaTime);

          // Apply styles using spring value for glow, keep direct calculation for gradient
          if (!$simpleLyricsMode.get()) {
            setStyleIfChanged(line.HTMLElement, "--gradient-position", `${targetGradientPos}%`);
            setStyleIfChanged(
              line.HTMLElement,
              "--text-shadow-blur-radius",
              `${4 + 8 * currentGlow}px`,
              0.5
            );
            setStyleIfChanged(
              line.HTMLElement,
              "--text-shadow-opacity",
              `${currentGlow * 50}%`,
              1
            );
          }
        }
        /* if (Credits?.classList.contains("Active")) {
          Credits.classList.remove("Active");
        } */
      } else if (lineState === "NotSung") {
        if (!line.HTMLElement.classList.contains("NotSung")) {
          line.HTMLElement.classList.add("NotSung");
        }
        setClass(line.HTMLElement, "Sung", false);
        if (line.HTMLElement.classList.contains("Active")) {
          line.HTMLElement.classList.remove("Active");
        }
        if (line.DotLine && !line.HTMLElement.classList.contains("pre-hidden")) {
          line.HTMLElement.classList.add("pre-hidden");
        }
      } else if (lineState === "Sung") {
        if (!line.HTMLElement.classList.contains("Sung")) {
          line.HTMLElement.classList.add("Sung");
        }
        setClass(line.HTMLElement, "Active", false);
        setClass(line.HTMLElement, "NotSung", false);
        if (line.DotLine && line.HTMLElement.classList.contains("pre-hidden")) {
          line.HTMLElement.classList.remove("pre-hidden");
        }

        if (arr.length === index + 1) {
          /* if (Credits && !Credits.classList.contains("Active")) {
            Credits.classList.add("Active");
          } */
        }
      }
    }
  }
  // Stands in for `.LyricsContent:not(:has(.line.Active)):not(:has(.line.NotSung))`
  // in Mixed.css: with line classes inside a :has(), every line change made
  // Blink re-check the page's ancestors, up to <html>.
  const lyricsContent = mountedLine?.closest             (".LyricsContent");
  if (lyricsContent) setClass(lyricsContent, "LinesAllSung", !anyLineUnsung);

  // Commit any queued style changes after completing the animation computations
  flushStyleBatch();
}

 
const Substractions = {
  StartTime: $simpleLyricsMode.get() ? -21 : 0,
  EndTime: $simpleLyricsMode.get() ? -40 : 250,
};

                      
                           
                    
                  
                    
                    
                     
 

function Emphasize(
  letters               ,
  applyTo             ,
  lead     ,
  isBgWord          = false
) {
  const StartTime = ConvertTime(lead.StartTime) - Substractions.StartTime;
  const EndTime = ConvertTime(lead.EndTime) - Substractions.EndTime;
  const totalDuration = EndTime - StartTime;
  const letterDuration = totalDuration / letters.length; // Duration per letter
  const word = applyTo;
  const Letters               = [];

  letters.forEach((letter, index) => {
    const letterElem = document.createElement("span");
    letterElem.textContent = letter;
    letterElem.classList.add("letter");
    letterElem.classList.add("Emphasis");
    // Whitespace inside an inline-block collapses to a 0px box, which glues
    // multi-word syllables ("Watch this") together. Tag it so CSS can size it.
    if (letter.trim().length === 0) {
      letterElem.classList.add("SpaceLetter");
    }
    const isLastLetter = index === letters.length - 1;
    // Calculate start and end time for each letter
    const letterStartTime = StartTime + index * letterDuration;
    const letterEndTime = letterStartTime + letterDuration;

    //const contentDuration = letterDuration > 150 ? letterDuration : 150;
    //letterElem.style.setProperty("--content-duration", `${contentDuration}ms`);

    if (isLastLetter) {
      letterElem.classList.add("LastLetterInWord");
    }

    if (ArabicPersianRegex.test(lead.Text)) {
      word.setAttribute("font", "Vazirmatn");
    }

    const mcont = isBgWord
      ? {
          BGLetter: true,
        }
      : {};

    Letters.push({
      HTMLElement: letterElem,
      StartTime: letterStartTime,
      EndTime: letterEndTime,
      TotalTime: letterDuration,
      Emphasis: true,
      ...mcont,
    });

    if (!$simpleLyricsMode.get()) {
      letterElem.style.setProperty("--gradient-position", `-20%`);
    }
    letterElem.style.setProperty("--text-shadow-opacity", `0%`);
    letterElem.style.setProperty("--text-shadow-blur-radius", `4px`);
    letterElem.style.scale = IdleEmphasisLyricsScale.toString();
    letterElem.style.transform = `translateY(calc(var(--DefaultLyricsSize) * 0.02))`;

    word.appendChild(letterElem);
  });

  word.classList.add("letterGroup");

  const mcont = isBgWord
    ? {
        BGWord: true,
      }
    : {};

  // Make sure CurrentLineLyricsObject is valid and Syllables.Lead exists
  if (
    CurrentLineLyricsObject >= 0 &&
    LyricsObject.Types.Syllable.Lines?.[CurrentLineLyricsObject].Syllables
  ) {
    LyricsObject.Types.Syllable.Lines[CurrentLineLyricsObject].Syllables.Lead.push({
      HTMLElement: word,
      StartTime: StartTime,
      EndTime: EndTime,
      TotalTime: totalDuration,
      LetterGroup: true,
      Letters,
      ...mcont,
    });
  } else {
    console.warn(
      "Cannot add letter group: CurrentLineLyricsObject is invalid or Syllables.Lead doesn't exist"
    );
  }

  // No need to reset Letters as it's a local constant
}

 return Object.freeze({Animate,findActiveElement,registry:LyricsObject,stores:{$currentLyricsType,$simpleLyricsMode,$simpleLyricsModeRenderingType},onMounted:()=>onMounted(),setCurrent:i=>{CurrentLineLyricsObject=i},Emphasize,reset:()=>{setBlurringLastLine(null);lastFrameTime=performance.now()},destroy:()=>{Object.values(LyricsObject.Types).forEach(type=>type.Lines.length=0);_styleQueue.clear();$simpleLyricsMode.clear();$currentLyricsType.clear();$simpleLyricsModeRenderingType.clear();onMounted=()=>{}}});
}});
})(window);
