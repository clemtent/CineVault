/* Local, curated FR/EN lyric accents. Visuals never infer or rewrite word clocks.
   No independent animation loop: CvAnimatedLyrics supplies the audio-clock ticks. */
(function (global) {
  'use strict';
  const MAX_ACTIVE = 8, MAX_CANDIDATES = 2048, ATTACK = .14, RELEASE = .32;
  let flameSerial = 0;
  const clamp = (value, low, high) => Math.max(low, Math.min(high, value));
  const finite = value => typeof value === 'number' && Number.isFinite(value);
  const fold = text => String(text).normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().replace(/œ/g, 'oe').replace(/æ/g, 'ae');
  // Palette lives in one place and is injected into each owner document's layer.
  // These local semantic tokens remain independent of the album's dominant hue.
  const definitions = [
    ['fire','Feu','#ff974a','#ffd46b','fire fires flame flames burn burns burned burnt burning blaze blazing bonfire ember embers ignite ignites feu feux flamme flammes brule brules brulent bruler brulee brulees brulons brulez brulait brulaient brulant brulante incendie incendies enflamme enflammee brasier braise braises'],
    ['smoke','Fumée','#a8b1c8','#e0e8f4','smoke smokes smoked smoking smoky smokey fume fumes fumee fumees fumer fument fumant fumante vapeur vapeurs'],
    ['water','Eau','#46cffe','#a7edff','water waters watery ocean oceans sea seas mer mers eau eaux wave waves vague vagues river rivers riviere rivieres fleuve fleuves','#2678a7'],
    ['lightning','Éclairs','#b2a5ff','#fff6be','lightning thunder thunderbolt thunderbolts thunderstorm thunderstruck eclair eclairs foudre tonnerre'],
    ['light','Lumière','#ffe6a4','#fff8dc','light lights lighting lighted lit shine shines shining shone bright brighter brightest brightness glow glows glowing sunlight daylight lumiere lumieres lumineux lumineuse lumineuses eclairer eclaire eclairent eclairee illumine illuminer illuminee','#d1b774'],
    ['ice','Glace','#9bdcf2','#dcfaff','ice icy frost frosty frozen freeze freezes freezing glace glaces glacee glacees glacon glacons gel gele gelee gelees givre givre'],
    ['snow','Neige','#e7f7ff','#ffffff','snow snows snowing snowy snowflake snowflakes neige neiges neiger neigeait neigeux neigeuse enneige enneigee'],
    ['rain','Pluie','#72bffa','#b4e1ff','rain rains raining rainy raindrop raindrops pluie pluies pleut pleuvait pleuvoir pleuvent'],
    ['wind','Vent','#8adbcb','#dcf8ed','wind winds windy breeze breezes vent vents vente venteux venteuse brise brises souffle souffles souffler soufflant'],
    ['stars','Étoiles','#c5b5ff','#ffebb0','star stars starlight constellation constellations galaxy galaxies galaxie etoile etoiles etoilees etoilee'],
    ['love','Amour','#f888b7','#ffd0e5','love loves loved loving lovin luv luvin lover lovers beloved adore adores adored adoring amour amours amoureux amoureuse amoureuses coeur coeurs heart hearts cheri cherie cheris cheries amor amores corazon corazones te amo quiero ti teamo tequiero aime aimes aimons aimez aiment adore adores adorons adorent adorer affection tendresse'],
    ['gold','Or','#d7a53d','#fff0ac','gold golden gilded gilding dore doree dores dorees dorer dorure dorures or','#6b4519'],
    ['diamond','Diamant','#b6e2f5','#f5fcff','diamond diamonds diamant diamants diamante diamantee diamantes diamantees','#4c6f94'],
    ['explosion','Explosion','#ff925a','#ffe6a5','explode explodes exploded exploding explosion explosions explosive explosives exploser explose exploses explosent explosee explosees explosif explosifs explosive explosives eclater eclate eclates eclatee eclatees eclatent detonation detonations detonates detonate detonated detonating detonateur detonateurs'],
    ['world','Monde','#68d9c6','#cbf3ff','world worlds worldwide monde mondes terre terres earth globe globes planet planets planete planetes univers universe'],
    ['color','Couleurs','#b8d9f7','#ecf6ff','red rouge rouges blue blues bleu bleue bleus bleues green greens vert verte verts vertes yellow yellows jaune jaunes pink pinks rose roses purple purples violet violette violets violettes pourpre pourpres orange oranges gray grey grays greys gris grise grises black blacks noir noire noirs noires white whites blanc blanche blancs blanches brown browns brun brune bruns brunes marron marrons silver argent argente argentee turquoise turquoises teal cyan magenta beige beiges bronze crimson scarlet ecarlate ecarlates indigo','#324c68'],
    ['sweat','Sueur','#abd3df','#f1fbff','sweat sweats sweating sweaty perspire perspires perspiring perspiration sueur sueurs transpire transpires transpirent transpirer transpirant transpirante transpirants transpirantes transpiration','#537987'],
    ['square','Carré','#b8d9ef','#eff9ff','square squares carre carree carres carrees'],
    ['cash','Argent','#8bc793','#e3f5c6','cash money monies moula moolah argent fric thune thunes pognon oseille ble dough dollars dollar euros euro','#335e46'],
    ['organic','Matière organique','#966c43','#d3ab79','merde merdes caca cacas shit poop poops crap','#4c3523'],
    ['dawn','Aube','#ffbd86','#fff1c9','morning mornings matin matins matinee matinees dawn daybreak sunrise sunrises sunrising aube aubes aurore aurores','#b87979'],
    ['sunset','Couchant','#efa16f','#ffe1ac','sunset sunsets sundown dusk twilight crepuscule crepuscules couchant couchante couchants couchantes','#a3617e'],
    ['night','Nuit','#a0b7e6','#e7f1ff','night nights nighttime nightfall midnight nuit nuits minuit nocturne nocturnes moon moons moonlight lune lunes lunaire lunaires lunar','#526b9b'],
    ['blood','Sang','#b94355','#f0a7a4','blood bloody bleed bleeds bleeding bled bloodstream sang sanguin sanguine saigne saignes saignent saigner saignement saignements sanglant sanglante sanglants sanglantes ensanglante ensanglantee','#6c2c3c'],
    ['impact','Impact','#c7d5e3','#f4f9ff','kill kills killed killing tuer tue tues tuent tuee tuees tuait tuaient tueur tueuse tueurs tueuses','#63798d'],
    ['hell','Enfer','#c16b48','#f8c28c','hell hellish inferno infernal enfer enfers infernaux infernale infernales','#572d32'],
    ['heaven','Paradis','#e6e6ef','#fff6dc','heaven heavens heavenly paradise paradis paradisiaque paradisiaques celeste celestes','#a9c5df'],
    ['bubble','Bulles','#bfe5f2','#fbf4ff','bubble bubbles bubbling bubbly bulle bulles buller bullant bullante effervescence effervescent effervescente petillant petillante petillants petillantes moussant moussante savon soap soapy suds foam foamy','#7596aa'],
    ['time','Temps','#c9d6e2','#f7fbff','time times timing clock clocks clockwork hour hours minute minutes seconds ticking tock temps horloge horloges heure heures seconde secondes instant instants chronometre chronometres chronometer chronometers sablier sabliers pendule pendules','#74899c'],
    ['instrument','Instruments','#7de7e1','#f3f5f7','piano pianos pianoforte pianofortes guitar guitars guitare guitares violin violins violon violons drum drums drummer drummers drumming drumkit drumkits drumset drumsets batterie batteries','#34414b']
  ];
  // Per-word pigments share the curated palette registry: no lyric text is used
  // as CSS, and darker inks keep a light edge so they remain readable at night.
  const pigments = [
    ['red rouge rouges crimson scarlet ecarlate ecarlates',['#f65e69','#ffd5d5','#872b44']],
    ['blue blues bleu bleue bleus bleues',['#68b5ff','#d6edff','#305a9c']],
    ['green greens vert verte verts vertes',['#6cdda2','#d6ffe4','#286a54']],
    ['yellow yellows jaune jaunes',['#f6d35e','#fff7cc','#8b6a28']],
    ['pink pinks rose roses',['#f893c1','#ffe0f0','#a64f80']],
    ['purple purples violet violette violets violettes pourpre pourpres',['#b99aff','#eee0ff','#665095']],
    ['orange oranges',['#ffa45e','#ffe4c9','#9a5129']],
    ['gray grey grays greys gris grise grises',['#aeb8c7','#eef3f9','#586778']],
    ['black blacks noir noire noirs noires',['#526172','#c0cedd','#17212f']],
    ['white whites blanc blanche blancs blanches',['#f3f8ff','#ffffff','#a8c2d7']],
    ['brown browns brun brune bruns brunes marron marrons',['#bb956f','#f7dfbf','#624735']],
    ['silver argent argente argentee',['#b9cbdc','#f5fbff','#5d778e']],
    ['turquoise turquoises teal cyan',['#66dedb','#d2fffa','#327a82']],
    ['magenta',['#e885d9','#ffe0f9','#99478f']],
    ['beige beiges',['#dcc8a7','#fff4dd','#9d8767']],
    ['bronze',['#c69363','#ffe3bb','#735133']],
    ['indigo',['#9ca0f1','#e2e5ff','#4a4e94']]
  ], pigmentByWord = new Map(pigments.flatMap(([words,palette])=>words.split(' ').map(word=>[word,palette])));
  const clearWaterWords=new Set(['eau','eaux','water','waters','watery']),clearWaterPalette=['#91ddec','#e3fbff','#49869d'];
  const bubblePrism=['#a8ead7','#eab7dc'];
  const naturalDepth={fire:'#6f291b',smoke:'#303946',explosion:'#3c3030'};
  const instrumentPalettes={piano:['#7de7e1','#f3f5f7','#34414b'],guitar:['#e7c398','#f3f5f7','#34414b'],violin:['#d5a8ee','#f3f5f7','#34414b'],drums:['#9ecbff','#f3f5f7','#34414b']};
  const instrumentKinds=new Map([['piano','pianos','pianoforte','pianofortes'],['guitar','guitars','guitare','guitares'],['violin','violins','violon','violons'],['drum','drums','drummer','drummers','drumming','drumkit','drumkits','drumset','drumsets','batterie','batteries']].flatMap((words,index)=>words.map(word=>[word,['piano','guitar','violin','drums'][index]])));
  const instrumentStagePalette=['#10151c','#a4afb9','#34414b','#e7c398'];
  function instrumentPhase(item,time){return clamp((time-item.t)/(item.finish-item.t),0,1)*({piano:2.6,guitar:2.4,violin:3.2,drums:1.8}[item.variant]||2.6);}
  const categories = Object.freeze(definitions.map(([id,label]) => Object.freeze({id,label})));
  const dictionary = new Map();
  for (const [id,,,,words] of definitions) for (const word of words.split(' ')) if (!dictionary.has(word)) dictionary.set(word,id);
  function planetarySense(token, word, context, offset) {
    // Terre/earth also mean soil or ground. Decide for this occurrence only:
    // another planet mentioned elsewhere in a line must not turn "par terre"
    // into a globe, including when the renderer supplies one timed word.
    if (token === 'terres') return false;
    const before = fold(context.slice(Math.max(0, offset - 110), offset));
    const after = fold(context.slice(offset + word.length, offset + word.length + 90));
    if (token === 'terre') {
      const ground = /\b(?:par|a|sous)\s+(?:la\s+)?$/u.test(before)
        || /^\s+(?:est|etait)\s+(?:fertile|humide|mouillee|battue|seche|meuble|argileuse|boueuse|agricole|arable|cuite)\b/u.test(after)
        || /\b(?:poignee|motte|tas|poussiere|grain|grains|sac|pelletee|pot)\s+(?:de\s+)?$/u.test(before)
        || /\b(?:pieds?|genoux?|mains?|visage|corps|ventre)\b[^.!?;:\n]{0,45}\b(?:sur|contre|dans)\s+(?:la\s+)?$/u.test(before)
        || /\b(?:creuse\w*|ramass\w*|remu\w*|retourn\w*|cultiv\w*|labour\w*|mange\w*)\s+(?:(?:dans|de)\s+)?(?:la\s+)?$/u.test(before)
        || /^\s+(?:a\s+terre|ferme|fertile|humide|mouillee|battue|seche|meuble|argileuse|boueuse|agricole|arable|cuite|natale|promise|noire|rouge|sous\s+(?:mes|tes|ses|nos|vos|leurs|les)\s+(?:pieds|mains))\b/u.test(after);
      if (ground) return false;
      if (/\b(?:planete|globe|mother)\s+$/u.test(before)
        || /\b(?:autour\s+de|tour\s+de|orbite\s+(?:autour\s+)?de|sauver|proteger|preserver)\s+(?:la\s+)?$/u.test(before)
        || /\btoute\s+la\s+$/u.test(before)
        || /^\s+(?:tourne|tournait|orbite|gravite)\b/u.test(after)) return true;
    } else {
      const ground = /\b(?:down\s+to|in|into|under|beneath)\s+(?:the\s+)?$/u.test(before)
        || /\b(?:fall\w*|fell|fallen|drop\w*|dig\w*|dug|till\w*|plough\w*|plow\w*)\s+(?:(?:to|in|into)\s+)?(?:the\s+)?$/u.test(before)
        || /\b(?:handful|clod|pile|mound|bag|sack)\s+of\s+$/u.test(before)
        || /\b(?:feet|foot|knees|hands|face|body)\b[^.!?;:\n]{0,45}\b(?:on|in|against)\s+(?:the\s+)?$/u.test(before)
        || /\b(?:scorched|wet|damp|dry|loose|fertile|bare)\s+$/u.test(before)
        || /^\s+(?:(?:beneath|under)\s+(?:my|your|our|their|his|her|the)\s+(?:feet|foot|hands|knees)|and\s+(?:soil|dirt|mud)|(?:is\s+)?(?:fertile\s+|wet\s+|dry\s+)?(?:soil|dirt|mud))\b/u.test(after);
      if (ground) return false;
      if (/\b(?:planet|mother|around|orbiting|orbit|save|protect|preserve)\s+(?:the\s+)?$/u.test(before)
        || /^\s+(?:orbits?|rotates?|revolves?)\b/u.test(after)) return true;
    }
    // An explicit proper name remains useful, but lower-case ambiguous ground
    // gets no orbital paint when the line supplies no clear planetary cue.
    return word === 'Terre' || word === 'Earth' || word === 'TERRE' || word === 'EARTH';
  }
  function detect(text, context = text, contextOffset = 0) {
    if (typeof text !== 'string') return [];
    const found = [];
    for (const match of text.slice(0,5000).matchAll(/[\p{L}\p{M}]+/gu)) {
      const token=fold(match[0]);let category = dictionary.get(token);
      if(category==='cash'&&['oseille','ble','dough'].includes(token)&&/\b(?:garden|jardin|salade|soupe|soup|plante|plant|ble|wheat|champ|field|farine|bread|pain|pate|pizza|bake|baking)\b/u.test(fold(String(context)).replace(new RegExp('\\b'+token+'\\b','gu'),'')))category=null;
      if(category==='instrument'&&['batterie','batteries'].includes(token)){
        const a=contextOffset+match.index,b=a+match[0].length,split=/[.!?;:,\n]|\b(?:mais|but|puis|then|et|and)\b/u,before=fold(String(context).slice(Math.max(0,a-100),a)).split(split).pop(),after=fold(String(context).slice(b,b+90)).split(split)[0];
        const hardware=/\b(?:telephone|portable|smartphone|iphone|android|voiture|auto|moto|camion|vehicule|moteur|bagnole|ordinateur|laptop|phone|car|truck|vehicle|lithium|volts?|voltage|amperes?|ampere|recharge|recharger|rechargeable|rechargee|chargement|chargeur|charger|charge|chargee|chargees|charged|charging|dechargee|cuisine|ustensiles|casseroles?)\b/u.test(before+' '+after)||/^\s+(?:(?:est|etait)\s+)?(?:vide|pleine|faible|morte|a\s+plat|en\s+charge|dechargee)\b/u.test(after);
        if(hardware)continue;
      }
      if(token==='temps'){
        const a=contextOffset+match.index,b=a+match[0].length,before=fold(String(context).slice(Math.max(0,a-65),a)),after=fold(String(context).slice(b,b+55));
        const weather=/\b(?:beau|bon|mauvais|sale|vilain|gros|joli|superbe|pluvieux|orageux|nuageux|ensoleille|froid|chaud)\s+$/u.test(before)||/\bprevisions?\s+(?:du|de)\s+$/u.test(before)||/^\s+(?:(?:est|etait|sera|reste|devient)\s+)?(?:beau|bon|mauvais|pluvieux|orageux|nuageux|ensoleille|humide|froid|chaud|radieux)\b/u.test(after)||/^\s+(?:qu['’]il\s+fait|fait[-\s]+il|se\s+(?:gate|degrade|couvre|rafraichit|rechauffe)|de\s+(?:pluie|neige|brouillard|tempete|chien))\b/u.test(after);
        if(weather&&!/\bdu\s+bon\s+$/u.test(before))continue;
      }
      if (token==='sang') {
        const a=contextOffset+match.index,b=a+match[0].length,before=fold(String(context).slice(Math.max(0,a-85),a)),after=fold(String(context).slice(b,b+65));
        const singing=/\b(?:i|she|he|we|you|they|who|everyone|someone|somebody|nobody)\s+(?:(?:had|have|has|once|just|also|all|always|never|often|still|then)\s+){0,3}$/u.test(before)
          ||/\b(?:my|your|his|her|our|their|the)\s+(?:son|daughter|sister|brother|mother|father|child|children|choir|singer|band|crowd)\s+$/u.test(before)
          ||/^\s+(?:(?:a|the|this|that|our|your|my|his|her|their)\s+(?:song|chorus|verse|melody|lullaby|tune)|beautifully|loudly|softly|together|along|alone|sweetly|quietly)\b/u.test(after);
        const french=/\b(?:le|du|au|de|mon|ton|son|notre|votre|leur|leurs|ce|un|sans)\s+$/u.test(before)||/^\s*(?:-\s*froid\b|\s+(?:rouge|froid|chaud|coule|coulait|coulent|coagule|seche|humain|innocent)\b)/u.test(after);
        if(singing||!french)continue;
      }
      if (token === 'argent') {
        const a=contextOffset+match.index,b=a+match[0].length,before=fold(String(context).slice(Math.max(0,a-55),a)),after=fold(String(context).slice(b,b+35));
        const payment=/\b(?:payer|paye|payee|payes|payees|paiement)\s+en\s+$/u.test(before)||/^\s+(?:comptant|liquide|sonnant)\b/u.test(after);
        const metal=/\ben\s+$/u.test(before)||/\b(?:bague|collier|bracelet|chaine|bijou|bijoux|boucles?|anneau|medaille|lingot|cuillere|fourchette)\s+d['’]\s*$/u.test(before)||/^\s+(?:massif|pur|metal|sterling|fin)\b/u.test(after);
        category=!payment&&metal?'color':'cash';
      }
      if (category === 'love' && ['te','ti','amo','quiero'].includes(token)) {
        const a=contextOffset+match.index,b=a+match[0].length,before=fold(String(context).slice(Math.max(0,a-20),a)),after=fold(String(context).slice(b,b+20));
        // A pronoun or verb on its own is not a love cue. Word-synchronised
        // groups use the original phrase context, never fabricated timings.
        if (['te','ti'].includes(token) ? !/^\s+amo\b/u.test(after) && !(token==='te'&&/^\s+quiero\b/u.test(after)) : !/\b(?:te|ti)\s+$/u.test(before) || token==='quiero'&&!/\bte\s+$/u.test(before)) continue;
      }
      if (category==='love'&&['aime','aimes','aimons','aimez','aiment'].includes(token)) {
        const before=fold(String(context).slice(Math.max(0,contextOffset+match.index-35),contextOffset+match.index));
        if(!/\b[tms]['’]\s*$/u.test(before)&&!/\b(?:je\s+vous|nous\s+nous|vous\s+vous)\s+$/u.test(before))continue;
      }
      if (category === 'world' && ['terre','terres','earth'].includes(token)
        && !planetarySense(token, match[0], String(context), contextOffset + match.index)) continue;
      if (token==='or') {
        const a=contextOffset+match.index,b=a+match[0].length,before=fold(String(context).slice(Math.max(0,a-30),a)),after=fold(String(context).slice(b,b+30));
        // Bare FR/EN "or" is a conjunction. Require an explicit metal phrase.
        if (!/(?:\ben\s+|\bd['’]\s*|\bl['’]\s*)$/u.test(before) && !/^\s+(?:massif|pur|fin|jaune|blanc|rose|carats?|(?:18|24)\s*carats?)\b/u.test(after)) continue;
      }
      // Les scènes composées possèdent leur matériau : pas de flamme générique
      // sur « feu d'artifice », ni d'étoiles superposées à une galaxie.
      if(category&&global.CvLyricExpression?.ownsMaterial({text:match[0],context:String(context),contextOffset:contextOffset+match.index,t:0,end:1}))continue;
      if (category) found.push({category,text:match[0],start:match.index,end:match.index+match[0].length,...(category==='water'?{variant:clearWaterWords.has(token)?'clear':'marine'}:category==='instrument'?{variant:instrumentKinds.get(token)}:{})});
      if (found.length === 64) break;
    }
    return found;
  }
  function normalizeOptions(value) {
    const input = value && typeof value === 'object' ? value : {};
    return {enabled:value !== false && input.enabled !== false,categories:Object.fromEntries(categories.map(({id})=>[id,(input.categories || input)[id] !== false]))};
  }
  function mount(root, options = {}) {
    if (!root?.ownerDocument) throw new TypeError('An owner-document root is required');
    const doc = root.ownerDocument, win = doc.defaultView || global;
    if (!doc.getElementById('cv-lyric-word-effects-style')) {
      const style = doc.createElement('style');style.id='cv-lyric-word-effects-style';style.textContent=CSS;doc.head.appendChild(style);
    }
    const layer = doc.createElement('div');layer.className='cv-lwe-layer';layer.setAttribute('aria-hidden','true');layer.hidden=true;
    const front=doc.createElement('div');front.className='cv-lwe-layer cv-lwe-front-layer';front.style.setProperty('--cv-lwe-layer','2');front.setAttribute('aria-hidden','true');front.hidden=true;
    for (const [id,,primary,secondary,,depth] of definitions) for(const target of [layer,front]){target.style.setProperty('--cv-lwe-'+id,primary);target.style.setProperty('--cv-lwe-'+id+'-soft',secondary);if(depth)target.style.setProperty('--cv-lwe-'+id+'-depth',depth);}
    root.appendChild(layer);root.appendChild(front);
    let configured = options.semanticEffects, candidates = [], current = new Map(), materials = new Map(), destroyed = false, updates = 0, lastTime = null;
    const write=(node,name,value)=>{if(node.style.getPropertyValue(name)!==value)node.style.setProperty(name,value);};
    const particleCount = {fire:6,smoke:5,water:4,lightning:3,light:6,ice:4,snow:6,rain:6,wind:3,stars:5,love:5,gold:5,diamond:6,explosion:6,world:4,color:3,sweat:5,square:4,cash:5,organic:3,dawn:5,sunset:4,night:5,blood:4,impact:4,hell:6,heaven:4,bubble:4,time:3,instrument:0};
    function settings() {
      let value = configured;
      try {if (typeof value === 'function') value=value();} catch (_) {value=false;}
      const config = normalizeOptions(value);
      try {if (options.getAnimationsEnabled?.() === false) config.enabled=false;} catch (_) {config.enabled=false;}
      return config;
    }
    const invalidateRanges=()=>{for(const item of candidates)item.range=null;};
    function removeMaterial(key) {
      const marks=materials.get(key);if(!marks)return;
      for(const mark of marks) {
        const node=mark.node;
        if(mark.wrapper) {if(node.parentNode){while(node.firstChild)node.parentNode.insertBefore(node.firstChild,node);node.remove();}}
        else {
          if(!mark.hadClass)node.classList.remove('cv-lwe-material');
          if(mark.attribute==null)node.removeAttribute('data-cv-lwe-material');else node.setAttribute('data-cv-lwe-material',mark.attribute);
          if(mark.variant==null)node.removeAttribute('data-cv-lwe-variant');else node.setAttribute('data-cv-lwe-variant',mark.variant);
          for(const [name,value,priority] of mark.styles) {if(value)node.style.setProperty(name,value,priority);else node.style.removeProperty(name);}
        }
      }
      materials.delete(key);invalidateRanges();
    }
    function clear() {for(const key of [...materials.keys()])removeMaterial(key);for (const node of current.values()) node.remove();current.clear();if(!layer.hidden)layer.hidden=true;if(!front.hidden)front.hidden=true;}
    function setOptions(value) {
      configured=value;const config=settings();
      if (!config.enabled) {clear();return;}
      for (const [key,node] of current) if (!config.categories[node.dataset.effect]) {removeMaterial(key);node.remove();current.delete(key);}
      layer.hidden=front.hidden=!current.size;
    }
    function setTargets(targets) {
      clear();candidates=[];
      for (const target of Array.isArray(targets) ? targets : []) {
        if (!target?.element || !finite(target.t) || !finite(target.end) || target.end <= target.t) continue;
        for (const match of detect(target.text,target.context || target.text,target.contextOffset || 0)) {
          candidates.push({...match,element:target.element,t:target.t,finish:target.end,wordSync:!!target.wordSync,key:candidates.length,range:null});
          if (candidates.length >= MAX_CANDIDATES) return;
        }
      }
    }
    function rangeFor(item) {
      if (item.range) return item.range;
      const walker = doc.createTreeWalker(item.element,win.NodeFilter?.SHOW_TEXT || 4);
      let node,offset=0,start=null,end=null;
      while ((node=walker.nextNode())) {
        const finish=offset+node.textContent.length;
        if (!start && item.start < finish) start={node,offset:Math.max(0,item.start-offset)};
        if (item.end <= finish) {end={node,offset:Math.max(0,item.end-offset)};break;}
        offset=finish;
      }
      if (!start || !end) return null;
      const range=doc.createRange();range.setStart(start.node,start.offset);range.setEnd(end.node,end.offset);item.range=range;return range;
    }
    function applyMaterial(item) {
      if(materials.has(item.key) || !(['gold','diamond','color','love','light','cash','organic','dawn','sunset','night','blood','hell','heaven','water','bubble','time'].includes(item.category)||options.natural?.available()&&['fire','smoke','explosion'].includes(item.category)))return;
      const walker=doc.createTreeWalker(item.element,win.NodeFilter?.SHOW_TEXT || 4),pieces=[];
      let node,offset=0;
      while((node=walker.nextNode())) {
        const end=offset+node.textContent.length,a=Math.max(item.start,offset),b=Math.min(item.end,end);
        if(a<b)pieces.push({node,start:a-offset,end:b-offset});
        offset=end;if(offset>=item.end)break;
      }
      const definition=definitions.find(row=>row[0]===item.category),pigment=item.category==='color'&&pigmentByWord.get(fold(item.text)),palette=item.variant==='clear'?clearWaterPalette:pigment||[definition[2],definition[3],definition[5]||naturalDepth[item.category]||definition[2]],marks=[],props=['--cv-lwe-material-ink','--cv-lwe-material-soft','--cv-lwe-material-shift','--cv-lwe-material-depth','--cv-lwe-material-pulse','--cv-lwe-material-prism-a','--cv-lwe-material-prism-b'];
      for(const piece of pieces) {
        let element=piece.node.parentElement,wrapper=false;
        if(piece.start!==0 || piece.end!==piece.node.textContent.length || element.childNodes.length!==1) {
          if(piece.end<piece.node.length)piece.node.splitText(piece.end);
          const selected=piece.start?piece.node.splitText(piece.start):piece.node;
          element=doc.createElement('span');selected.parentNode.insertBefore(element,selected);element.appendChild(selected);wrapper=true;
        }
        marks.push({node:element,wrapper,ordinal:marks.length,hadClass:element.classList.contains('cv-lwe-material'),attribute:element.getAttribute('data-cv-lwe-material'),variant:element.getAttribute('data-cv-lwe-variant'),styles:props.map(name=>[name,element.style.getPropertyValue(name),element.style.getPropertyPriority(name)])});
        element.classList.add('cv-lwe-material');element.dataset.cvLweMaterial=item.category;element.style.setProperty(props[0],palette[0]);element.style.setProperty(props[1],palette[1]);element.style.setProperty(props[3],palette[2]);
        if(item.category==='water')element.dataset.cvLweVariant=item.variant;
        if(item.category==='bubble'){element.style.setProperty(props[5],bubblePrism[0]);element.style.setProperty(props[6],bubblePrism[1]);}
      }
      materials.set(item.key,marks);invalidateRanges();
    }
    function create(item) {
      const node=doc.createElement('span');node.className='cv-lwe-effect';node.dataset.effect=item.category;node.dataset.timing=item.wordSync?'word':'phrase';
      if(item.category==='water'||item.category==='instrument')node.dataset.variant=item.variant;
      node.style.setProperty('--cv-lwe-ink','var(--cv-lwe-'+item.category+')');node.style.setProperty('--cv-lwe-soft','var(--cv-lwe-'+item.category+'-soft)');
      const pigment=item.category==='color'&&pigmentByWord.get(fold(item.text));if(pigment){node.style.setProperty('--cv-lwe-ink',pigment[0]);node.style.setProperty('--cv-lwe-soft',pigment[1]);}
      if(item.variant==='clear'){node.style.setProperty('--cv-lwe-ink',clearWaterPalette[0]);node.style.setProperty('--cv-lwe-soft',clearWaterPalette[1]);node.style.setProperty('--cv-lwe-water-depth',clearWaterPalette[2]);}
      if(item.category==='bubble'){node.style.setProperty('--cv-lwe-prism-a',bubblePrism[0]);node.style.setProperty('--cv-lwe-prism-b',bubblePrism[1]);}
      if(item.category==='instrument'){node.style.setProperty('--cv-lwe-ink',instrumentPalettes[item.variant][0]);node.style.setProperty('--cv-lwe-soft',instrumentPalettes[item.variant][1]);}
      for (const name of ['halo','stroke']) {const part=doc.createElement('i');part.className='cv-lwe-'+name;node.appendChild(part);}
      if(item.category==='instrument'){
        const scene=node.querySelector('.cv-lwe-stroke');scene.classList.add('cv-lwe-instrument-scene');for(const [i,name] of ['bg','muted','line','bow'].entries())node.style.setProperty('--cv-lwe-stage-'+name,instrumentStagePalette[i]);
        const piece=(name,index=0)=>{const p=doc.createElement('i');p.className='cv-lwe-stage-'+name;p.style.setProperty('--cv-lwe-i',String(index));scene.appendChild(p);return p;};
        if(item.variant==='piano')for(let i=0;i<8;i++){const key=piece('key',i);key.dataset.black=String(![2,6,7].includes(i));}
        if(item.variant==='guitar'||item.variant==='violin'){piece('neck');for(let i=0;i<(item.variant==='guitar'?6:4);i++)piece('string',i);if(item.variant==='guitar')for(let i=0;i<5;i++)piece('fret',i);else piece('bow');}
        if(item.variant==='drums'){piece('shell');piece('drum');piece('stick',0);piece('stick',1);}
      }
      if (item.category==='night') {
        const svg=doc.createElementNS('http://www.w3.org/2000/svg','svg');svg.classList.add('cv-lwe-moon');svg.setAttribute('viewBox','0 0 24 24');const p=doc.createElementNS(svg.namespaceURI,'path');p.setAttribute('d','M21 12.79A9 9 0 0 1 11.21 3 9 9 0 1 0 21 12.79Z');svg.appendChild(p);node.querySelector('.cv-lwe-stroke').appendChild(svg);
      }
      if(item.category==='time'){
        const ns='http://www.w3.org/2000/svg',svg=doc.createElementNS(ns,'svg');svg.classList.add('cv-lwe-clock');svg.setAttribute('viewBox','0 0 64 64');
        const gear=doc.createElementNS(ns,'path'),points=[];for(let j=0;j<64;j++){const angle=j*Math.PI/32,r=j%4===1||j%4===2?31:27;points.push((32+Math.cos(angle)*r).toFixed(2)+','+(32+Math.sin(angle)*r).toFixed(2));}gear.setAttribute('d','M'+points.join('L')+'ZM54 32A22 22 0 1 0 10 32A22 22 0 1 0 54 32Z');gear.setAttribute('fill-rule','evenodd');gear.classList.add('cv-lwe-clock-gear');svg.appendChild(gear);
        const dial=doc.createElementNS(ns,'circle');dial.setAttribute('cx','32');dial.setAttribute('cy','32');dial.setAttribute('r','22');dial.classList.add('cv-lwe-clock-dial');svg.appendChild(dial);
        for(let j=0;j<12;j++){const angle=j*Math.PI/6,tick=doc.createElementNS(ns,'line'),inside=j%3===0?15.8:17.5;tick.setAttribute('x1',(32+Math.sin(angle)*inside).toFixed(2));tick.setAttribute('y1',(32-Math.cos(angle)*inside).toFixed(2));tick.setAttribute('x2',(32+Math.sin(angle)*20).toFixed(2));tick.setAttribute('y2',(32-Math.cos(angle)*20).toFixed(2));tick.classList.add('cv-lwe-clock-tick');svg.appendChild(tick);}
        for(const [kind,d] of [['hour','M32 32V21'],['minute','M32 32V16'],['second','M32 36V14']]){const p=doc.createElementNS(ns,'path');p.setAttribute('d',d);p.classList.add('cv-lwe-clock-hand','cv-lwe-clock-'+kind);svg.appendChild(p);}const pivot=doc.createElementNS(ns,'circle');pivot.setAttribute('cx','32');pivot.setAttribute('cy','32');pivot.setAttribute('r','1.9');pivot.classList.add('cv-lwe-clock-pivot');svg.appendChild(pivot);node.querySelector('.cv-lwe-stroke').appendChild(svg);
      }
      if (item.category==='lightning' || item.category==='water' || item.category==='world' || item.category==='square') {
        const svg=doc.createElementNS('http://www.w3.org/2000/svg','svg');svg.classList.add('cv-lwe-vector');svg.setAttribute('viewBox','0 0 100 50');svg.setAttribute('preserveAspectRatio','none');
        const paths=item.category==='lightning'
          ? ['M0 32 20 29 28 34 47 18 42 28 62 23 72 27 100 13','M47 18 49 6 56 10 62 0','M62 23 73 36 81 31 90 48','M20 29 12 17 5 19']
          : item.category==='square' ? ['M0 15V0H27','M73 0H100V15','M100 35V50H73','M27 50H0V35']
          : item.category==='water'&&item.variant==='clear'?['M12 27C12 19 88 19 88 27S12 35 12 27Z','M27 27C27 23 73 23 73 27S27 31 27 27Z']
          : item.category==='water' ? ['M0 23 Q12 15 25 23 T50 23 T75 23 T100 23V50H0Z','M0 30Q15 39 30 30T60 30T90 30T120 30V50H0Z','M0 23Q12 15 25 23T50 23T75 23T100 23']
          : ['M1 25C1 8 99 8 99 25S1 42 1 25Z','M23 3C48 -5 78 52 58 48S3 11 23 3Z','M3 12C24 -5 93 36 95 37','M17 39C42 55 80 4 84 10'];
        for (const [index,d] of paths.entries()) {const line=doc.createElementNS(svg.namespaceURI,'path');line.setAttribute('d',d);if(item.category==='square'){line.setAttribute('pathLength','1');line.style.setProperty('--cv-lwe-segment',String(index));}svg.appendChild(line);}
        node.querySelector('.cv-lwe-stroke').appendChild(svg);
      }
      for (let i=0;i<(item.variant==='clear'?3:particleCount[item.category]);i++) {
        const particle=doc.createElement('i');particle.className='cv-lwe-particle';
        if(item.variant==='clear'&&i===0)particle.classList.add('cv-lwe-clear-hero');
        if(item.category==='bubble'&&i===0)particle.classList.add('cv-lwe-bubble-hero');
        particle.style.setProperty('--cv-lwe-i',String(i));particle.style.setProperty('--cv-lwe-x',String(((i*37+13)%91)/100));particle.style.setProperty('--cv-lwe-size',String(.65+(i%3)*.22));node.appendChild(particle);
        if(item.category==='explosion'){const angle=(-155+i*61)*Math.PI/180;particle.style.setProperty('--cv-lwe-dx',Math.cos(angle).toFixed(4));particle.style.setProperty('--cv-lwe-dy',Math.sin(angle).toFixed(4));particle.style.setProperty('--cv-lwe-angle',(-155+i*61)+'deg');}
        if(item.category==='square'){particle.style.setProperty('--cv-lwe-corner-x',String(i%2));particle.style.setProperty('--cv-lwe-corner-y',String(i>>1));}
        if (item.category==='sweat'||item.category==='blood'||item.category==='water') {
          const ns='http://www.w3.org/2000/svg',svg=doc.createElementNS(ns,'svg');svg.classList.add('cv-lwe-liquid');svg.setAttribute('viewBox','0 0 28 32');
          const defs=doc.createElementNS(ns,'defs'),gradient=doc.createElementNS(ns,'radialGradient'),id='cv-lwe-liquid-'+(++flameSerial);gradient.id=id;gradient.setAttribute('cx','28%');gradient.setAttribute('cy','24%');gradient.setAttribute('r','85%');for(const [offset,color,opacity] of [['0%','var(--cv-lwe-soft)',item.category==='blood'?'.95':'.65'],['40%','var(--cv-lwe-ink)',item.category==='blood'?'.96':'.13'],['100%','var(--cv-lwe-'+item.category+'-depth)',item.category==='blood'?'1':'.55']]){const stop=doc.createElementNS(ns,'stop');stop.setAttribute('offset',offset);stop.style.stopColor=color;stop.setAttribute('stop-opacity',opacity);gradient.appendChild(stop);}defs.appendChild(gradient);svg.appendChild(defs);
          const body=doc.createElementNS(ns,'path');body.setAttribute('d','M14 1C13 8 4 12 4 21C4 32 24 33 25 22C26 14 18 8 14 1Z');body.setAttribute('fill','url(#'+id+')');body.classList.add('cv-lwe-liquid-body');svg.appendChild(body);const shine=doc.createElementNS(ns,'path');shine.setAttribute('d','M9 14C6 18 7 24 11 26');shine.classList.add('cv-lwe-liquid-shine');svg.appendChild(shine);particle.appendChild(svg);
        }
        if(item.category==='bubble'){
          const ns='http://www.w3.org/2000/svg',svg=doc.createElementNS(ns,'svg');svg.classList.add('cv-lwe-bubble-sphere');svg.setAttribute('viewBox','0 0 40 40');const defs=doc.createElementNS(ns,'defs'),volume=doc.createElementNS(ns,'radialGradient'),rim=doc.createElementNS(ns,'linearGradient'),id='cv-lwe-bubble-'+(++flameSerial);volume.id=id+'-volume';volume.setAttribute('cx','38%');volume.setAttribute('cy','32%');volume.setAttribute('r','68%');for(const [offset,color,opacity] of [['0%','var(--cv-lwe-soft)','.015'],['66%','var(--cv-lwe-ink)','.025'],['84%','var(--cv-lwe-prism-a)','.13'],['96%','var(--cv-lwe-prism-b)','.28'],['100%','var(--cv-lwe-soft)','.45']]){const stop=doc.createElementNS(ns,'stop');stop.setAttribute('offset',offset);stop.style.stopColor=color;stop.setAttribute('stop-opacity',opacity);volume.appendChild(stop);}rim.id=id+'-rim';rim.setAttribute('x1','0');rim.setAttribute('y1','0');rim.setAttribute('x2','1');rim.setAttribute('y2','1');for(const [offset,color] of [['0%','var(--cv-lwe-soft)'],['28%','var(--cv-lwe-prism-a)'],['57%','var(--cv-lwe-prism-b)'],['78%','var(--cv-lwe-ink)'],['100%','var(--cv-lwe-soft)']]){const stop=doc.createElementNS(ns,'stop');stop.setAttribute('offset',offset);stop.style.stopColor=color;rim.appendChild(stop);}defs.appendChild(volume);defs.appendChild(rim);svg.appendChild(defs);const body=doc.createElementNS(ns,'circle');body.setAttribute('cx','20');body.setAttribute('cy','20');body.setAttribute('r','17.5');body.setAttribute('fill','url(#'+id+'-volume)');body.setAttribute('stroke','url(#'+id+'-rim)');body.setAttribute('stroke-width','.85');svg.appendChild(body);for(const [j,d] of ['M7 16A13 13 0 0 1 16 7','M24 33A14 14 0 0 0 33 24'].entries()){const shine=doc.createElementNS(ns,'path');shine.setAttribute('d',d);shine.classList.add('cv-lwe-bubble-reflection');shine.style.opacity=j?'.32':'.8';svg.appendChild(shine);}particle.appendChild(svg);
        }
        if (item.category==='fire'||item.category==='hell') {
          const ns='http://www.w3.org/2000/svg',svg=doc.createElementNS(ns,'svg');svg.classList.add('cv-lwe-flame');svg.setAttribute('viewBox','0 0 36 48');svg.setAttribute('preserveAspectRatio','none');
          const defs=doc.createElementNS(ns,'defs'),gradient=doc.createElementNS(ns,'linearGradient'),id='cv-lwe-flame-'+(++flameSerial);gradient.id=id;gradient.setAttribute('x1','0');gradient.setAttribute('y1','0');gradient.setAttribute('x2','0');gradient.setAttribute('y2','1');
          for (const [offset,color] of [['0%','var(--cv-lwe-ink)'],['58%','var(--cv-lwe-ink)'],['100%','var(--cv-lwe-soft)']]) {const stop=doc.createElementNS(ns,'stop');stop.setAttribute('offset',offset);stop.style.stopColor=color;gradient.appendChild(stop);}
          defs.appendChild(gradient);svg.appendChild(defs);
          const outer=doc.createElementNS(ns,'path');outer.classList.add('cv-lwe-flame-outer');outer.setAttribute('d','M21 0C12 10 25 13 17 24C16 17 9 13 9 9C8 19 1 25 3 35C5 45 12 48 20 47C30 47 35 39 33 32C31 23 25 21 25 14C25 9 24 4 21 0Z');outer.setAttribute('fill','url(#'+id+')');svg.appendChild(outer);
          const inner=doc.createElementNS(ns,'path');inner.classList.add('cv-lwe-flame-inner');inner.setAttribute('d','M25 10C17 18 24 22 18 29C17 25 13 23 13 19C9 30 5 34 9 41C13 49 26 49 30 40C34 30 22 23 25 10Z');inner.style.fill='var(--cv-lwe-soft)';svg.appendChild(inner);
          const core=doc.createElementNS(ns,'path');core.classList.add('cv-lwe-flame-core');core.setAttribute('d','M19 27C16 33 12 34 13 40C14 45 18 47 22 45C27 43 27 39 24 36C21 33 19 31 19 27Z');core.style.fill='var(--cv-lwe-soft)';svg.appendChild(core);particle.appendChild(svg);
        } else if (item.category==='love') {
          const svg=doc.createElementNS('http://www.w3.org/2000/svg','svg');svg.classList.add('cv-lwe-heart');svg.setAttribute('viewBox','0 0 24 24');const shape=doc.createElementNS(svg.namespaceURI,'path');shape.setAttribute('d','M12 21C8 17 2 13 2 7.5C2 2 9 .5 12 6C15 .5 22 2 22 7.5C22 13 16 17 12 21Z');svg.appendChild(shape);particle.appendChild(svg);
        } else if(item.category==='cash') {
          const ns='http://www.w3.org/2000/svg',svg=doc.createElementNS(ns,'svg'),coin=i%3===0;svg.classList.add('cv-lwe-currency');svg.setAttribute('viewBox',coin?'0 0 26 26':'0 0 48 26');particle.dataset.currency=coin?'coin':'note';
          const paths=coin?['M13 1A12 12 0 1 1 12.99 1Z','M13 5A8 8 0 1 1 12.99 5Z','M13 8 17 13 13 18 9 13Z']:['M1 2 35 1 47 10 46 25 2 24Z','M6 7H31M6 20H41M6 10V17M41 14V20','M24 7A6 6 0 1 1 23.99 7Z','M35 1 36 11 47 10'];
          for(const [j,d] of paths.entries()){const p=doc.createElementNS(ns,'path');p.setAttribute('d',d);p.classList.add(j===0?'cv-lwe-currency-body':j===paths.length-1&&!coin?'cv-lwe-currency-fold':'cv-lwe-currency-detail');svg.appendChild(p);}particle.appendChild(svg);
        } else if(item.category==='organic') {
          const ns='http://www.w3.org/2000/svg',svg=doc.createElementNS(ns,'svg');svg.classList.add('cv-lwe-organic-shape');svg.setAttribute('viewBox','0 0 40 28');
          const defs=doc.createElementNS(ns,'defs'),gradient=doc.createElementNS(ns,'radialGradient'),id='cv-lwe-organic-'+(++flameSerial);gradient.id=id;gradient.setAttribute('cx','32%');gradient.setAttribute('cy','20%');gradient.setAttribute('r','85%');for(const [offset,color] of [['0%','var(--cv-lwe-soft)'],['40%','var(--cv-lwe-ink)'],['100%','var(--cv-lwe-organic-depth)']]){const stop=doc.createElementNS(ns,'stop');stop.setAttribute('offset',offset);stop.style.stopColor=color;gradient.appendChild(stop);}defs.appendChild(gradient);svg.appendChild(defs);
          const body=doc.createElementNS(ns,'path');body.setAttribute('d','M3 19C0 15 3 11 7 10C5 5 12 2 17 5C20 0 28 3 29 8C36 6 40 12 36 17C41 21 35 26 29 25C22 29 17 24 12 26C6 27 0 24 3 19Z');body.setAttribute('fill','url(#'+id+')');svg.appendChild(body);
          for(const d of ['M9 11C10 8 14 8 16 10','M22 9C27 9 29 12 27 15','M8 20C14 18 17 23 21 21']){const crease=doc.createElementNS(ns,'path');crease.setAttribute('d',d);crease.classList.add('cv-lwe-organic-crease');svg.appendChild(crease);}particle.appendChild(svg);
        }
      }
      (['sweat','blood','bubble'].includes(item.category)||item.variant==='clear'?front:layer).appendChild(node);return node;
    }
    function sceneLayout(item,rect,bounds,readRect,occupied,anchors){
      const row=item.element.closest?.('.line,.cv-al-row'),obstacles=[];
      // Text-node ranges omit row padding and ancestor boxes. This leaves the
      // real interline gap available while avoiding every neighboring glyph.
      const textRects=(copy,excludeWord)=>{const walker=doc.createTreeWalker(copy,doc.defaultView?.NodeFilter?.SHOW_TEXT||4);let node,offset=0;while((node=walker.nextNode())){const length=node.textContent.length,inside=excludeWord&&item.element.contains(node),slices=inside?[[0,clamp(item.start-offset,0,length)],[clamp(item.end-offset,0,length),length]]:[[0,length]];if(inside)offset+=length;for(const [a,b] of slices){if(a>=b)continue;const range=doc.createRange();range.setStart(node,a);range.setEnd(node,b);for(const r of range.getClientRects())if(r.width&&r.height&&r.bottom>bounds.top&&r.top<bounds.bottom)obstacles.push(r);}}};
      for(const other of root.querySelectorAll?.('.line,.cv-al-row')||[]){if(other===row||other.contains?.(item.element))continue;const copy=other.querySelector?.('.cv-al-copy');if(copy)textRects(copy,false);else{const r=readRect(other);if(r?.width&&r.height&&r.bottom>bounds.top&&r.top<bounds.bottom)obstacles.push(r);}}
      if(row){const copy=row.querySelector?.('.cv-al-copy');if(copy)textRects(copy,true);}
      for(const r of anchors)if(r!==rect)obstacles.push(r);
      obstacles.push(...occupied);const desiredW=clamp(rect.width*.76,28,180),desiredH=clamp(rect.height*.85,12,44),minimumH=clamp(rect.height*.32,8,16),gap=3;
      const candidate=(x,y,w,h,placement)=>({left:x,top:y,right:x+w,bottom:y+h,width:w,height:h,placement});
      const fits=r=>r.left>=bounds.left+3&&r.right<=bounds.right-3&&r.top>=bounds.top+3&&r.bottom<=bounds.bottom-3&&!obstacles.some(o=>r.left<o.right+2&&r.right>o.left-2&&r.top<o.bottom+2&&r.bottom>o.top-2);
      const x=clamp(rect.left+(rect.width-desiredW)/2,bounds.left+3,Math.max(bounds.left+3,bounds.right-desiredW-3)),y=rect.bottom+gap;
      let ceiling=bounds.bottom-3;for(const o of obstacles)if(o.top>=rect.bottom-1&&x<o.right+2&&x+desiredW>o.left-2)ceiling=Math.min(ceiling,o.top-2);
      const below=candidate(x,y,desiredW,Math.min(desiredH,ceiling-y),'below');if(below.height>=minimumH&&fits(below))return below;
      for(const side of ['right','left']){const room=side==='right'?bounds.right-rect.right-gap-3:rect.left-bounds.left-gap-3,w=Math.min(desiredW,room),h=Math.min(desiredH,rect.height*.75,w/desiredW*desiredH);if(w<28||h<minimumH)continue;const r=candidate(side==='right'?rect.right+gap:rect.left-gap-w,rect.top+(rect.height-h)/2,w,h,side);if(fits(r))return r;}
      const above=candidate(x,rect.top-gap-desiredH,desiredW,desiredH,'above');return fits(above)?above:null;
    }
    function update(state = {}) {
      if (destroyed) return;
      updates++;const config=settings(),time=state.time;
      if (!config.enabled || state.reducedMotion || state.visible === false || doc.hidden || !finite(time)) {clear();lastTime=time;return;}
      if (state.seek || lastTime != null && Math.abs(time-lastTime)>1) clear();
      lastTime=time;if(layer.dataset.motion!=='full')layer.dataset.motion='full';if(layer.dataset.playing!==String(!!state.playing))layer.dataset.playing=String(!!state.playing);
      if(!candidates.some(item=>config.categories[item.category]&&time>=item.t&&time<item.finish+RELEASE&&item.element.isConnected)){if(current.size)clear();return;}
      const bounds=root.getBoundingClientRect(),keep=new Set(),placements=[];
      if (!bounds.width || !bounds.height) {clear();return;}
      // The sung interval is supplied by the lyric source, never a fixed effect
      // timer. Only decoration gets a short audio-clock release afterwards.
      // Newly sung words take priority over outgoing tails within the same cap.
      for (const tail of [false,true]) for (const item of candidates) {
        if (placements.length >= MAX_ACTIVE) break;
        if (!config.categories[item.category] || time<item.t || time>=item.finish+RELEASE || (time>=item.finish)!==tail || tail&&!current.has(item.key) || !item.element.isConnected) continue;
        let rect;try {rect=rangeFor(item)?.getBoundingClientRect();} catch (_) {continue;}
        if (!rect?.width || !rect.height || rect.bottom<bounds.top || rect.top>bounds.bottom || rect.right<bounds.left || rect.left>bounds.right) continue;
        placements.push({item,rect,tail});
      }
      const sceneCache=new Map(),sceneOccupied=[],anchors=placements.map(p=>p.rect),readRect=element=>{if(!sceneCache.has(element))sceneCache.set(element,element.getBoundingClientRect());return sceneCache.get(element);};
      for(const placement of placements)if(placement.item.category==='instrument'){placement.scene=sceneLayout(placement.item,placement.rect,bounds,readRect,sceneOccupied,anchors);if(placement.scene)sceneOccupied.push(placement.scene);}
      // Read every anchor before writing effect geometry: at most one layout
      // flush per renderer frame rather than alternating layout reads/writes.
      for (const {item,rect,tail,scene} of placements) {
        const key=item.key;let node=current.get(key);if (!node) {node=create(item);current.set(key,node);}
        keep.add(key);const transform='translate3d('+(rect.left-bounds.left-8).toFixed(2)+'px,'+(rect.top-bounds.top-10).toFixed(2)+'px,0)',width=(rect.width+16).toFixed(2)+'px',height=(rect.height+20).toFixed(2)+'px';
        if(node.style.transform!==transform)node.style.transform=transform;
        if(node.style.width!==width)node.style.width=width;if(node.style.height!==height)node.style.height=height;
        write(node,'--cv-lwe-age',Math.max(0,time-item.t).toFixed(4)+'s');
        if(item.category==='instrument'){node.style.setProperty('--cv-lwe-instrument-age',instrumentPhase(item,time).toFixed(4)+'s');node.dataset.scenePlacement=scene?.placement||'hidden';node.style.visibility=scene?'visible':'hidden';if(scene){node.style.setProperty('--cv-lwe-scene-left',(scene.left-(rect.left-8)).toFixed(3)+'px');node.style.setProperty('--cv-lwe-scene-top',(scene.top-(rect.top-10)).toFixed(3)+'px');node.style.setProperty('--cv-lwe-scene-width',scene.width.toFixed(3)+'px');node.style.setProperty('--cv-lwe-scene-height',scene.height.toFixed(3)+'px');}}
        const attack=clamp((time-item.t)/ATTACK,0,1),release=clamp((time-item.finish)/RELEASE,0,1);
        write(node,'--cv-lwe-life',String(attack*attack*(3-2*attack)*(1-release*release*(3-2*release))));
        if(tail)removeMaterial(key);else applyMaterial(item);
        for(const mark of materials.get(key)||[]){const age=Math.max(0,time-item.t);mark.node.style.setProperty('--cv-lwe-material-shift',(((age%2.4)/2.4)*200-100).toFixed(3)+'%');mark.node.style.setProperty('--cv-lwe-material-pulse',(.6+.4*Math.pow(Math.sin(age*Math.PI/1.1),2)).toFixed(4));}
      }
      for (const [key,node] of current) if (!keep.has(key)) {removeMaterial(key);node.remove();current.delete(key);}
      const hidden=!current.size;if(layer.hidden!==hidden)layer.hidden=hidden;if(front.hidden!==hidden)front.hidden=hidden;
    }
    const hide=()=>{if (doc.hidden) clear();};doc.addEventListener('visibilitychange',hide);
    return Object.freeze({setTargets,setOptions,update,clear,
      getState:()=>({active:current.size,particles:[...current.values()].reduce((n,e)=>n+e.querySelectorAll('.cv-lwe-particle').length,0),materials:materials.size,candidates:candidates.length,updates,independentFrame:false}),
      destroy(){if(destroyed)return;destroyed=true;clear();candidates=[];doc.removeEventListener('visibilitychange',hide);layer.remove();front.remove();}
    });
  }
  const CSS=String.raw`/* Curated word meanings affect paint only. Every phase is supplied by the audio
   clock; all keyframes remain paused and use a negative, clock-driven delay. */
.cv-lwe-layer{--cv-lwe-layer:0;position:absolute;inset:0;z-index:var(--cv-lwe-layer);pointer-events:none;overflow:hidden;contain:layout style;isolation:isolate}
.cv-lwe-layer[hidden]{display:none}
.cv-al-root .cv-lwe-front-layer{mask-image:linear-gradient(transparent,CanvasText 13%,CanvasText 83%,transparent);-webkit-mask-image:linear-gradient(transparent,CanvasText 13%,CanvasText 83%,transparent)}
.cv-al-root[data-compact=true] .cv-lwe-front-layer{mask-image:linear-gradient(transparent,CanvasText 7%,CanvasText 86%,transparent);-webkit-mask-image:linear-gradient(transparent,CanvasText 7%,CanvasText 86%,transparent)}
.cv-lwe-effect{--cv-lwe-age:0s;--cv-lwe-life:0;position:absolute;top:0;left:0;display:block;pointer-events:none;opacity:var(--cv-lwe-life);contain:layout style;will-change:transform}
.cv-lwe-effect i{position:absolute;display:block;pointer-events:none;font-style:normal;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i,0) * .17s);transform-origin:center}
.cv-lwe-halo{inset:12% -8%;border-radius:50%;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-ink) 18%,transparent),transparent 70%);filter:blur(5px)}
.cv-lwe-stroke{inset:9px 2px;border-radius:50%;opacity:.65}
.cv-lwe-particle{left:calc(var(--cv-lwe-x) * 100%);top:50%;width:7px;height:7px;border-radius:50%;color:var(--cv-lwe-ink);background:currentColor;opacity:0;filter:drop-shadow(0 0 3px currentColor)}
.cv-lwe-effect[data-effect=fire] .cv-lwe-particle{top:auto;bottom:14px;width:calc(25px * var(--cv-lwe-size));height:calc(56px * var(--cv-lwe-size));border-radius:0;background:none;filter:drop-shadow(0 0 2px color-mix(in srgb,var(--cv-lwe-ink) 54%,transparent));transform-origin:50% 100%;animation-name:cvLweFire;animation-duration:1.63s;animation-timing-function:ease-in-out;animation-iteration-count:infinite}
.cv-lwe-flame{position:absolute;inset:0;width:100%;height:100%;overflow:visible}
.cv-lwe-flame path{transform-origin:50% 100%;animation:cvLweFlameLick .81s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .19s)}
.cv-lwe-flame .cv-lwe-flame-inner{opacity:.54;animation-duration:1.07s}
.cv-lwe-flame .cv-lwe-flame-core{opacity:.83;animation-duration:.67s}
.cv-lwe-effect[data-effect=fire] .cv-lwe-halo{inset:25% -3% -5%;background:radial-gradient(ellipse at 50% 78%,color-mix(in srgb,var(--cv-lwe-ink) 28%,transparent),transparent 70%);animation:cvLweFireHeat 1.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=fire] .cv-lwe-stroke{inset:65% 1% 4%;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-soft) 38%,transparent),color-mix(in srgb,var(--cv-lwe-ink) 23%,transparent) 40%,transparent 74%);filter:blur(3px)}
.cv-lwe-effect[data-effect=fire] .cv-lwe-particle::before{content:none}
.cv-lwe-effect[data-effect=fire] .cv-lwe-particle::after{content:'';position:absolute;left:50%;top:20%;width:2px;height:3px;border-radius:50%;background:var(--cv-lwe-soft);box-shadow:0 0 3px var(--cv-lwe-ink);animation:cvLweEmber 1.41s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .31s)}
@keyframes cvLweFire{0%,100%{opacity:.32;transform:scale(.66,.65) skewX(-5deg)}19%{opacity:.8;transform:scale(.84,1.04) skewX(4deg)}43%{opacity:.92;transform:scale(.95,1.14) skewX(-3deg)}68%{opacity:.72;transform:scale(.79,.91) skewX(6deg)}84%{opacity:.58;transform:scale(.7,.79) skewX(-2deg)}}
@keyframes cvLweFlameLick{0%,100%{transform:scale(.91,.91) skewX(-3deg)}36%{transform:scale(.83,1.1) skewX(4deg)}71%{transform:scale(1.04,.95) skewX(-5deg)}}
@keyframes cvLweFireHeat{0%,100%{opacity:.45;transform:scale(.97,.88)}45%{opacity:.8;transform:scale(1.03,1.08)}}
@keyframes cvLweEmber{0%{opacity:0;transform:translate3d(0,8px,0) scale(.65)}23%{opacity:.85}72%{opacity:.55}100%{opacity:0;transform:translate3d(calc((var(--cv-lwe-i) - 2.5) * 4px),-32px,0) scale(.3)}}
.cv-lwe-effect[data-effect=smoke] .cv-lwe-particle{width:calc(44px * var(--cv-lwe-size));height:calc(35px * var(--cv-lwe-size));top:58%;border-radius:45% 55% 62% 38%;background:radial-gradient(ellipse at 30% 63%,color-mix(in srgb,var(--cv-lwe-soft) 54%,transparent),transparent 59%),radial-gradient(ellipse at 68% 37%,color-mix(in srgb,var(--cv-lwe-ink) 48%,transparent),transparent 63%);filter:blur(3.5px);animation:cvLweSmoke 2.6s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .39s)}
@keyframes cvLweSmoke{0%{opacity:0;transform:translate3d(-7px,4px,0) scale(.55)}25%{opacity:.85}65%{opacity:.64}100%{opacity:0;transform:translate3d(18px,-43px,0) scale(1.55,.9) rotate(22deg)}}
.cv-lwe-effect[data-effect=water] .cv-lwe-stroke{inset:55% -8% 4%;border:1.5px solid color-mix(in srgb,var(--cv-lwe-ink) 68%,transparent);background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-ink) 14%,transparent),transparent 70%);animation:cvLweRipple 1.6s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=water] .cv-lwe-particle{top:65%;width:calc(7px * var(--cv-lwe-size));height:calc(9px * var(--cv-lwe-size));background:radial-gradient(ellipse at 30% 20%,var(--cv-lwe-soft),transparent 40%),radial-gradient(ellipse at 70% 80%,color-mix(in srgb,var(--cv-lwe-soft) 72%,transparent),transparent 45%),linear-gradient(135deg,color-mix(in srgb,var(--cv-lwe-ink) 12%,transparent),color-mix(in srgb,var(--cv-lwe-ink) 45%,transparent));border:1px solid color-mix(in srgb,var(--cv-lwe-ink) 72%,transparent);border-radius:50% 50% 65% 65%;animation:cvLweDroplet 1.4s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .28s)}
@keyframes cvLweRipple{0%{opacity:0;transform:scale(.65,.6)}30%{opacity:.65}100%{opacity:0;transform:scale(1.22,1.35)}}
@keyframes cvLweDroplet{0%{opacity:0;transform:translate3d(0,7px,0) scale(.45)}35%{opacity:.75;transform:translate3d(calc((var(--cv-lwe-i) - 1.5) * 4px),-12px,0) scale(1)}100%{opacity:0;transform:translate3d(calc((var(--cv-lwe-i) - 1.5) * 9px),-25px,0) scale(.3)}}
.cv-lwe-effect[data-effect=lightning] .cv-lwe-stroke{inset:3% -12%;border-radius:0;background:none;filter:drop-shadow(0 0 3px var(--cv-lwe-ink));animation:cvLweElectric 1.25s steps(1) infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-vector{position:absolute;inset:0;width:100%;height:100%;overflow:visible;fill:none;stroke:var(--cv-lwe-soft);stroke-width:1.1;stroke-linecap:round;stroke-linejoin:round}
.cv-lwe-effect[data-effect=lightning] .cv-lwe-vector path{vector-effect:non-scaling-stroke}
.cv-lwe-effect[data-effect=water] .cv-lwe-stroke{inset:14% -8% 0;border:0;background:none;filter:drop-shadow(0 1px 2px color-mix(in srgb,var(--cv-lwe-ink) 70%,transparent))}
.cv-lwe-effect[data-effect=water] .cv-lwe-vector{stroke-width:.8;opacity:.72}
.cv-lwe-effect[data-effect=lightning] .cv-lwe-particle{width:2px;height:17px;top:5%;border-radius:1px;background:var(--cv-lwe-soft);animation:cvLweSpark .8s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .23s)}
@keyframes cvLweElectric{0%,10%,19%,100%{opacity:0}4%{opacity:.8;transform:scaleY(.65) rotate(-3deg)}14%{opacity:.45;transform:scaleY(.9) rotate(2deg)}17%{opacity:.7;transform:scaleY(.5)}}
@keyframes cvLweSpark{0%{opacity:0;transform:translate3d(-4px,10px,0) rotate(26deg) scaleY(.4)}20%{opacity:.8}100%{opacity:0;transform:translate3d(7px,-11px,0) rotate(-18deg) scaleY(.2)}}
.cv-lwe-effect[data-effect=light] .cv-lwe-halo{inset:-15% -8%;background:radial-gradient(ellipse at 50% 62%,color-mix(in srgb,var(--cv-lwe-soft) 24%,transparent),color-mix(in srgb,var(--cv-lwe-ink) 12%,transparent) 37%,transparent 72%);filter:blur(6px);animation:cvLweAura 4.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=light] .cv-lwe-stroke{inset:37% 2% 19%;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-soft) 30%,transparent),transparent 75%);filter:blur(4px);opacity:.45}
.cv-lwe-effect[data-effect=light] .cv-lwe-particle{width:calc(19px * var(--cv-lwe-size));height:calc(55px * var(--cv-lwe-size));top:-30%;border-radius:0;background:linear-gradient(0deg,color-mix(in srgb,var(--cv-lwe-soft) 46%,transparent),color-mix(in srgb,var(--cv-lwe-ink) 17%,transparent) 44%,transparent);clip-path:polygon(42% 100%,58% 100%,100% 0,0 0);filter:blur(2px);transform-origin:50% 100%;animation:cvLweRay 4.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .47s)}
@keyframes cvLweAura{0%,100%{opacity:.4;transform:scale(.97,.94)}50%{opacity:.58;transform:scale(1.03,1.04)}}
@keyframes cvLweRay{0%,100%{opacity:.08;transform:translate3d(-3px,2px,0) rotate(-9deg) scaleY(.91)}50%{opacity:.3;transform:translate3d(3px,-2px,0) rotate(7deg) scaleY(1.04)}}
.cv-lwe-effect[data-effect=ice] .cv-lwe-particle{width:calc(13px * var(--cv-lwe-size));height:calc(23px * var(--cv-lwe-size));top:57%;border-radius:0;background:linear-gradient(100deg,color-mix(in srgb,var(--cv-lwe-ink) 22%,transparent),var(--cv-lwe-soft) 52%,color-mix(in srgb,var(--cv-lwe-ink) 45%,transparent));clip-path:polygon(50% 0,88% 29%,72% 90%,30% 100%,10% 25%);animation:cvLweCrystal 2.2s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .33s)}
@keyframes cvLweCrystal{0%,100%{opacity:0;transform:translate3d(0,7px,0) rotate(-9deg) scale(.55)}40%,60%{opacity:.62;transform:translate3d(0,-5px,0) rotate(12deg) scale(1)}}
.cv-lwe-effect[data-effect=snow] .cv-lwe-particle{width:calc(4px * var(--cv-lwe-size));height:calc(4px * var(--cv-lwe-size));top:-6%;background:var(--cv-lwe-soft);animation:cvLweSnow 2.3s linear infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .31s)}
@keyframes cvLweSnow{0%{opacity:0;transform:translate3d(-8px,0,0) scale(.7)}20%{opacity:.8}80%{opacity:.65}100%{opacity:0;transform:translate3d(9px,55px,0) scale(.45)}}
.cv-lwe-effect[data-effect=rain] .cv-lwe-particle{width:1.6px;height:calc(16px * var(--cv-lwe-size));top:-13%;border-radius:50%;background:linear-gradient(transparent,var(--cv-lwe-soft));animation:cvLweRain .7s linear infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .12s)}
@keyframes cvLweRain{0%{opacity:0;transform:translate3d(7px,-4px,0) rotate(15deg)}18%{opacity:.65}82%{opacity:.45}100%{opacity:0;transform:translate3d(-7px,58px,0) rotate(15deg)}}
.cv-lwe-effect[data-effect=wind] .cv-lwe-particle{left:-14%;top:calc(20% + var(--cv-lwe-i) * 20%);width:80%;height:11px;border:0;border-top:1px solid color-mix(in srgb,var(--cv-lwe-soft) 75%,transparent);border-radius:50%;background:none;animation:cvLweWind 1.7s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .32s)}
@keyframes cvLweWind{0%{opacity:0;transform:translate3d(-20%,0,0) scaleX(.55) rotate(-5deg)}30%{opacity:.65}100%{opacity:0;transform:translate3d(60%,-9px,0) scaleX(1.1) rotate(3deg)}}
.cv-lwe-effect[data-effect=stars] .cv-lwe-particle{width:calc(12px * var(--cv-lwe-size));height:calc(12px * var(--cv-lwe-size));top:calc(4% + var(--cv-lwe-i) * 12%);border-radius:0;background:radial-gradient(ellipse,var(--cv-lwe-soft),transparent 65%);animation:cvLweStar 1.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .29s)}
.cv-lwe-effect[data-effect=stars] .cv-lwe-particle::before,.cv-lwe-effect[data-effect=stars] .cv-lwe-particle::after{content:'';position:absolute;inset:43% 0;background:linear-gradient(90deg,transparent,var(--cv-lwe-soft),transparent)}
.cv-lwe-effect[data-effect=stars] .cv-lwe-particle::after{transform:rotate(90deg)}
@keyframes cvLweStar{0%,100%{opacity:0;transform:translate3d(0,3px,0) scale(.2) rotate(-12deg)}45%{opacity:.9;transform:translate3d(0,-5px,0) scale(1) rotate(12deg)}}
.cv-lwe-effect[data-effect=love] .cv-lwe-halo{inset:0 -5%;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-ink) 23%,transparent),transparent 70%);animation:cvLweHeartPulse 4.2s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=love] .cv-lwe-stroke{inset:13% -2%;border:1px solid color-mix(in srgb,var(--cv-lwe-ink) 28%,transparent);transform:rotate(-6deg);animation:cvLweHeartRing 4.2s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=love] .cv-lwe-particle{width:calc(14px * var(--cv-lwe-size));height:calc(14px * var(--cv-lwe-size));top:22%;border-radius:0;background:none;animation:cvLweHeartLift 4.6s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .37s)}
.cv-lwe-heart{width:100%;height:100%;overflow:visible;fill:var(--cv-lwe-ink);stroke:var(--cv-lwe-soft);stroke-width:.65;filter:drop-shadow(0 0 2px color-mix(in srgb,var(--cv-lwe-ink) 45%,transparent))}
@keyframes cvLweHeartPulse{0%,100%{opacity:.38;transform:scale(.98)}50%{opacity:.55;transform:scale(1.015)}}
@keyframes cvLweHeartRing{0%{opacity:0;transform:scale(.96,.92)}30%{opacity:.25}100%{opacity:0;transform:scale(1.06,1.12)}}
@keyframes cvLweHeartLift{0%{opacity:0;transform:translate3d(-3px,6px,0) rotate(-14deg) scale(.35)}25%{opacity:.75;transform:translate3d(1px,-3px,0) rotate(2deg) scale(.9)}68%{opacity:.58}100%{opacity:0;transform:translate3d(calc((var(--cv-lwe-i) - 2) * 5px),-29px,0) rotate(18deg) scale(.45)}}
/* Word-sized shock fronts and orbital arcs stay behind the original glyphs. */
.cv-lwe-effect[data-effect=explosion] .cv-lwe-halo{inset:3% -5%;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-soft) 20%,transparent),color-mix(in srgb,var(--cv-lwe-ink) 15%,transparent) 38%,transparent 72%);animation:cvLweBlastGlow 1.85s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=explosion] .cv-lwe-stroke{inset:12% -4%;border:1px solid color-mix(in srgb,var(--cv-lwe-soft) 80%,transparent);box-shadow:0 0 4px color-mix(in srgb,var(--cv-lwe-ink) 45%,transparent),inset 0 0 3px color-mix(in srgb,var(--cv-lwe-ink) 35%,transparent);animation:cvLweBlastRing 1.85s cubic-bezier(.1,.55,.25,1) infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=explosion] .cv-lwe-stroke::after{content:'';position:absolute;inset:15%;border:1px solid color-mix(in srgb,var(--cv-lwe-ink) 55%,transparent);border-radius:50%}
.cv-lwe-effect[data-effect=explosion] .cv-lwe-particle{left:calc(50% + var(--cv-lwe-dx) * 34%);top:calc(50% + var(--cv-lwe-dy) * 24%);width:calc(12px * var(--cv-lwe-size));height:2px;border-radius:50%;background:linear-gradient(90deg,transparent,var(--cv-lwe-ink),var(--cv-lwe-soft));animation:cvLweBlastSpark 1.85s cubic-bezier(.12,.5,.28,1) infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .075s)}
@keyframes cvLweBlastGlow{0%{opacity:.24;transform:scale(.55)}15%{opacity:.8}55%{opacity:.24}100%{opacity:0;transform:scale(1.15)}}
@keyframes cvLweBlastRing{0%{opacity:0;transform:scale(.35,.4)}12%{opacity:.75}70%{opacity:.12}100%{opacity:0;transform:scale(1.25,1.6)}}
@keyframes cvLweBlastSpark{0%{opacity:0;transform:translate3d(calc(var(--cv-lwe-dx) * 5px),calc(var(--cv-lwe-dy) * 3px),0) rotate(var(--cv-lwe-angle)) scaleX(.2)}12%{opacity:.9;transform:translate3d(calc(var(--cv-lwe-dx) * 15px),calc(var(--cv-lwe-dy) * 9px),0) rotate(var(--cv-lwe-angle)) scaleX(1.1)}74%{opacity:.25;transform:translate3d(calc(var(--cv-lwe-dx) * 43px),calc(var(--cv-lwe-dy) * 25px),0) rotate(var(--cv-lwe-angle)) scaleX(.75)}100%{opacity:0;transform:translate3d(calc(var(--cv-lwe-dx) * 49px),calc(var(--cv-lwe-dy) * 30px),0) rotate(var(--cv-lwe-angle)) scaleX(.3)}}
.cv-lwe-effect[data-effect=world] .cv-lwe-halo{inset:-4% -8%;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-ink) 15%,transparent),transparent 72%)}
.cv-lwe-effect[data-effect=world] .cv-lwe-stroke{inset:3% -7%;opacity:.56;filter:drop-shadow(0 0 2px color-mix(in srgb,var(--cv-lwe-ink) 35%,transparent));animation:cvLweOrbitBreathe 3.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=world] .cv-lwe-vector{stroke-width:.6;stroke:var(--cv-lwe-ink)}
.cv-lwe-effect[data-effect=world] .cv-lwe-particle{left:calc(var(--cv-lwe-x) * 100%);top:18%;width:calc(4px * var(--cv-lwe-size));height:calc(4px * var(--cv-lwe-size));background:var(--cv-lwe-soft);animation:cvLweOrbitDot 3.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .85s)}
@keyframes cvLweOrbitBreathe{0%,100%{opacity:.38;transform:scale(.98) rotate(-4deg)}50%{opacity:.64;transform:scale(1.02) rotate(4deg)}}
@keyframes cvLweOrbitDot{0%,100%{opacity:.12;transform:translate3d(-14px,0,0) scale(.5)}25%{opacity:.85;transform:translate3d(0,17px,0) scale(1)}50%{opacity:.5;transform:translate3d(14px,7px,0) scale(.8)}75%{opacity:.2;transform:translate3d(0,-7px,0) scale(.4)}}
.cv-lwe-effect[data-effect=color] .cv-lwe-halo{opacity:.16}
.cv-lwe-effect[data-effect=color] .cv-lwe-stroke{display:none}
.cv-lwe-effect[data-effect=color] .cv-lwe-particle{top:75%;width:3px;height:3px;opacity:.4;background:var(--cv-lwe-soft);animation:cvLweColorGlimmer 2.4s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .6s)}
@keyframes cvLweColorGlimmer{0%,100%{opacity:0;transform:translate3d(-3px,2px,0) scale(.4)}50%{opacity:.55;transform:translate3d(3px,-3px,0) scale(.8)}}
/* Beaded liquid follows the word downward, with a transparent meniscus and
   tiny reflected highlights rather than opaque rain or emoji droplets. */
.cv-lwe-effect[data-effect=sweat] .cv-lwe-halo{opacity:.08}
.cv-lwe-effect[data-effect=sweat] .cv-lwe-stroke{display:none}
.cv-lwe-effect[data-effect=sweat] .cv-lwe-particle{top:2%;width:calc(10px * var(--cv-lwe-size));height:calc(19px * var(--cv-lwe-size));border-radius:0;background:none;filter:drop-shadow(0 1px 1px color-mix(in srgb,var(--cv-lwe-ink) 22%,transparent));animation:cvLweSweat 3.4s cubic-bezier(.4,.1,.6,.9) infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .53s)}
.cv-lwe-effect[data-effect=sweat] .cv-lwe-particle::before{content:'';position:absolute;left:15%;top:12%;width:24%;height:32%;border-radius:50%;background:var(--cv-lwe-soft);opacity:.6}
.cv-lwe-effect[data-effect=sweat] .cv-lwe-particle::after{content:'';position:absolute;left:40%;bottom:85%;width:1px;height:16px;background:linear-gradient(transparent,color-mix(in srgb,var(--cv-lwe-soft) 18%,transparent));opacity:.45}
@keyframes cvLweSweat{0%{opacity:0;transform:translate3d(1px,-2px,0) scale(.65,.7)}18%{opacity:.78;transform:translate3d(0,3px,0) scale(.92,1)}72%{opacity:.63;transform:translate3d(-1px,29px,0) scale(.83,1.13)}100%{opacity:0;transform:translate3d(-3px,47px,0) scale(.6,1.3)}}
.cv-lwe-effect[data-effect=square] .cv-lwe-halo{opacity:.12}
.cv-lwe-effect[data-effect=square] .cv-lwe-stroke{inset:5px 3px;border-radius:0;opacity:.8;filter:drop-shadow(0 0 2px color-mix(in srgb,var(--cv-lwe-ink) 30%,transparent))}
.cv-lwe-effect[data-effect=square] .cv-lwe-vector{stroke-width:1;stroke:var(--cv-lwe-soft);stroke-linecap:square}
.cv-lwe-effect[data-effect=square] .cv-lwe-vector path{vector-effect:non-scaling-stroke;stroke-dasharray:1;animation:cvLweSquareTrace 3.2s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-segment) * .17s)}
.cv-lwe-effect[data-effect=square] .cv-lwe-particle{left:calc(4% + var(--cv-lwe-corner-x) * 92%);top:calc(8% + var(--cv-lwe-corner-y) * 84%);width:4px;height:4px;border-radius:0;background:var(--cv-lwe-soft);animation:cvLweSquareCorner 3.2s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .17s)}
@keyframes cvLweSquareTrace{0%,100%{opacity:.25;stroke-dashoffset:.95}34%,67%{opacity:.85;stroke-dashoffset:0}}
@keyframes cvLweSquareCorner{0%,100%{opacity:.14;transform:scale(.35) rotate(45deg)}34%,67%{opacity:.7;transform:scale(.85) rotate(45deg)}}
.cv-lwe-effect[data-effect=cash] .cv-lwe-halo{inset:7% -3%;opacity:.36}
.cv-lwe-effect[data-effect=cash] .cv-lwe-stroke{display:none}
.cv-lwe-effect[data-effect=cash] .cv-lwe-particle{top:19%;width:calc(24px * var(--cv-lwe-size));height:calc(13px * var(--cv-lwe-size));border-radius:0;background:none;filter:drop-shadow(0 2px 2px color-mix(in srgb,var(--cv-lwe-ink) 28%,transparent));animation:cvLweCashDrift 3.6s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .57s)}
.cv-lwe-effect[data-effect=cash] .cv-lwe-particle[data-currency=coin]{width:calc(12px * var(--cv-lwe-size));height:calc(12px * var(--cv-lwe-size))}
.cv-lwe-currency{width:100%;height:100%;overflow:visible}
.cv-lwe-currency-body{fill:color-mix(in srgb,var(--cv-lwe-ink) 78%,transparent);stroke:var(--cv-lwe-soft);stroke-width:.9}
.cv-lwe-currency-detail{fill:none;stroke:var(--cv-lwe-soft);stroke-width:.75;opacity:.8}
.cv-lwe-currency-fold{fill:color-mix(in srgb,var(--cv-lwe-soft) 42%,transparent);stroke:var(--cv-lwe-soft);stroke-width:.75}
@keyframes cvLweCashDrift{0%{opacity:0;transform:perspective(100px) translate3d(-3px,4px,0) rotate(-15deg) rotateY(-25deg) scale(.65)}22%{opacity:.8;transform:perspective(100px) translate3d(0,-8px,0) rotate(4deg) rotateY(12deg) scale(.95)}65%{opacity:.65;transform:perspective(100px) translate3d(7px,-18px,0) rotate(17deg) rotateY(-18deg) scale(.88)}100%{opacity:0;transform:perspective(100px) translate3d(12px,-27px,0) rotate(30deg) rotateY(30deg) scale(.6)}}
.cv-lwe-effect[data-effect=organic] .cv-lwe-halo{display:none}
.cv-lwe-effect[data-effect=organic] .cv-lwe-stroke{display:none}
.cv-lwe-effect[data-effect=organic] .cv-lwe-particle{top:auto;bottom:5px;width:calc(20px * var(--cv-lwe-size));height:calc(14px * var(--cv-lwe-size));border-radius:0;background:none;filter:drop-shadow(0 1px 1px color-mix(in srgb,var(--cv-lwe-ink) 30%,transparent));transform-origin:50% 100%;animation:cvLweOrganic 3.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .77s)}
.cv-lwe-organic-shape{width:100%;height:100%;overflow:visible}
.cv-lwe-organic-crease{fill:none;stroke:color-mix(in srgb,var(--cv-lwe-ink) 70%,transparent);stroke-width:1.1;stroke-linecap:round}
@keyframes cvLweOrganic{0%,100%{opacity:.45;transform:translate3d(-2px,1px,0) rotate(-5deg) scale(.86)}45%{opacity:.8;transform:translate3d(2px,-1px,0) rotate(5deg) scale(1)}}
.cv-lwe-liquid{width:100%;height:100%;overflow:visible}
.cv-lwe-liquid-body{stroke:color-mix(in srgb,var(--cv-lwe-soft) 35%,transparent);stroke-width:.7}
.cv-lwe-liquid-shine{fill:none;stroke:var(--cv-lwe-soft);stroke-width:1.3;stroke-linecap:round;opacity:.7}
.cv-lwe-effect[data-effect=blood] .cv-lwe-halo{opacity:.08}
.cv-lwe-effect[data-effect=blood] .cv-lwe-stroke{display:none}
.cv-lwe-effect[data-effect=blood] .cv-lwe-particle{top:3%;width:calc(10px * var(--cv-lwe-size));height:calc(19px * var(--cv-lwe-size));border-radius:0;background:none;filter:drop-shadow(0 1px 1px color-mix(in srgb,var(--cv-lwe-blood-depth) 50%,transparent));animation:cvLweBloodDrop 3.8s cubic-bezier(.42,.05,.64,.93) infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .66s)}
.cv-lwe-effect[data-effect=blood] .cv-lwe-particle::after{content:'';position:absolute;left:46%;bottom:83%;width:1px;height:20px;border-radius:50%;background:linear-gradient(transparent,color-mix(in srgb,var(--cv-lwe-ink) 45%,transparent));opacity:.65}
@keyframes cvLweBloodDrop{0%{opacity:0;transform:translate3d(0,-2px,0) scale(.55,.68)}18%{opacity:.85;transform:translate3d(0,3px,0) scale(.92,1)}72%{opacity:.8;transform:translate3d(-1px,24px,0) scale(.78,1.24)}100%{opacity:0;transform:translate3d(-2px,44px,0) scale(.58,1.4)}}
.cv-lwe-effect:is([data-effect=dawn],[data-effect=sunset]) .cv-lwe-halo{inset:-12% -7%;background:radial-gradient(ellipse at 50% 75%,color-mix(in srgb,var(--cv-lwe-ink) 24%,transparent),color-mix(in srgb,var(--cv-lwe-soft) 9%,transparent) 45%,transparent 75%);filter:blur(5px)}
.cv-lwe-effect[data-effect=dawn] .cv-lwe-stroke{inset:auto;left:calc(50% - 14px);top:-7px;width:28px;height:28px;border-radius:50%;background:radial-gradient(circle at 38% 30%,var(--cv-lwe-soft),var(--cv-lwe-ink) 74%);box-shadow:0 0 9px color-mix(in srgb,var(--cv-lwe-ink) 35%,transparent);animation:cvLweSunrise 4.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=dawn] .cv-lwe-particle{top:2%;width:1px;height:14px;border-radius:50%;background:linear-gradient(transparent,var(--cv-lwe-soft),transparent);animation:cvLweDawnRay 4.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .43s)}
@keyframes cvLweSunrise{0%,100%{opacity:.4;transform:translate3d(0,7px,0) scale(.8)}50%{opacity:.7;transform:translate3d(0,-3px,0) scale(1)}}
@keyframes cvLweDawnRay{0%,100%{opacity:.13;transform:translate3d(-2px,3px,0) rotate(-16deg) scaleY(.65)}50%{opacity:.48;transform:translate3d(2px,-4px,0) rotate(12deg) scaleY(1)}}
.cv-lwe-effect[data-effect=sunset] .cv-lwe-stroke{inset:auto;left:calc(50% - 14px);bottom:3px;width:28px;height:28px;border-radius:50%;background:radial-gradient(circle at 40% 32%,var(--cv-lwe-soft),var(--cv-lwe-ink) 75%);filter:drop-shadow(0 0 6px color-mix(in srgb,var(--cv-lwe-ink) 35%,transparent));animation:cvLweSunset 5.2s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=sunset] .cv-lwe-particle{top:80%;width:calc(25px * var(--cv-lwe-size));height:1px;border-radius:50%;background:linear-gradient(90deg,transparent,var(--cv-lwe-soft),transparent);animation:cvLweDuskRay 5.2s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .57s)}
@keyframes cvLweSunset{0%,100%{opacity:.52;transform:translate3d(0,0,0) scale(.94)}50%{opacity:.32;transform:translate3d(0,7px,0) scale(.82)}}
@keyframes cvLweDuskRay{0%,100%{opacity:.16;transform:translate3d(-4px,1px,0) scaleX(.75)}50%{opacity:.48;transform:translate3d(5px,-2px,0) scaleX(1.15)}}
.cv-lwe-effect[data-effect=night] .cv-lwe-halo{inset:-9% -5%;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-ink) 14%,transparent),transparent 72%)}
.cv-lwe-effect[data-effect=night] .cv-lwe-stroke{inset:auto;right:-3px;top:-11px;width:24px;height:24px;border-radius:0;background:none;opacity:.8;animation:cvLweMoonFloat 5.2s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-moon{width:100%;height:100%;fill:var(--cv-lwe-soft);stroke:var(--cv-lwe-ink);stroke-width:.5;filter:drop-shadow(0 0 3px color-mix(in srgb,var(--cv-lwe-ink) 32%,transparent))}
.cv-lwe-effect[data-effect=night] .cv-lwe-particle{top:calc(-4% + var(--cv-lwe-i) * 8%);width:3px;height:3px;border-radius:50%;background:var(--cv-lwe-soft);animation:cvLweNightStar 3.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .47s)}
.cv-lwe-effect[data-effect=night] .cv-lwe-particle::before,.cv-lwe-effect[data-effect=night] .cv-lwe-particle::after{content:'';position:absolute;inset:40% -3px;background:linear-gradient(90deg,transparent,var(--cv-lwe-soft),transparent)}
.cv-lwe-effect[data-effect=night] .cv-lwe-particle::after{transform:rotate(90deg)}
@keyframes cvLweMoonFloat{0%,100%{opacity:.65;transform:translate3d(0,1px,0) rotate(-5deg)}50%{opacity:.85;transform:translate3d(-2px,-2px,0) rotate(3deg)}}
@keyframes cvLweNightStar{0%,100%{opacity:.15;transform:scale(.5)}50%{opacity:.7;transform:scale(1)}}
.cv-lwe-effect[data-effect=impact] .cv-lwe-halo{opacity:.12}
.cv-lwe-effect[data-effect=impact] .cv-lwe-stroke{inset:48% -5%;height:1px;border-radius:0;background:linear-gradient(90deg,transparent,var(--cv-lwe-soft) 45%,var(--cv-lwe-ink) 60%,transparent);transform:rotate(-8deg);animation:cvLweImpactTrace 2.7s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=impact] .cv-lwe-particle{top:calc(8% + var(--cv-lwe-i) * 19%);width:calc(10px * var(--cv-lwe-size));height:1px;border-radius:0;background:linear-gradient(90deg,transparent,var(--cv-lwe-soft),transparent);animation:cvLweImpactFragment 2.7s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .15s)}
@keyframes cvLweImpactTrace{0%,100%{opacity:.12;transform:translate3d(-5px,0,0) rotate(-8deg) scaleX(.35)}25%,48%{opacity:.7;transform:translate3d(1px,0,0) rotate(-8deg) scaleX(1)}75%{opacity:.25;transform:translate3d(5px,0,0) rotate(-8deg) scaleX(.8)}}
@keyframes cvLweImpactFragment{0%,100%{opacity:0;transform:translate3d(-3px,3px,0) rotate(-24deg) scaleX(.3)}28%{opacity:.7;transform:translate3d(3px,-3px,0) rotate(-18deg) scaleX(1)}75%{opacity:.2;transform:translate3d(9px,-7px,0) rotate(-12deg) scaleX(.6)}}
.cv-lwe-effect[data-effect=water] .cv-lwe-halo{inset:35% -5% -5%;opacity:.44;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-ink) 18%,transparent),transparent 72%)}
.cv-lwe-effect[data-effect=water] .cv-lwe-stroke{inset:62% -6% -16%;opacity:.95;animation:none;filter:drop-shadow(0 1px 1px color-mix(in srgb,var(--cv-lwe-ink) 35%,transparent));mask-image:radial-gradient(ellipse at 50% 0%,CanvasText 35%,transparent 84%);-webkit-mask-image:radial-gradient(ellipse at 50% 0%,CanvasText 35%,transparent 84%)}
.cv-lwe-effect[data-effect=water] .cv-lwe-vector{opacity:1;stroke-width:.85}
.cv-lwe-effect[data-effect=water] .cv-lwe-vector path{transform-origin:50% 50%;animation:cvLweWaveLayer 3.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=water] .cv-lwe-vector path:first-child{fill:color-mix(in srgb,var(--cv-lwe-ink) 28%,transparent);stroke:none}
.cv-lwe-effect[data-effect=water] .cv-lwe-vector path:nth-child(2){fill:color-mix(in srgb,var(--cv-lwe-soft) 22%,transparent);stroke:none;animation-delay:calc(0s - var(--cv-lwe-age) - 1.1s);animation-duration:4.7s}
.cv-lwe-effect[data-effect=water] .cv-lwe-vector path:last-child{fill:none;stroke:var(--cv-lwe-soft);stroke-dasharray:11 2 4 3;stroke-linecap:round;animation-delay:calc(0s - var(--cv-lwe-age) - .2s)}
.cv-lwe-effect[data-effect=water] .cv-lwe-particle{width:calc(10px * var(--cv-lwe-size));height:calc(16px * var(--cv-lwe-size));border:0;border-radius:0;background:none;filter:drop-shadow(0 1px 1px color-mix(in srgb,var(--cv-lwe-ink) 28%,transparent));animation-duration:2.2s}
@keyframes cvLweWaveLayer{0%,100%{opacity:.8;transform:translate3d(-3px,2px,0) scaleX(1.05)}50%{opacity:1;transform:translate3d(3px,-2px,0) scaleX(1.08)}}
.cv-lwe-effect[data-effect=hell] .cv-lwe-halo{inset:45% -3% -8%;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-ink) 25%,transparent),transparent 72%);filter:blur(4px)}
.cv-lwe-effect[data-effect=hell] .cv-lwe-stroke{inset:72% 0 3%;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-soft) 35%,transparent),color-mix(in srgb,var(--cv-lwe-hell-depth) 24%,transparent) 52%,transparent 75%);filter:blur(2px)}
.cv-lwe-effect[data-effect=hell] .cv-lwe-particle{top:auto;bottom:12px;width:calc(23px * var(--cv-lwe-size));height:calc(38px * var(--cv-lwe-size));border-radius:0;background:none;filter:drop-shadow(0 0 2px color-mix(in srgb,var(--cv-lwe-ink) 38%,transparent));transform-origin:50% 100%;animation:cvLweFire 1.95s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .21s)}
.cv-lwe-effect[data-effect=hell] .cv-lwe-particle::after{content:'';position:absolute;left:50%;top:15%;width:2px;height:2px;border-radius:50%;background:var(--cv-lwe-soft);box-shadow:0 0 2px var(--cv-lwe-ink);animation:cvLweEmber 1.8s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .27s)}
.cv-lwe-effect[data-effect=heaven] .cv-lwe-halo{inset:-15% -9%;background:radial-gradient(ellipse at 50% 48%,color-mix(in srgb,var(--cv-lwe-soft) 22%,transparent),color-mix(in srgb,var(--cv-lwe-ink) 8%,transparent) 40%,transparent 72%);filter:blur(5px)}
.cv-lwe-effect[data-effect=heaven] .cv-lwe-stroke{inset:-8% -5%;background:conic-gradient(from -18deg at 50% 90%,transparent,color-mix(in srgb,var(--cv-lwe-soft) 9%,transparent) 16deg,transparent 35deg,color-mix(in srgb,var(--cv-lwe-ink) 6%,transparent) 65deg,transparent 90deg);filter:blur(3px);opacity:.6}
.cv-lwe-effect[data-effect=heaven] .cv-lwe-particle{top:46%;width:calc(39px * var(--cv-lwe-size));height:calc(16px * var(--cv-lwe-size));border-radius:50%;background:radial-gradient(ellipse at 35% 55%,color-mix(in srgb,var(--cv-lwe-soft) 35%,transparent),transparent 65%),radial-gradient(ellipse at 70% 45%,color-mix(in srgb,var(--cv-lwe-ink) 27%,transparent),transparent 70%);filter:blur(2.5px);animation:cvLweHeavenVeil 5.4s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .89s)}
@keyframes cvLweHeavenVeil{0%,100%{opacity:.25;transform:translate3d(-5px,3px,0) scale(.9)}50%{opacity:.64;transform:translate3d(6px,-6px,0) scale(1.15)}}
/* Gold and diamond paint the actual glyphs. Higher specificity deliberately
   beats the upstream white vocal gradient without changing its motion or clocks. */
.cv-lwe-material[data-cv-lwe-material]{background-clip:text;-webkit-background-clip:text;-webkit-text-fill-color:transparent;color:var(--cv-lwe-material-ink)}
.cv-lwe-material[data-cv-lwe-material=gold],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=gold],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=gold]{background-image:linear-gradient(112deg,transparent 34%,color-mix(in srgb,var(--cv-lwe-material-soft) 92%,transparent) 46%,transparent 57%),linear-gradient(176deg,var(--cv-lwe-material-soft) 0%,var(--cv-lwe-material-ink) 17%,var(--cv-lwe-material-depth) 36%,var(--cv-lwe-material-soft) 46%,var(--cv-lwe-material-ink) 58%,var(--cv-lwe-material-depth) 73%,var(--cv-lwe-material-soft) 89%,var(--cv-lwe-material-ink) 100%);background-size:240% 100%,100% 100%;background-position:var(--cv-lwe-material-shift,0%) 50%,0 0;-webkit-text-stroke:.2px color-mix(in srgb,var(--cv-lwe-material-depth) 65%,transparent);text-shadow:0 .025em .04em color-mix(in srgb,var(--cv-lwe-material-ink) 22%,transparent)}
.cv-lwe-material[data-cv-lwe-material=diamond],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=diamond],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=diamond]{background-image:linear-gradient(118deg,transparent 32%,var(--cv-lwe-material-soft) 47%,transparent 56%),repeating-conic-gradient(from 21deg at 45% 52%,var(--cv-lwe-material-soft) 0deg 27deg,var(--cv-lwe-material-ink) 28deg 54deg,var(--cv-lwe-material-depth) 55deg 72deg,var(--cv-lwe-material-ink) 73deg 105deg,var(--cv-lwe-material-soft) 106deg 135deg);background-size:240% 100%,.85em .78em;background-position:var(--cv-lwe-material-shift,0%) 50%,0 0;-webkit-text-stroke:.2px color-mix(in srgb,var(--cv-lwe-material-ink) 70%,transparent);text-shadow:0 0 .06em color-mix(in srgb,var(--cv-lwe-material-soft) 18%,transparent)}
.cv-lwe-material[data-cv-lwe-material=color],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=color],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=color]{background-image:linear-gradient(166deg,var(--cv-lwe-material-soft),var(--cv-lwe-material-ink) 40%,var(--cv-lwe-material-ink) 72%,var(--cv-lwe-material-depth));background-size:100% 100%;-webkit-text-stroke:.25px color-mix(in srgb,var(--cv-lwe-material-soft) 45%,transparent);text-shadow:0 .025em .05em color-mix(in srgb,var(--cv-lwe-material-depth) 35%,transparent)}
.cv-lwe-material[data-cv-lwe-material=love],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=love],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=love]{background-image:linear-gradient(160deg,var(--cv-lwe-material-soft),var(--cv-lwe-material-ink) 60%,var(--cv-lwe-material-soft));background-size:100% 100%;text-shadow:0 0 calc(.08em * var(--cv-lwe-material-pulse,.6)) color-mix(in srgb,var(--cv-lwe-material-ink) 42%,transparent);-webkit-text-stroke:.15px color-mix(in srgb,var(--cv-lwe-material-soft) 50%,transparent)}
.cv-lwe-material[data-cv-lwe-material=light],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=light],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=light]{background-image:linear-gradient(112deg,transparent 28%,var(--cv-lwe-material-soft) 47%,transparent 64%),linear-gradient(175deg,var(--cv-lwe-material-soft),color-mix(in srgb,var(--cv-lwe-material-soft) 83%,var(--cv-lwe-material-ink)) 62%,var(--cv-lwe-material-ink));background-size:260% 100%,100% 100%;background-position:var(--cv-lwe-material-shift,0%) 50%,0 0;text-shadow:0 0 calc(.11em * var(--cv-lwe-material-pulse,.6)) color-mix(in srgb,var(--cv-lwe-material-ink) 34%,transparent);-webkit-text-stroke:.12px color-mix(in srgb,var(--cv-lwe-material-soft) 65%,transparent)}
.cv-lwe-material[data-cv-lwe-material=cash],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=cash],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=cash]{background-image:linear-gradient(165deg,var(--cv-lwe-material-soft),var(--cv-lwe-material-ink) 52%,var(--cv-lwe-material-soft));background-size:100% 100%;text-shadow:0 .025em .045em color-mix(in srgb,var(--cv-lwe-material-depth) 28%,transparent);-webkit-text-stroke:.15px color-mix(in srgb,var(--cv-lwe-material-soft) 48%,transparent)}
.cv-lwe-material[data-cv-lwe-material=organic],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=organic],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=organic]{background-image:linear-gradient(165deg,var(--cv-lwe-material-soft),var(--cv-lwe-material-ink) 43%,var(--cv-lwe-material-depth) 72%,var(--cv-lwe-material-ink));background-size:100% 100%;-webkit-text-stroke:.25px color-mix(in srgb,var(--cv-lwe-material-soft) 63%,transparent);text-shadow:0 .025em .045em color-mix(in srgb,var(--cv-lwe-material-depth) 32%,transparent)}
.cv-lwe-material:is([data-cv-lwe-material=dawn],[data-cv-lwe-material=sunset],[data-cv-lwe-material=night]),.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material:is([data-cv-lwe-material=dawn],[data-cv-lwe-material=sunset],[data-cv-lwe-material=night]),.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material:is([data-cv-lwe-material=dawn],[data-cv-lwe-material=sunset],[data-cv-lwe-material=night]){background-image:linear-gradient(165deg,var(--cv-lwe-material-soft),var(--cv-lwe-material-ink) 60%,var(--cv-lwe-material-soft));background-size:100% 100%;-webkit-text-stroke:.12px color-mix(in srgb,var(--cv-lwe-material-soft) 55%,transparent);text-shadow:0 0 .06em color-mix(in srgb,var(--cv-lwe-material-ink) 20%,transparent)}
.cv-lwe-material[data-cv-lwe-material=blood],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=blood],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=blood]{background-image:linear-gradient(165deg,var(--cv-lwe-material-soft),var(--cv-lwe-material-ink) 36%,var(--cv-lwe-material-depth) 78%,var(--cv-lwe-material-ink));background-size:100% 100%;-webkit-text-stroke:.2px color-mix(in srgb,var(--cv-lwe-material-soft) 58%,transparent);text-shadow:0 .025em .035em color-mix(in srgb,var(--cv-lwe-material-depth) 30%,transparent)}
.cv-lwe-material[data-cv-lwe-material=water],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=water],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=water]{background-image:linear-gradient(113deg,transparent 30%,color-mix(in srgb,var(--cv-lwe-material-soft) 83%,transparent) 48%,transparent 66%),linear-gradient(178deg,var(--cv-lwe-material-soft),var(--cv-lwe-material-ink) 55%,var(--cv-lwe-material-depth) 88%);background-size:240% 100%,100% 100%;background-position:var(--cv-lwe-material-shift,0%) 50%,0 0;-webkit-text-stroke:.15px color-mix(in srgb,var(--cv-lwe-material-soft) 58%,transparent);text-shadow:0 .025em .045em color-mix(in srgb,var(--cv-lwe-material-ink) 21%,transparent)}
.cv-lwe-material[data-cv-lwe-material=hell],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=hell],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=hell]{background-image:linear-gradient(175deg,var(--cv-lwe-material-soft),var(--cv-lwe-material-ink) 38%,var(--cv-lwe-material-depth) 65%,var(--cv-lwe-material-ink));background-size:100% 100%;-webkit-text-stroke:.18px color-mix(in srgb,var(--cv-lwe-material-soft) 52%,transparent);text-shadow:0 .025em .05em color-mix(in srgb,var(--cv-lwe-material-ink) 28%,transparent)}
.cv-lwe-material[data-cv-lwe-material=heaven],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=heaven],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=heaven]{background-image:linear-gradient(112deg,transparent 27%,var(--cv-lwe-material-soft) 48%,transparent 66%),linear-gradient(172deg,var(--cv-lwe-material-soft),var(--cv-lwe-material-ink) 44%,var(--cv-lwe-material-depth) 71%,var(--cv-lwe-material-soft));background-size:260% 100%,100% 100%;background-position:var(--cv-lwe-material-shift,0%) 50%,0 0;-webkit-text-stroke:.12px color-mix(in srgb,var(--cv-lwe-material-soft) 70%,transparent);text-shadow:0 0 .08em color-mix(in srgb,var(--cv-lwe-material-soft) 24%,transparent)}
/* Clear water is a word-local glass/drop/ripple treatment. Marine words keep
   the layered sea above; both variants share the existing water preference. */
.cv-lwe-effect[data-effect=water][data-variant=clear] .cv-lwe-halo{inset:12% -2%;opacity:.22;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-soft) 16%,transparent),transparent 74%);filter:blur(4px)}
.cv-lwe-effect[data-effect=water][data-variant=clear] .cv-lwe-stroke{inset:55% -7% -5%;opacity:.7;animation:none;mask-image:none;-webkit-mask-image:none;filter:drop-shadow(0 1px 1px color-mix(in srgb,var(--cv-lwe-ink) 25%,transparent))}
.cv-lwe-effect[data-effect=water][data-variant=clear] .cv-lwe-vector path{fill:none;stroke:var(--cv-lwe-soft);stroke-width:.7;stroke-dasharray:none;transform-origin:50% 54%;animation:cvLweClearRipple 2.8s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-effect[data-effect=water][data-variant=clear] .cv-lwe-vector path:nth-child(2){animation-delay:calc(0s - var(--cv-lwe-age) - .28s)}
.cv-lwe-effect[data-effect=water][data-variant=clear] .cv-lwe-particle{top:-7%;width:calc(9px * var(--cv-lwe-size));height:calc(15px * var(--cv-lwe-size));filter:drop-shadow(0 1px 1px color-mix(in srgb,var(--cv-lwe-water-depth) 23%,transparent));animation:cvLweClearDrop 2.8s cubic-bezier(.3,.1,.6,.9) infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .64s)}
.cv-lwe-effect[data-effect=water][data-variant=clear] .cv-lwe-particle.cv-lwe-clear-hero{width:14px;height:22px}
@keyframes cvLweClearRipple{0%,100%{opacity:0;transform:scale(.45,.6)}28%{opacity:.7;transform:scale(.78,.85)}75%{opacity:.2;transform:scale(1.08,1.2)}}
@keyframes cvLweClearDrop{0%{opacity:0;transform:translate3d(0,-7px,0) scale(.7,.8)}22%{opacity:.82;transform:translate3d(0,2px,0) scale(.95,1)}76%{opacity:.72;transform:translate3d(1px,25px,0) scale(.83,1.1)}100%{opacity:0;transform:translate3d(2px,38px,0) scale(.35,.5)}}
.cv-lwe-material[data-cv-lwe-material=water][data-cv-lwe-variant=clear],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=water][data-cv-lwe-variant=clear],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=water][data-cv-lwe-variant=clear]{background-image:linear-gradient(112deg,transparent 27%,color-mix(in srgb,var(--cv-lwe-material-soft) 84%,transparent) 47%,transparent 65%),repeating-linear-gradient(168deg,var(--cv-lwe-material-soft) 0 .08em,var(--cv-lwe-material-ink) .2em .42em,var(--cv-lwe-material-soft) .55em,var(--cv-lwe-material-depth) .7em);background-size:260% 100%,100% 100%;background-position:var(--cv-lwe-material-shift,0%) 50%,0 0;-webkit-text-stroke:.15px color-mix(in srgb,var(--cv-lwe-material-soft) 70%,transparent);text-shadow:0 .02em .035em color-mix(in srgb,var(--cv-lwe-material-depth) 22%,transparent)}
.cv-lwe-effect[data-effect=bubble] .cv-lwe-halo{inset:13% -4%;opacity:.18;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-prism-a) 14%,transparent),transparent 72%)}
.cv-lwe-effect[data-effect=bubble] .cv-lwe-stroke{display:none}
.cv-lwe-effect[data-effect=bubble] .cv-lwe-particle{top:65%;width:calc(24px * var(--cv-lwe-size));height:calc(24px * var(--cv-lwe-size));border-radius:50%;background:none;filter:drop-shadow(0 1px 1px color-mix(in srgb,var(--cv-lwe-ink) 16%,transparent));animation:cvLweBubbleFloat 4.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .83s)}
.cv-lwe-effect[data-effect=bubble] .cv-lwe-particle.cv-lwe-bubble-hero{width:34px;height:34px}
.cv-lwe-bubble-sphere{width:100%;height:100%;overflow:visible}
.cv-lwe-bubble-reflection{fill:none;stroke:var(--cv-lwe-soft);stroke-width:1.1;stroke-linecap:round}
@keyframes cvLweBubbleFloat{0%{opacity:0;transform:translate3d(-3px,6px,0) scale(.78,.83) rotate(-6deg)}22%{opacity:.84;transform:translate3d(2px,-10px,0) scale(.97,1.02) rotate(3deg)}66%{opacity:.72;transform:translate3d(-4px,-35px,0) scale(1.04,.98) rotate(-3deg)}100%{opacity:0;transform:translate3d(4px,-56px,0) scale(.94,1.03) rotate(5deg)}}
.cv-lwe-effect[data-effect=time] .cv-lwe-halo{opacity:.14}
.cv-lwe-effect[data-effect=time] .cv-lwe-stroke{inset:auto;right:-17px;top:-24px;width:44px;height:44px;border-radius:0;background:none;opacity:.9;filter:drop-shadow(0 1px 2px color-mix(in srgb,var(--cv-lwe-time-depth) 28%,transparent))}
.cv-lwe-clock{width:100%;height:100%;overflow:visible}
.cv-lwe-clock-gear{fill:color-mix(in srgb,var(--cv-lwe-ink) 18%,transparent);stroke:var(--cv-lwe-ink);stroke-width:.65;transform-origin:32px 32px;animation:cvLweClockGear 28s linear infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-clock-dial{fill:color-mix(in srgb,var(--cv-lwe-soft) 5%,transparent);stroke:var(--cv-lwe-soft);stroke-width:.9}
.cv-lwe-clock-tick{stroke:var(--cv-lwe-soft);stroke-width:.85;stroke-linecap:round;opacity:.8}
.cv-lwe-clock-hand{fill:none;stroke:var(--cv-lwe-soft);stroke-linecap:round;transform-origin:32px 32px}
.cv-lwe-clock-hour{stroke-width:2.1;animation:cvLweClockHour 43200s linear infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-clock-minute{stroke-width:1.5;animation:cvLweClockMinute 3600s linear infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-clock-second{stroke:var(--cv-lwe-ink);stroke-width:.8;animation:cvLweClockSecond 60s linear infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age))}
.cv-lwe-clock-pivot{fill:var(--cv-lwe-soft)}
.cv-lwe-effect[data-effect=time] .cv-lwe-particle{top:8%;width:1px;height:7px;border-radius:0;background:linear-gradient(transparent,var(--cv-lwe-soft),transparent);animation:cvLweTimeIndex 3.6s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .71s)}
@keyframes cvLweClockGear{from{transform:rotate(0deg)}to{transform:rotate(360deg)}}
@keyframes cvLweClockHour{from{transform:rotate(-60deg)}to{transform:rotate(300deg)}}
@keyframes cvLweClockMinute{from{transform:rotate(58deg)}to{transform:rotate(418deg)}}
@keyframes cvLweClockSecond{from{transform:rotate(0deg)}to{transform:rotate(360deg)}}
@keyframes cvLweTimeIndex{0%,100%{opacity:.1;transform:translate3d(0,2px,0) scaleY(.65)}50%{opacity:.58;transform:translate3d(0,-2px,0) scaleY(1)}}
.cv-lwe-material[data-cv-lwe-material=bubble],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=bubble],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=bubble]{background-image:linear-gradient(112deg,transparent 30%,var(--cv-lwe-material-soft) 48%,transparent 65%),linear-gradient(170deg,var(--cv-lwe-material-soft),var(--cv-lwe-material-prism-a) 32%,var(--cv-lwe-material-ink) 53%,var(--cv-lwe-material-prism-b) 72%,var(--cv-lwe-material-soft));background-size:260% 100%,100% 100%;background-position:var(--cv-lwe-material-shift,0%) 50%,0 0;-webkit-text-stroke:.14px color-mix(in srgb,var(--cv-lwe-material-soft) 68%,transparent);text-shadow:0 .02em .04em color-mix(in srgb,var(--cv-lwe-material-depth) 18%,transparent)}
.cv-lwe-material[data-cv-lwe-material=time],.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .line [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=time],.cv-al-root .cv-al-copy[data-lyric-active=true] [data-cv-lwe-material].cv-lwe-material[data-cv-lwe-material=time]{background-image:linear-gradient(112deg,transparent 29%,var(--cv-lwe-material-soft) 47%,transparent 64%),linear-gradient(176deg,var(--cv-lwe-material-soft),var(--cv-lwe-material-ink) 30%,var(--cv-lwe-material-depth) 52%,var(--cv-lwe-material-soft) 67%,var(--cv-lwe-material-ink));background-size:260% 100%,100% 100%;background-position:var(--cv-lwe-material-shift,0%) 50%,0 0;-webkit-text-stroke:.12px color-mix(in srgb,var(--cv-lwe-material-soft) 65%,transparent);text-shadow:0 .02em .04em color-mix(in srgb,var(--cv-lwe-material-depth) 22%,transparent)}
/* Chosen Scène instrumentale. Only the miniature is drawn: native lyric
   glyphs, progressive fill, typography and Spicy transforms stay untouched. */
.cv-lwe-effect[data-effect=instrument] .cv-lwe-halo{inset:20% -5% 0;opacity:.22;background:radial-gradient(ellipse,color-mix(in srgb,var(--cv-lwe-ink) 13%,transparent),transparent 72%)}
.cv-lwe-effect[data-effect=instrument] .cv-lwe-instrument-scene{inset:auto;left:var(--cv-lwe-scene-left);top:var(--cv-lwe-scene-top);width:var(--cv-lwe-scene-width);height:var(--cv-lwe-scene-height);opacity:1;border-radius:0;background:none;filter:drop-shadow(0 3px 5px color-mix(in srgb,var(--cv-lwe-ink) 11%,transparent));overflow:clip}
.cv-lwe-instrument-scene>i{position:absolute;display:block;box-sizing:border-box;font-style:normal}
.cv-lwe-stage-key{left:calc(var(--cv-lwe-i) * 12.5%);top:0;width:11.4%;height:90%;border-radius:1px 1px 3px 3px;background:linear-gradient(var(--cv-lwe-soft),color-mix(in srgb,var(--cv-lwe-soft) 70%,var(--cv-lwe-stage-muted)));transform-origin:50% 0;animation:cvLweStageKey 2.6s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-instrument-age) - var(--cv-lwe-i) * .24s)}
.cv-lwe-stage-key[data-black=true]::after{content:'';position:absolute;height:60%;width:44%;top:0;right:-24%;z-index:1;border-radius:0 0 2px 2px;background:linear-gradient(var(--cv-lwe-stage-line),var(--cv-lwe-stage-bg));box-shadow:0 2px 2px color-mix(in srgb,var(--cv-lwe-stage-bg) 80%,transparent)}
.cv-lwe-stage-neck{left:1%;right:1%;top:3%;bottom:13%;border-radius:2px;border:1px solid color-mix(in srgb,var(--cv-lwe-ink) 22%,transparent);background:linear-gradient(180deg,color-mix(in srgb,var(--cv-lwe-ink) 6%,transparent),color-mix(in srgb,var(--cv-lwe-stage-bg) 55%,transparent),color-mix(in srgb,var(--cv-lwe-ink) 8%,transparent))}
.cv-lwe-stage-string{left:1%;right:1%;top:calc(10% + var(--cv-lwe-i) * 13%);height:1px;background:linear-gradient(90deg,transparent,var(--cv-lwe-ink),var(--cv-lwe-soft),var(--cv-lwe-ink),transparent);animation:cvLweStageString .34s linear infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-age) - var(--cv-lwe-i) * .027s)}
.cv-lwe-stage-fret{top:3%;bottom:13%;width:1px;left:calc(15% + var(--cv-lwe-i) * 17%);background:color-mix(in srgb,var(--cv-lwe-ink) 23%,transparent)}
.cv-lwe-effect[data-variant=violin] .cv-lwe-stage-string{top:calc(22% + var(--cv-lwe-i) * 17%)}
.cv-lwe-stage-bow{width:82%;height:clamp(2px,9%,5px);top:42%;left:9%;border-radius:3px;background:linear-gradient(180deg,var(--cv-lwe-stage-bow),var(--cv-lwe-stage-line));box-shadow:0 1px 1px color-mix(in srgb,var(--cv-lwe-stage-bg) 65%,transparent);transform-origin:50% 50%;animation:cvLweStageBow 3.2s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-instrument-age))}
.cv-lwe-stage-shell{top:17%;left:13%;width:74%;height:78%;border:1px solid color-mix(in srgb,var(--cv-lwe-ink) 40%,var(--cv-lwe-stage-line));border-radius:12% 12% 48% 48%;background:linear-gradient(90deg,var(--cv-lwe-stage-bg),color-mix(in srgb,var(--cv-lwe-ink) 22%,var(--cv-lwe-stage-bg)) 32%,var(--cv-lwe-stage-bg) 76%);box-shadow:inset 0 -2px 2px color-mix(in srgb,var(--cv-lwe-ink) 14%,transparent)}
.cv-lwe-stage-drum{top:1%;left:13%;width:74%;height:77%;border:1px solid color-mix(in srgb,var(--cv-lwe-ink) 65%,var(--cv-lwe-stage-line));border-radius:50%;background:radial-gradient(ellipse at 50% 40%,color-mix(in srgb,var(--cv-lwe-soft) 16%,var(--cv-lwe-stage-bg)),var(--cv-lwe-stage-bg));box-shadow:0 1px 1px color-mix(in srgb,var(--cv-lwe-ink) 20%,transparent)}
.cv-lwe-stage-drum::before,.cv-lwe-stage-drum::after{content:'';position:absolute;inset:14% 17%;border:1px solid var(--cv-lwe-ink);border-radius:50%;opacity:0;animation:cvLweStageDrum 1.8s ease-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-instrument-age))}
.cv-lwe-stage-drum::after{animation-delay:calc(0s - var(--cv-lwe-instrument-age) - .9s)}
.cv-lwe-stage-stick{left:14%;top:15%;width:48%;height:clamp(2px,7%,4px);border-radius:3px;background:linear-gradient(90deg,var(--cv-lwe-stage-bow),var(--cv-lwe-soft));transform-origin:left;animation:cvLweStageStick 1.8s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-instrument-age))}
.cv-lwe-stage-stick:last-child{left:41%;transform-origin:right;animation-delay:calc(0s - var(--cv-lwe-instrument-age) - .9s)}
@keyframes cvLweStageKey{0%,28%,100%{transform:perspective(120px) rotateX(0deg);background:linear-gradient(var(--cv-lwe-soft),color-mix(in srgb,var(--cv-lwe-soft) 70%,var(--cv-lwe-stage-muted)))}42%,58%{transform:perspective(120px) rotateX(-13deg);background:linear-gradient(var(--cv-lwe-ink),var(--cv-lwe-soft))}}
@keyframes cvLweStageString{0%,100%{transform:translateY(-.8px);opacity:.65}50%{transform:translateY(.8px);opacity:1}}
@keyframes cvLweStageBow{0%,100%{transform:translateX(-9%) rotate(-13deg)}50%{transform:translateX(9%) rotate(-10deg)}}
@keyframes cvLweStageDrum{0%{opacity:.7;transform:scale(.12)}85%,100%{opacity:0;transform:scale(1.18)}}
@keyframes cvLweStageStick{0%,100%{transform:rotate(-14deg)}22%,30%{transform:rotate(14deg)}48%{transform:rotate(-11deg)}}
.cv-lwe-effect:is([data-effect=gold],[data-effect=diamond]) .cv-lwe-stroke{display:none}
.cv-lwe-effect:is([data-effect=gold],[data-effect=diamond]) .cv-lwe-halo{opacity:.28}
.cv-lwe-effect:is([data-effect=gold],[data-effect=diamond]) .cv-lwe-particle{top:calc(12% + var(--cv-lwe-i) * 13%);width:calc(8px * var(--cv-lwe-size));height:calc(8px * var(--cv-lwe-size));border-radius:0;background:radial-gradient(ellipse,var(--cv-lwe-soft),transparent 65%);animation:cvLweMaterialSpark 1.35s ease-in-out infinite;animation-play-state:paused;animation-delay:calc(0s - var(--cv-lwe-instrument-age,var(--cv-lwe-age)) - var(--cv-lwe-i) * .23s)}
.cv-lwe-effect:is([data-effect=gold],[data-effect=diamond]) .cv-lwe-particle::before,.cv-lwe-effect:is([data-effect=gold],[data-effect=diamond]) .cv-lwe-particle::after{content:'';position:absolute;inset:44% -14%;background:linear-gradient(90deg,transparent,var(--cv-lwe-soft),transparent)}
.cv-lwe-effect:is([data-effect=gold],[data-effect=diamond]) .cv-lwe-particle::after{transform:rotate(90deg)}
@keyframes cvLweMaterialSpark{0%,100%{opacity:0;transform:translate3d(0,2px,0) scale(.1) rotate(-12deg)}40%{opacity:.9;transform:translate3d(1px,-3px,0) scale(1.1) rotate(12deg)}70%{opacity:.25;transform:translate3d(2px,-4px,0) scale(.35) rotate(24deg)}}
`;
  global.CvLyricWordEffects=Object.freeze({mount,detect,normalizeOptions,categories,css:()=>CSS,limits:Object.freeze({active:MAX_ACTIVE,particles:MAX_ACTIVE*6,candidates:MAX_CANDIDATES})});
})(window);
