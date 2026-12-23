/* Interprétation visuelle FR/EN : durée, écriture et contexte des vrais repères.
   L'horloge et les voix restent celles de CvAnimatedLyrics. Aucun minuteur propre. */
(function (global) {
  'use strict';
  const clamp = (v,a,b) => Math.max(a,Math.min(b,v));
  const finite = Number.isFinite;
  const fold = value => String(value || '').normalize('NFD').replace(/\p{M}/gu,'').toLowerCase();
  const lexicon = new Map();
  for (const [kind,words] of [
    ['echo','echo echoes echoing echoe echos repete repetes repetent repeter repetition again encore'],
    ['whisper','whisper whispers whispering whispered hush chuchote chuchotes chuchotent chuchoter murmure murmures murmurent murmurer doucement softly'],
    ['rush','run runs running ran rush rushing race racing sprint sprinting hurry hurrying fast faster vite rapide rapides accelere accelerer cours court courir courons fonce foncer'],
    ['impact','shout shouts shouting scream screams screaming yell yelling crie cries crier crions hurle hurles hurler hurlons'],
    ['slow','slow slower slowly lent lente lents lentes lentement ralentis ralentir ralentit'],
    ['rise','rise rises rising ascend ascending soar soaring fly flying float floating flotte flotter flottant monte monter montons eleve elever envole envoler'],
    ['fall','fall falls falling fallen drop dropping descend descending tombe tombes tombent tomber chute chutes chuter descends descendre'],
    ['broken','broken break breaking shattered shatter cracked fractured brise brisee brises brisees casse cassee casses cassees fissure fissuree eclats'],
    ['destruction','destroy destroys destroyed destroying destruction detruire detruis detruit detruite detruits detruites detruisent detruisez detruisons detruisant demolition demolish demolishes demolished demolishing aneantir aneanti aneantie aneantis aneanties pulveriser pulverise pulverisee pulverises pulverisees'],
    ['death','die dies died dying dead death deaths demise perish perished perishing mourir meurs meurt meurent mourons mourez mourant mourante mourants mourantes mort morte morts mortes deces decede decedee decedes decedees funerailles funeral funerals cercueil cercueils'],
    ['fatal','kill kills killed killing killer killers murder murders murdered murdering murderer murderers tuer tue tues tuent tuons tuez tuee tuees tuaient tuait tueur tueuse tueurs tueuses meurtre meurtres meurtrier meurtriere meurtriers meurtrieres assassiner assassine assassinee assassines assassinees assassinat assassinats homicide homicides abattre abattu abattue abattus abattues'],
    ['latex','latex rubber caoutchouc elastique elastiques elastic'],
    ['weed','weed weeds cannabis marijuana marihuana ganja beuh beu zeb kush haschich haschisch hashish herbe joint joints blunt blunts spliff spliffs'],
    ['scar','batard batarde batards batardes battard battarde battards battardes bastard bastards connard connarde connards connardes enculer encule enculee encules enculees fuck fucked fucking fucker fuckers motherfucker motherfuckers'],
    ['jab','con conne cons connes debile debiles abruti abrutie abrutis abruties idiot idiots asshole assholes dumbass dumbasses'],
    ['venom','pute putes putain putains salope salopes salaud salauds garce garces bitch bitches whore whores slut sluts'],
    ['sky','sky skies ciel cieux cloud clouds nuage nuages nuageux nuageuse'],
    ['firework','firework fireworks artifice artifices pyrotechnic pyrotechnics pyrotechnique pyrotechniques'],
    ['alien','alien aliens extraterrestrial extraterrestrials extraterrestre extraterrestres ovni ovnis ufo ufos martian martians martien martienne martiens martiennes spaceship spaceships spacecraft saucer saucers vaisseau vaisseaux soucoupe soucoupes'],
    ['galaxy','galaxy galaxies galaxie nebula nebulae nebuleuse nebuleuses cosmos cosmic cosmique cosmiques interstellar interstellaire interstellaires'],
    ['meteor','meteor meteors meteore meteores meteorite meteorites comet comets comete cometes asteroid asteroids asteroide asteroides'],
    ['aurora','aurora auroras aurore aurores borealis australis boreale boreales australe australes'],
    ['portal','portal portals portail portails vortex wormhole wormholes hyperspace hyperespace teleport teleportation teleporte teleportee'],
    ['dream','dream dreams dreaming dreamer rever reve reves revent songe songes songer illusion illusions imagine imaginer'],
    ['magic','magic magical magically magician magicians sorcery sorcerer sorceress witch witches witchcraft spell spells enchanted enchanting enchantment bewitch bewitched magie magique magiques magiquement magicien magicienne magiciens magiciennes sorcier sorciere sorciers sorcieres sorcellerie sort sorts sortilege sortileges enchante enchantee enchantes enchantees enchantement enchantements ensorcele ensorcelee ensorceler'],
    ['kiss','kiss kisses kissed kissing smooch smooches smooched smooching bisou bisous bise bises baiser baisers embrasse embrasses embrassent embrasser embrassee embrassees embrassons'],
    ['victim','victim victims victimized victimised victimization victimisation victime victimes victimise victimisee victimises victimisees victimiser proie proies martyr martyre martyrs martyres'],
    ['supernatural','supernatural supernaturally paranormal haunted haunting ghost ghosts ghostly phantom phantoms spectral poltergeist surnaturel surnaturelle surnaturels surnaturelles paranormal paranormale paranormaux fantome fantomes fantomatique fantomatiques spectre spectres revenant revenante revenants revenantes hante hantee hantes hantees hantise'],
    ['lucky','lucky luck luckier luckiest fortunate fortunately fortunate blessed blessing blessings unlucky unlucky misfortune chance chanceux chanceuse chanceuses malchance malchanceux malchanceuse veine fortune bonheur'],
    ['vibrate','vibrate vibrates vibrating vibrated vibration vibrations vibrer vibre vibres vibrent vibrant vibrante vibrants vibrantes frisson frissons frissonne frissonner shiver shivers shivering tremble trembles trembling trembler tremblant tremblante'],
    ['broke','broke bankrupt bankruptcy penniless cashless skint destitute impoverished poverty poor fauche fauchee fauches fauchees pauvre pauvres pauvrete ruine ruinee ruines ruinees deche dechard decharde dechards dechardes'],
    ['sleep','sleep sleeps sleeping sleepy asleep sleepless slumber slumbers slumbering doze dozes dozing drowsy drowsiness snooze snoozing bedtime sommeil somnolence somnole somnoler somnolent somnolente dors dort dorment dormons dormez dormir dormais dormait dormaient dormant dormante endormi endormie endormis endormies endormir sieste siestes insomnie insomniaque'],
    ['stop','stop stops stopped stopping still silence silent silencieux silencieuse arret arrete arretez arreter immobile fige figee']
  ]) for (const word of words.split(' ')) lexicon.set(word,kind);
  const palettes={broken:['#b7d5e6','#f5fbff','#53657e'],weed:['#78b990','#d6f5db','#264c3c'],scar:['#df6a56','#ffe3bc','#873940'],jab:['#f0ad6f','#fff0d1','#8f4c39'],venom:['#d992be','#fbe0f1','#674b78'],sky:['#8bc8ed','#f0faff','#355f91'],firework:['#f2b16f','#fff2cf','#9c597d'],alien:['#8bd9b8','#e9fff8','#365c6d'],galaxy:['#ac9eea','#faf1df','#4c5c9a'],meteor:['#eead7e','#fdf3dd','#6788a4'],aurora:['#7cdbbf','#dcfff0','#6c66a2'],portal:['#b29fe8','#edf6ff','#535b8e']};
  Object.assign(palettes,{destruction:['#c3cedb','#fff2df','#43434f'],death:['#a3aeb9','#e6edf0','#3c4658'],fatal:['#b94c60','#ffd6cd','#401b30'],latex:['#69768d','#f7f9ff','#070b13']});
  Object.assign(palettes,{magic:['#c6a2ef','#fff0c5','#755695'],kiss:['#e891aa','#ffe1df','#873b61'],victim:['#a6bfda','#e7eff7','#536b89'],supernatural:['#b5bbdf','#e6f6ef','#526388'],lucky:['#a2ce99','#f7e4a8','#537951'],vibrate:['#8bd4d7','#e2f8ef','#427a92'],broke:['#b4ad9d','#eee3cb','#75624d'],sleep:['#a1b7d9','#e9eaf5','#566888']});
  const semanticModes=new Set(['magic','kiss','victim','supernatural','lucky','vibrate','broke','sleep']);
  // Matières contextuelles : aucune déduction temporelle, seulement le sens du texte.
  const meanings={
    flowers:['#e5a4b8','#fff0db','#657b55','flower flowers floral blossom blossoms bloom blooms bouquet bouquets fleur fleurs fleuri fleurie petale petales'],
    tobacco:['#cab8a3','#f4e8d9','#6b6663','cigarette cigarettes cigaret cigare cigares cigar cigars tobacco tabac clope clopes nicotine'],
    social:['#c8b0e1','#f1e8fa','#666681','snapchat instagram insta tiktok youtube facebook twitter whatsapp messenger snapchatting snapchats'],
    powder:['#bec3d2','#f0f0ef','#737786','cocaine cocaina coke crack coc meth heroine ecstasy ketamine'],
    soda:['#dc8c78','#fff0da','#914f42','cola coca soda sodas coca-cola'],
    joy:['#edc574','#fff0c0','#ad7954','fun funny happy happiness joyful joy cheerful delight delighted laugh laughs laughing rire ris rit rient rigole rigoles rigoler joie joyeux joyeuse heureux heureuse heureux bonheur amuse amuser amusant amusante plaisir'],
    sad:['#94aecb','#dce5f0','#596886','sad sadness sadly sorrow sorrowful unhappy grief grieving triste tristes tristesse chagrin peine deprime deprimee depressed depression melancholie melancolie melancolique pleure pleures pleurer crying cry cries tears larmes larme'],
    anger:['#d49277','#ffe2c5','#854c49','angry anger furious furious rage raging colere furieux furieuse enerve enervee rageux rageuse'],
    fear:['#b2a6c2','#eee7eb','#655d76','fear fears afraid scared frightened terrified terror peur peurs effraye effrayee terreur terrifie terrifiee angoisse anxieux anxieuse anxiety anxious'],
    lonely:['#a4afc5','#e1e6ed','#626575','lonely loneliness alone solitude seul seule seuls seules abandonne abandonnee abandoned'],
    peace:['#9ebfb0','#e8efe4','#617b75','peace peaceful calmly calm calme calmes calme apaisement apaise apaisee serenite serein sereine paisible paix'],
    hope:['#becb9a','#f5ebc6','#7c8b6e','hope hopes hopeful hoping espoir espoirs espere esperes esperent esperer esperance confiance confiant confiante'],
    jealousy:['#a6bc92','#e8edcd','#718170','jealous jealousy envious envy envieux envieuse jaloux jalouse jalousie'],
    shame:['#c0a5ab','#f1e0dc','#8a6d7f','shame ashamed guilt guilty regret regrets regrette regretter honte honteux honteuse coupable culpabilite'],
    nostalgia:['#c9b59e','#f5e7ce','#8c7d7b','nostalgia nostalgic nostalgie nostalgique souvenir souvenirs reminisce reminiscing'],
    monster:['#a8b098','#ebe7cb','#646578','monster monsters monstrous monstrosity beast beasts monstre monstres monstrueux monstrueuse monstrueuses creature creatures ogre ogres ogresse ogresses bete betes'],
    heartbeat:['#cc9baf','#f3dce2','#866c7e','heartbeat heartbeats pulsation pulsations palpite palpites palpitent palpiter palpitations'],
    vision:['#a6c4ce','#edf2e8','#728696','see sees seeing seen look looks looking voir vois voit voient voyais voyait vu vue vus vues regarde regardes regardent regarder regard regards yeux eyes eye vision sight'],
    divine:['#d6c49a','#fff2d1','#97918c','god gods goddess goddesses dieu dieux deesse deesses divin divine divins divines divinite divinites divinity deity deities'],
    call:['#a3c1bc','#eaf2df','#6b898d','call calls called calling appel appels appelle appelles appellent appeler appele appelee appeles appelees appelais appelait phone telephone telephoner ring rings ringing sonne sonnes sonnent sonner'],
    wait:['#c0b59e','#eee8d4','#898379','wait waits waited waiting await awaits awaited awaiting attendre attends attend attendent attendons attendez attendais attendait attente attentes patiente patientes patientent patienter patience'],
    spin:['#b0becd','#e9eee4','#73859a','spin spins spinning spun rotation rotations rotate rotates rotating tourne tournes tournent tourner tournoie tournoient tournoyer tournoyant tournoyante tourbillon tourbillons'],
    round:['#cbbd9d','#f5ead3','#8f8b7c','round rounds rond ronde ronds rondes circle circles circular cercle cercles circulaire circulaires autour around'],
    betrayal:['#ce9ba6','#f2dce1','#775574','cheat cheats cheated cheating betray betrays betrayed betraying betrayal infidelity unfaithful infidele infideles infidelite trahi trahie trahis trahies trahir trahison trompe trompee trompes trompees tromper'],
    loud:['#b8d6d1','#f2f4de','#658a94','loud louder loudest loudly assourdissant assourdissante bruyant bruyante bruyants bruyantes vacarme'],
    desire:['#c590aa','#f4dfe1','#7b556a','desire desires passion passionate desir desirs desirant desirante baise baises baisent baiser baisons baisait'],
    leaf:['#95b07c','#dce8ba','#5b7254','leaf leaves foliage feuillage feuillages feuille feuilles'],
    paper:['#d3c3a8','#fbf0dc','#9a886f','paper papers papier papiers page pages'],
    mystery:['#b1a5c7','#ede5ed','#615a7b','mystery mysteries mysterious mysteriously mystere mysteres mysterieux mysterieuse mysterieuses enigme enigmes enigmatique enigma secret secrets secrete secretes'],
    precious:['#ddc391','#fff0c5','#94816a','precious priceless treasure treasures treasured precieux precieuse precieuses tresor tresors'],
    life:['#b9c99e','#f6e6be','#698477','life lives living alive vie vies vivant vivante vivants vivantes vivre vivons vis vit renaître renaitre rebirth'],
    wasted:['#c1b49d','#f0e6d3','#7e7772',''],
    investment:['#b0c9a4','#e9edd3','#6e8775','invest invests invested investing investment investments investir investis investit investissons investissement investissements invertir']
  };
  for(const [mode,[ink,soft,depth,words]] of Object.entries(meanings)){
    palettes[mode]=[ink,soft,depth];semanticModes.add(mode);
    for(const word of words.split(' ').filter(Boolean))if(!lexicon.has(word))lexicon.set(word,mode);
  }
  lexicon.set('fuckin','scar');lexicon.set('hoe','venom');lexicon.set('hoes','venom');
  lexicon.set('price','investment');lexicon.set('prices','investment');lexicon.set('prize','precious');
  const cinemaModes=new Set(['destruction','death','fatal','latex']);
  const scenes=new Set(['sky','firework','alien','galaxy','meteor','aurora','portal']);
  const particleCounts={weed:7,sky:6,firework:36,alien:7,galaxy:12,meteor:6,aurora:6,portal:12,magic:8,kiss:3,victim:4,supernatural:5,lucky:4,vibrate:4,broke:4,sleep:4};
  for(const mode of Object.keys(meanings))particleCounts[mode]=4;
  const skyPalettes={night:['#9bafe4','#ecf4ff','#424f83'],dusk:['#eab69c','#fff0d4','#796393']};
  const socialPalettes={snapchat:['#e0ce79','#fff8ce','#92845b'],instagram:['#d4a4bf','#f7e0c3','#9a6c99'],tiktok:['#88c8c6','#f5d5dd','#7e6d87'],youtube:['#d59891','#ffe7df','#9b6468'],message:['#b0c4ba','#edf3e6','#6e8b7f']};
  let craftSerial=0;

  function describe(target) {
    const text = String(target.text || ''), context = String(target.context || text);
    const raw = fold(text), token = raw.replace(/^[^\p{L}]+|[^\p{L}]+$/gu,'').split(/['’]/).at(-1);
    const phrase = target.kind === 'phrase', duration = target.end - target.t;
    let mode = lexicon.get(token) || null;
    if (mode === 'rush' && /\bfast\s+asleep\b/u.test(fold(context))) mode = null;
    if (mode === 'fall' && /\b(?:fall\s+(?:in\s+love|season)|(?:last|next|this|every)\s+fall)\b/u.test(fold(context))) mode = null;
    const left=fold(context.slice(0,Math.max(0,target.contextOffset || 0))),right=fold(context.slice((target.contextOffset || 0)+text.length));
    const nearby=left.slice(-85)+' '+raw+' '+right.slice(0,85);
    if(['heart','hearts','coeur','coeurs','bat','bats','battent','beat','beats','beating','battement','battements'].includes(token)&&/\b(?:heart\s+(?:beat|beats|beating)|(?:coeur|coeurs)\s+(?:qui\s+)?(?:bat|bats|battent)|(?:beat|beats|beating|battement|battements)\s+(?:of\s+(?:my|your|the|our)|de\s+(?:mon|ton|son|notre|votre)|du)\s+(?:heart|coeur))\b/u.test(nearby))mode='heartbeat';
    if(mode==='monster'&&['bete','betes'].includes(token)&&!(/\b(?:monstre|monstres|creature|creatures|sauvage|sauvages|feroce|feroces|bestial|bestiale|fauve|griffes|crocs|beast)\b/u.test(nearby)||/\b(?:la|une|les|des|ma|ta|sa)\s+$/u.test(left)))mode=null;
    if(mode==='vision'&&(/\b(?:you\s+see|tu\s+vois)\s+(?:what\s+i\s+mean|ce\s+que\s+je\s+veux\s+dire)\b/u.test(nearby)||/^\s+(?:you\s+(?:later|soon|tomorrow)|to\s+it|forward\s+to|up\s+(?:the|a)\s+word)\b/u.test(right)||['vu','vue'].includes(token)&&/\b(?:au|en)\s+$/u.test(left)||['look','looks'].includes(token)&&/^\s+(?:like|as\s+if)\b/u.test(right)))mode=null;
    if(mode==='call'&&['ring','rings'].includes(token)&&(/\b(?:diamond|diamonds|gold|silver|wedding|engagement|finger|bague|diamant|anneau|or|doigt|mariage|boxe|boxing)\b/u.test(nearby)||/^\s+(?:of\s+fire|road|roads)\b/u.test(right)))mode=null;
    if(mode==='call'&&/^appel/u.test(token)&&/\b(?:cour|tribunal|justice|jugement|judiciaire|verdict)\b/u.test(nearby))mode=null;
    if(mode==='call'&&['sonne','sonnes','sonnent','sonner'].includes(token)&&/^\s+(?:faux|juste)\b/u.test(right))mode=null;
    if(mode==='spin'&&/^tourn/u.test(token)&&(/^\s+(?:la|une|cette)\s+page\b/u.test(right)||/^\s+(?:un|le|ce)\s+film\b/u.test(right)))mode=null;
    if(mode==='round'){
      const orbit=/\b(?:round\s+and\s+round|spin\w*|rotat\w*|tourne\w*|soleil|sun|planet\w*|planete\w*|orbit\w*|lune|moon|earth|terre|monde|world|cercle|circle|rond)\b/u.test(left.slice(-55)+' '+right.slice(0,55));
      if(['round','rounds'].includes(token)&&/^\s+(?:\d|one|two|three|four|five|six|seven|eight|nine|ten|number|numbers|trip|trips|of\s+(?:drinks|shots|applause))\b/u.test(right))mode=null;
      else if(['around','autour'].includes(token)&&!orbit)mode=null;
      else if(['round','rounds'].includes(token)&&/\b(?:boxe|boxing|fight|golf|game|games|match|matches|jeu|jeux|manche|manches)\b/u.test(nearby)&&!orbit)mode=null;
      else if(/\b(?:round\s+and\s+round|tourne\w*|spin\w*|rotat\w*)\b/u.test(nearby))mode='spin';
    }
    // Un mot ambigu reste discret quand la phrase ne permet pas de trancher.
    if(['coke','coca','coca-cola'].includes(token)){
      const beverage=/\b(?:cola|coca|soda|sodas|canette|canettes|bottle|bottles|bouteille|drink|drinks|bois|boire|boisson|boissons|verre|glacons?|ice|fanta|pepsi|sprite|rum|rhum|whisk(?:y|ey)|jack\s+daniels?)\b/u.test(nearby.replace(/\bcoke\b/gu,''));
      const drug=/\b(?:cocaine|drogue|drogues|drug|drugs|dealer|dealers|sniff\w*|snort\w*|ligne|lignes|line|lines|powder|poudre|gramme|grammes|grams?|rail|rails|dope|cooked|crack|nose|nez)\b/u.test(nearby.replace(/\bcoke\b/gu,''));
      mode=drug&&!beverage?'powder':beverage&&!drug?'soda':null;
    }
    if(['leaf','leaves','feuille','feuilles'].includes(token)){
      const plant=/\b(?:tree|trees|arbre|arbres|branche|branches|forest|foret|automne|autumn|fall|vent|wind|verte?s?|green|jardin|garden|chene|oak|racine|nature)\b/u.test(nearby);
      const sheet=/\b(?:paper|papier|papiers|page|pages|cahier|cahiers|ecris|ecrire|ecriture|write|writing|pen|pencil|stylo|crayon|lettre|letter|blanche|blanc|notebook|dessin|draw)\b/u.test(nearby);
      mode=plant&&!sheet?'leaf':sheet&&!plant?'paper':null;
      if(token==='leaves'&&/\b(?:he|she|it|train|bus)\s+$/u.test(left))mode=null;
    }
    if(['hoe','hoes'].includes(token)&&/\b(?:garden|gardening|tool|tools|soil|terre|jardin|outil|outils|biner|bine)\b/u.test(nearby))mode=null;
    if(['trompe','trompee','trompes','trompees','tromper','cheat','cheats','cheated','cheating'].includes(token)){
      const relationship=/\b(?:love|lover|lovers|girlfriend|boyfriend|wife|husband|married|amour|couple|femme|mari|copain|copine|fidele|infidele|avec\s+(?:un|une|lui|elle)|on\s+(?:me|you|her|him|us)|(?:me|te|tu|il|elle|m['’]a|t['’]a))\b/u.test(nearby);
      if(!relationship||/\b(?:exam|exams|test|tests|game|games|jeu|jeux|cartes|elephant|d['’]elephant)\b/u.test(nearby)||/^\s+(?:de\s+(?:route|chemin|numero)|sur\s+(?:le|la|les)|l['’]oeil)\b/u.test(right)||/\b(?:je\s+me|tu\s+te|il\s+se|elle\s+se)\s+$/u.test(left))mode=null;
    }
    if(['baiser','baise','baises','baisent','baisons','baisait'].includes(token)){
      const insult=/\b(?:va|vas|allez|faire|fais|fait|nique)\s+(?:(?:te|me|se|vous)\s+)?$/u.test(left)||/^\s+(?:ta|sa|ma|leur)\s+mere\b/u.test(right);
      const tender=/\b(?:un|une|le|les|des|doux|tendre|dernier|premier|mes|tes|ses)\s+$/u.test(left)||/^\s+(?:tendre|doux|sur\s+(?:tes|mes|ses|les)|de\s+(?:toi|nous))\b/u.test(right);
      mode=insult?'scar':tender?'kiss':'desire';
    }
    if(['nique','niquer','niquent','niques'].includes(token))mode='scar';
    if(/^defonc(?:e|ee|es|ees|er|ons|ent)$/u.test(token))mode=/\b(?:drogue|weed|beuh|cocaine|coke|stoned|high|fume|joint)\b/u.test(nearby)?'powder':/\b(?:porte|mur|vitre|door|wall)\b/u.test(nearby)?'destruction':'scar';
    if(token==='prix')mode=/\b(?:payer|paye|coute|cout|euros?|dollars?|argent|price|cher|vendre|acheter)\b/u.test(nearby)?'investment':/\b(?:gagne|gagner|remporte|award|trophee)\b/u.test(nearby)?'precious':null;
    if(['time','temps','perdu','perdue','wasted','lost'].includes(token)&&/\b(?:temps\s+perdu|perd\w*\s+(?:mon|ton|son|notre|votre|leur|le|du)\s+temps|(?:wasted?|lost)\s+(?:(?:my|your|our|the)\s+)?time|time\s+(?:wasted|lost))\b/u.test(nearby))mode='wasted';
    if(['investir','investis','investit','investissons','invertir','invest','invests','invested','investing'].includes(token)&&!(/\b(?:argent|money|cash|euros?|dollars?|actions|stock|stocks|capital|avenir|future|temps|time|projet|project|love|amour|myself|toi|nous|yourself|energy|energie)\b/u.test(nearby)))mode=null;
    if(mode==='life'&&['vis','vit','lives','living'].includes(token)&&/\b(?:screw|screws|tournevis|living\s+room|jeu|game|video|stream|concert)\b/u.test(nearby))mode=null;
    if(mode==='joy'&&/^\s+(?:of\s+(?:me|you|her|him)|de\s+(?:moi|toi|lui|elle))\b/u.test(right)&&/\b(?:make|making|se\s+moque)\b/u.test(left))mode=null;
    if(mode==='sad'&&['peine','peines'].includes(token)&&(/\ba\s+$/u.test(left)||/^\s+de\s+(?:prison|mort)\b/u.test(right)))mode=null;
    const money=/\b(?:money|cash|dollars?|euros?|argent|fric|thunes?|pognon|dettes?|debt|bank|banque|paye|loyer|rent|rich|riche|riches|broke|pauvrete|poverty)\b/u.test(nearby);
    if(mode==='magic'&&['sort','sorts'].includes(token)&&!(/\b(?:jette|jeter|lance|lancer|jete|jetez|lances?|sous|mauvais|magie|magique|sorcier|sorciere|sortilege)\b/u.test(nearby)||/^\s+(?:magiques?|malefiques?)\b/u.test(right)))mode=null;
    if(mode==='magic'&&['spell','spells'].includes(token)&&(/^\s+(?:(?:my|your|his|her|the|a)\s+)?(?:name|word|words|surname|letter|letters|it\s+out)\b/u.test(right)||/\b(?:can\s+you|how\s+(?:do|to)|learn\s+to)\s+$/u.test(left)))mode=null;
    if(mode==='kiss'&&(['embrasse','embrasser'].includes(token)&&/^\s+(?:(?:une?|la|les)\s+)?(?:carriere|cause|profession|horizon|idees?)\b/u.test(right)||token==='baiser'&&/\b(?:faire|fais|faisait|fait|vas|va|vont)\s+(?:(?:me|te|se|nous|vous)\s+)?$/u.test(left)))mode=null;
    if(mode==='supernatural'&&['spectre','spectres','spectral'].includes(token)&&/\b(?:radio|frequence|frequences|frequency|analysis|analyse|autism|autisme|spectrum)\b/u.test(nearby))mode=null;
    if(mode==='supernatural'&&['revenant','revenante','revenants','revenantes'].includes(token)&&(/\ben\s+$/u.test(left)||/^\s+(?:de|du|des|chez|vers)\b/u.test(right)))mode=null;
    if(mode==='lucky'&&token==='fortune'&&!/\b(?:luck|fortunate|favou?rs?|bonne|mauvaise|chance|malchance|destin|destiny)\b/u.test(nearby))mode=null;
    if(mode==='lucky'&&token==='bonheur'&&!/\bporte(?:[-\s]+|$)/u.test(left.slice(-18)))mode='joy';
    if(mode==='lucky'&&token==='veine'&&!/\b(?:avoir|ai|as|a|avons|avez|ont|quelle|bonne|chance|luck)\b/u.test(left.slice(-35)))mode=null;
    if(mode==='broke'&&token==='broke'&&(/^\s+(?:my|your|his|her|our|their|the|a|an|it|out|down|off|in|into|up|through|away|free)\b/u.test(right)))mode='broken';
    if(mode==='broke'&&/^fauch/u.test(token)&&(/\b(?:ble|herbe|gazon|pelouse|foin|champ|agriculteur|tracteur|moissonneuse|harvest|grass)\b/u.test(nearby)||/^\s+par\s+(?:une?|le|la|les|des)\s+(?:voiture|camion|train|bus|balle|rafale|maladie|mort)\b/u.test(right)))mode=null;
    if(mode==='broke'&&['poor','pauvre','pauvres'].includes(token)&&!money&&/^\s+(?:quality|choice|performance|health|excuse|baby|boy|girl|thing|qualite|choix|performance|sante|excuse|bebe|garcon|fille|type|de\s+moi)\b/u.test(right))mode=null;
    if(mode==='broke'&&/^ruin/u.test(token)&&!money&&(/\b(?:have|has|you|tu|il|elle)\s+$/u.test(left)||/^\s+(?:my|your|his|her|ma|ta|sa|mon|ton|son|la|le)\b/u.test(right)))mode=null;
    if(['argent','fric','thune','thunes','pognon','money','cash','sou','sous'].includes(token)&&(/\b(?:sans|no|zero|aucun|aucune|plus\s+(?:un|une|de|d['’])?|pas\s+(?:un|une|de|d['’])?|out\s+of)\s*$/u.test(left)))mode='broke';
    if(token==='rond'&&/\bpas\s+un\s+$/u.test(left))mode='broke';
    if(token==='sec'&&/\ba\s+$/u.test(left)&&!/\b(?:reservoir|moteur|voiture|car|tank|eau|riviere|mer)\b/u.test(nearby))mode='broke';
    if(mode==='sleep'&&/\b(?:computer|laptop|screen|phone|ordinateur|ecran|telephone|standby|mode)\b/u.test(nearby))mode=null;
    // Les expressions figurées et les objets techniques ne deviennent pas une
    // scène de mort. Les mots restent reconnus par entier, jamais par sous-chaîne.
    if(mode==='fatal'&&(/^\s+(?:the\s+)?(?:time|lights?|engine|process|switch|power|app|application|it\b|temps|moteur|courant)\b/u.test(right)||/^\s+le\s+temps\b/u.test(right)))mode=null;
    if(mode==='fatal'&&/^abatt/u.test(token)&&!/\b(?:arme|balle|fusil|pistolet|tueur|ennemi|ennemis|soldat|soldats|gun|bullet|enemy|enemies|murder)\b/u.test(nearby))mode=null;
    if(mode==='death'&&(/^\s+(?:laughing|to\s+(?:see|know|meet)|de\s+(?:rire|faim|soif|fatigue|honte|peur)|tired|serious|end|ringer|gorgeous)\b/u.test(right)||/\b(?:phone|battery|batterie|telephone|moteur|engine|computer|ordinateur|pile|piles)\b/u.test(nearby)))mode=null;
    if(mode==='latex'&&/\b(?:compiler|compile|compilation|equation|equations|typographie|document|documents|package|maths|mathematics|typesetting)\b/u.test(nearby))mode=null;
    // Expressions composées : les vrais repères de chacun des mots sont conservés.
    if(/^[^\p{L}]*e\.t\.?[^\p{L}]*$/u.test(raw))mode='alien';
    if(['space','espace'].includes(token)&&(/\b(?:outer|deep|in|into|through)\s+$/u.test(left)||/\bdans\s+l['’]espace\b/u.test(nearby)||/\b(?:cosmic|spatial|galaxy|galaxie|etoiles|stars|astronaut|astronaute)\b/u.test(nearby)))mode='galaxy';
    if(token==='milky'&&/^\s+way\b/u.test(right)||token==='way'&&/\bmilky\s+$/u.test(left)||token==='voie'&&/^\s+lactee\b/u.test(right)||token==='lactee'&&/\bvoie\s+$/u.test(left))mode='galaxy';
    if(mode==='galaxy'&&/\b(?:chocolate|chocolat|candy|caramel|snack)\b/u.test(nearby))mode=null;
    if(['feu','feux'].includes(token)&&/^\s+d['’]artifices?\b/u.test(right))mode='firework';
    if(['artifice','artifices'].includes(token)&&!(/\bfeux?\s+(?:d['’])?$/u.test(left)||/\bfeux?\s+$/u.test(left)&&/^d['’]/u.test(raw)))mode=null;
    if(['shooting','star','stars','etoile','etoiles','filante','filantes'].includes(token)){
      if(token==='shooting'&&/^\s+stars?\b/u.test(right)||['star','stars'].includes(token)&&/\bshooting\s+$/u.test(left)||['etoile','etoiles'].includes(token)&&/^\s+filantes?\b/u.test(right)||['filante','filantes'].includes(token)&&/\betoiles?\s+$/u.test(left))mode='meteor';
    }
    if(['northern','southern','lights'].includes(token)&&(token==='lights'?/\b(?:northern|southern)\s+$/u.test(left):/^\s+lights\b/u.test(right)))mode='aurora';
    if(mode==='aurora'&&!/\b(?:auror[ae]s?\s+(?:borealis|australis)|aurores?\s+(?:boreales?|australes?)|(?:northern|southern)\s+lights)\b/u.test(nearby))mode=null;
    if(mode==='alien'&&(/\b(?:illegal|resident|immigrant|immigration|legal|registration|enemy)\s+$/u.test(left)||/^\s+(?:to|concept|law|laws|registration|residents?)\b/u.test(right)))mode=null;
    if(mode==='alien'&&(['saucer','saucers'].includes(token)&&!/\bflying\s+$/u.test(left)||['soucoupe','soucoupes'].includes(token)&&!/^\s+volantes?\b/u.test(right)||['vaisseau','vaisseaux'].includes(token)&&/^\s+(?:sanguins?|lymphatiques?|capillaires?)\b/u.test(right)))mode=null;
    if(mode==='sky'&&(['cloud','clouds'].includes(token)&&(/\b(?:computing|storage|server|servers|backup|backups|hosting)\b/u.test(right.slice(0,45))||/\b(?:upload|save|saved|store|stored|backup)\b/u.test(left.slice(-45)))))mode=null;
    if(mode==='galaxy'&&/\b(?:samsung|phone|smartphone|android|tablet|telephone|portable)\b|\bs\s?\d{1,2}\b/u.test(nearby))mode=null;
    if(mode==='portal'&&/\b(?:web|internet|website|login|client|customer|account|administratif|connexion|garage|jardin|garden|driveway)\b/u.test(nearby))mode=null;
    if(mode==='weed'){
      const nearby=fold(context).slice(Math.max(0,(target.contextOffset||0)-85),(target.contextOffset||0)+text.length+85);
      const drug=/\b(?:weed|cannabis|marijuana|ganja|beuh|kush|haschich|hashish|fume\w*|fumons|roule\w*|allume\w*|smok\w*|puff\w*|stoned|spliff\w*|blunts?)\b/u.test(left.slice(-85)+' '+right.slice(0,85));
      if(token==='weed'&&/^\s+out\b/u.test(right)||['weeds','herbe','joint','joints'].includes(token)&&!drug||/\b(?:garden|gardening|lawn|flowerbed|jardin|gazon|pelouse|mauvaise\s+herbe)\b/u.test(nearby)&&!drug)mode=null;
    }
    if(token==='con'&&/^\s+(?:artists?|man|men|job|game|games)\b/u.test(right))mode=null;
    if (token==='still' && !/\b(?:be|stay|stand|hold|keep|remain|lie|lying)\s+(?:very\s+)?$/u.test(left)) mode=null;
    if (token==='cours' && /^\s+(?:de|du|d['’])\b/u.test(right)) mode=null;
    if (token==='court' && !/\b(?:on|il|elle|qui|tout\s+le\s+monde)\s+$/u.test(left)) mode=null;
    const letters = text.replace(/[^\p{L}]/gu,''), capitals = letters.length >= 4 && letters === letters.toUpperCase() && letters !== letters.toLowerCase();
    const stretched = /([aeiouyàâéèêëîïôöùûü])\1{2,}/iu.test(text);
    const before = fold(context.slice(0,Math.max(0,target.contextOffset || 0)));
    const repeated = !phrase && token?.length > 1 && [...before.matchAll(/[\p{L}]+/gu)].slice(-3).some(m => m[0] === token);
    const sudden = /\b(?:tout\s+a\s+coup|d['’]un\s+coup|soudain|soudainement|suddenly|all\s+at\s+once|out\s+of\s+nowhere)\b/u.test(fold(context));
    if (phrase) {
      const burst = sudden || capitals || /[!！]{2,}/u.test(text) || target.gap >= .7;
      return {mode:burst?'impact':'phrase',duration,held:false,punch:burst,role:target.role || 'lead'};
    }
    if (!mode && repeated) mode = 'echo';
    if (!mode && (capitals || /[!！]{2,}/u.test(text))) mode = 'impact';
    // La durée vient du chant aligné, même quand « smile » n'est pas écrit
    // « smiiiiile ». Les groupes de voyelles servent seulement à modérer la
    // cadence visuelle, sans prétendre transcrire les phonèmes FR/EN.
    const units=Math.max(1,(fold(text).match(/[aeiouy]+/g)||[]).length);
    const beat=finite(target.cadence)?clamp(target.cadence,.12,.42):.23;
    const threshold=Math.max(.68,units*beat*1.8);
    const holdScore=clamp((duration-threshold+.2)/.65,0,1);
    const held = target.endInferred!==true && (duration>=threshold || stretched&&duration>=.5);
    if (!mode && held) mode = 'sustain';
    if (!mode && duration >= .08 && duration <= .22 && target.fast) mode = 'rush';
    const variant=mode==='call'?/\b(?:phone|telephone|telephoner|numero|number|mobile|portable|allo|ringing|sonnerie|sonne|raccroche|decroche|voicemail|message|missed\s+call)\b/u.test(nearby)?'phone':'voice':mode==='social'?token.startsWith('snapchat')?'snapchat':['instagram','insta'].includes(token)?'instagram':['tiktok','youtube'].includes(token)?token:'message':mode==='lucky'&&(/\b(?:unlucky|misfortune|malchance\w*|bad\s+luck|not\s+(?:so\s+)?lucky|pas\s+(?:de\s+chance|chanceu\w*))\b/u.test(nearby))?'unlucky':mode==='sky'?/\b(?:night|midnight|moon|dark|nuit|minuit|lune|nocturne|etoile|etoiles|stars|starry)\b/u.test(nearby)?'night':/\b(?:dusk|sunset|sundown|crepuscule|couchant|coucher)\b/u.test(nearby)?'dusk':'day':null;
    return {mode:mode || 'accent',duration,held,holdScore:held?Math.max(.35,holdScore):0,punch:capitals,role:target.role || 'lead',variant};
  }

  function sample(description, time, target, energy = 0, performance = null) {
    const p = clamp((time-target.t)/Math.max(.04,description.duration),0,1), age = Math.max(0,time-target.t);
    const envelope = Math.min(1,age/.09,(target.end-time)/.13);
    const env = clamp(envelope,0,1), e = clamp(energy || 0,0,1);
    const gain = (description.role === 'background' ? .48 : 1) * env;
    const measured=performance?.available===true;
    const measure=(key,fallback)=>finite(performance?.[key])?clamp(performance[key],0,1):fallback;
    const drive=measured?measure('intensity',0):e*.55;
    const activity=measured?measure('activity',0):1;
    const attack=measured?measure('attack',0):0;
    const emphasis=measured&&target.kind!=='phrase'?clamp((drive-.48)/.36,0,1)*clamp((attack-.035)/.24,0,1)*activity:0;
    const hold=description.held?clamp(age/.24,0,1)*Math.max(.35,description.holdScore||1)*activity:0;
    const flutter=Math.sin(age*(1.8+drive*1.6))*Math.sin(age*.9+.7);
    const hit = Math.exp(-age*7.5), wave = Math.sin(p*Math.PI), shimmer = Math.sin(age*5.2)*.5+.5;
    let x=0,y=0,sx=1,sy=1,rotate=0,glow=.1,fracture=0;
    switch (description.mode) {
      case 'sustain': glow=.22+shimmer*.12;break;
      case 'impact': sx+=hit*.12;sy+=hit*.1;y=-hit*.045;rotate=Math.sin(age*22)*hit*.8;glow=.65*hit+.15;break;
      case 'rush': x=-Math.sin(p*Math.PI*2)*.045;rotate=-Math.sin(p*Math.PI)*1.3;sx+=wave*.025;glow=.25+e*.2;break;
      case 'slow': x=Math.sin(p*Math.PI)*.025;y=-wave*.025;sx+=wave*.025;glow=.22;break;
      case 'rise': y=-wave*.15;rotate=-wave*1.2;glow=.25+wave*.2;break;
      case 'fall': y=wave*.11;rotate=wave*1.5;glow=.23;break;
      case 'echo': sx+=wave*.025;glow=.22+e*.2;break;
      case 'whisper': y=Math.sin(age*3)*.014;glow=.12+shimmer*.12;break;
      case 'dream': y=-wave*.045;rotate=Math.sin(age*1.8)*.7;glow=.25+shimmer*.14;break;
      case 'broken': fracture=.045+wave*.055+hit*.07;x=Math.sin(age*18)*hit*.025;rotate=Math.sin(age*11)*hit*1.2;glow=.3+wave*.12;break;
      case 'destruction': x=Math.sin(age*27)*hit*.055;y=hit*.015;sx+=hit*.055;rotate=Math.sin(age*19)*hit*.9;glow=.2+hit*.35;break;
      case 'fatal': x=-hit*.055;y=-hit*.02;rotate=-hit*1.1;glow=.2+hit*.25;break;
      case 'death': y=wave*.055;rotate=wave*-.5;glow=.15*(1-p);break;
      case 'latex': sx+=Math.sin(age*2.4)*.025;sy-=Math.sin(age*2.4)*.012;rotate=Math.sin(age*1.7)*.45;glow=.12;break;
      case 'weed': y=-Math.sin(age*1.5)*.025;rotate=Math.sin(age*.9)*.45;sx+=wave*.018;glow=.3+shimmer*.12;break;
      case 'scar': x=Math.sin(age*11)*hit*.02;rotate=-hit*.9;sx+=hit*.035;glow=.25+e*.14;break;
      case 'jab': sx+=hit*.14;sy+=hit*.09;y=-hit*.035;glow=.22+hit*.5;break;
      case 'venom': y=-wave*.025;rotate=Math.sin(age*2.2)*.5;glow=.3+shimmer*.12;break;
      case 'sky': y=-wave*.035;glow=.24+wave*.14;break;
      case 'firework': sx+=hit*.055;glow=.35+shimmer*.22;break;
      case 'alien': y=-Math.sin(age*1.7)*.028;rotate=Math.sin(age*.8)*.4;glow=.32+shimmer*.18;break;
      case 'galaxy': sx+=wave*.016;rotate=Math.sin(age*.6)*.5;glow=.3+shimmer*.16;break;
      case 'meteor': x=wave*.024;rotate=hit*-.7;glow=.32+shimmer*.15;break;
      case 'aurora': y=-wave*.02;glow=.28+shimmer*.18;break;
      case 'portal': sx+=Math.sin(age*1.6)*.014;rotate=Math.sin(age*.7)*.6;glow=.35+shimmer*.16;break;
      case 'stop': sx+=hit*.035;glow=.26;break;
      case 'magic': y=-wave*.018;rotate=Math.sin(age*.9)*.25;glow=.24+wave*.1;break;
      case 'kiss': y=-wave*.018;sx+=wave*.018;glow=.2+wave*.1;break;
      case 'victim': y=wave*.015;glow=.15;break;
      case 'supernatural': y=Math.sin(age*1.2)*.018;glow=.2+wave*.08;break;
      case 'lucky': y=-wave*.018;rotate=Math.sin(age*.8)*.3;glow=.23;break;
      case 'vibrate': x=Math.sin(age*10)*Math.exp(-age*.55)*.008;glow=.18;break;
      case 'broke': y=wave*.02;rotate=-wave*.35;glow=.12;break;
      case 'sleep': y=wave*.018;rotate=Math.sin(age*.7)*.25;glow=.12+wave*.04;break;
      case 'flowers':case 'leaf':y=-wave*.016;rotate=Math.sin(age*.8)*.4;glow=.15;break;
      case 'tobacco':case 'mystery':y=-wave*.012;glow=.16;break;
      case 'sad':case 'lonely':case 'wasted':y=wave*.018;rotate=-wave*.25;glow=.1;break;
      case 'joy':case 'life':case 'peace':y=-wave*.018;sx+=wave*.012;glow=.16;break;
      case 'loud':sx+=wave*.024;sy+=wave*.012;glow=.2;break;
      case 'betrayal':case 'fear':case 'anger':rotate=Math.sin(age*1.3)*.25;glow=.14;break;
      case 'social':case 'paper':case 'investment':case 'precious':case 'powder':case 'soda':case 'desire':y=-wave*.012;glow=.18;break;
      case 'heartbeat':sx+=Math.pow((Math.sin(age*1.5)+1)/2,3)*.012;glow=.17;break;
      case 'spin':rotate=Math.sin(age*.6)*.6;glow=.18;break;
      case 'round':sx+=wave*.012;glow=.15;break;
      case 'divine':y=-wave*.018;glow=.2;break;
      case 'monster':y=wave*.01;glow=.14;break;
      case 'wait':case 'call':case 'vision':y=-wave*.009;glow=.14;break;
      default: y=-wave*.022;sx+=wave*.012;glow=.08+e*.1;
    }
    // Plateau pendant la tenue, au lieu d'un effet qui retombe après deux secondes.
    // Le mouvement évolue avec la dynamique du mix, sans multiplier les lettres.
    if(description.held){
      sx+=hold*(.055+drive*.08+flutter*.003);
      sy+=hold*(.02+drive*.05);
      y-=hold*(.025+drive*.035+flutter*.005);
      rotate+=hold*flutter*(.12+drive*.35);
      glow+=hold*(.22+drive*.34+shimmer*.09);
    }else if(target.kind!=='phrase'){
      sx+=wave*activity*(drive*.018+attack*.04);y-=wave*activity*drive*.018;
    }
    const punch=emphasis*(description.held ? .35 : 1);
    sx+=punch*.075;sy+=punch*.085;y-=punch*.025;glow+=punch*.3;
    return {p,age,env:gain,x:x*gain,y:y*gain,sx:1+clamp(sx-1,-.06,.17)*gain,sy:1+clamp(sy-1,-.06,.12)*gain,rotate:rotate*gain,glow:Math.min(.8,glow)*gain,hit:hit*gain,fracture:fracture*gain,hold:hold*gain,drive,attack,flutter,emphasis:emphasis*gain};
  }

  function mount(root, options = {}) {
    const doc = root.ownerDocument;
    if (doc !== global.document && !doc.getElementById('cv-lyric-expression-style')) {
      try {
        const source = global.document.getElementById('cv-lyric-expression-style')?.sheet;
        if (source) {const style=doc.createElement('style');style.id='cv-lyric-expression-style';style.textContent=[...source.cssRules].map(r=>r.cssText).join('\n');doc.head.append(style);}
      } catch (_) {}
    }
    let targets=[],inputTargets=[],wrappers=[],rebuild=false,active=new Set(),destroyed=false,configured=options.semanticEffects;
    const cinema=global.CvLyricCinema?.mount(root);
    // Éviter de repeindre pour un état inchangé ou du bruit numérique invisible.
    const write=(node,key,value)=>{const text=typeof value==='number'?value.toFixed(4):value;if(node.style.getPropertyValue(key)!==text)node.style.setProperty(key,text);};
    const properties=['--cv-le-x','--cv-le-y','--cv-le-sx','--cv-le-sy','--cv-le-r','--cv-le-env','--cv-le-p','--cv-le-age','--cv-le-glow','--cv-le-hit','--cv-le-fracture','--cv-le-ink','--cv-le-soft','--cv-le-depth','--cv-le-hold','--cv-le-drive','--cv-le-attack','--cv-le-flutter','--cv-le-emphasis'];
    function clean(item) {
      const node=item.element;
      cinema?.clean(item);
      item.decoration?.remove();item.decoration=null;
      for(const glyph of item.fractured||[]){glyph.classList.remove('cv-le-fractured');glyph.removeAttribute('data-le-glyph');}item.fractured=[];
      for(const glyph of item.heldGlyphs||[]){glyph.removeAttribute('data-le-vowel');glyph.style.removeProperty('--cv-le-glyph-y');glyph.style.removeProperty('--cv-le-glyph-sx');glyph.style.removeProperty('--cv-le-glyph-sy');}item.heldGlyphs=null;item.glyphParts=null;
      for (const key of ['data-le-active','data-le-mode','data-le-text','data-le-role','data-le-timing','data-le-scene','data-le-variant','data-le-held','data-le-accent','data-le-material']) node.removeAttribute(key);
      node.classList.remove('cv-le-word','cv-le-phrase');
      properties.forEach(p=>node.style.removeProperty(p));
    }
    function clear() {for(const item of active)clean(item);active.clear();}
    function unwrap(){for(const node of wrappers){if(node.parentNode){const ink=node.querySelector(':scope > .cv-le-phrase-ink');if(ink){while(ink.firstChild)node.insertBefore(ink.firstChild,ink);ink.remove();}while(node.firstChild)node.parentNode.insertBefore(node.firstChild,node);node.remove();}}wrappers=[];}
    function suspend(){clear();if(wrappers.length){unwrap();targets=[];rebuild=true;}}
    function enabled() {
      try {const value=typeof configured==='function'?configured():configured;return value!==false && value?.enabled!==false && options.getAnimationsEnabled?.()!==false;} catch (_) {return false;}
    }
    function phraseWords(target){
      const walker=doc.createTreeWalker(target.element,doc.defaultView?.NodeFilter?.SHOW_TEXT||4),nodes=[];let node,offset=0;
      while((node=walker.nextNode())){nodes.push({node,offset});offset+=node.textContent.length;}
      for(const entry of nodes){
        const matches=[...entry.node.textContent.matchAll(/(?:\p{L}\.){2,}|[\p{L}\p{M}]+(?:['’][\p{L}\p{M}]+)*/gu)];
        for(const match of matches.reverse()){
          if(wrappers.length>=512)return;
          const candidate={...target,kind:'phrase-word',text:match[0],context:target.text,contextOffset:entry.offset+match.index,wordSync:false};
          const description=describe(candidate);if(!palettes[description.mode])continue;
          const end=match.index+match[0].length;if(end<entry.node.length)entry.node.splitText(end);
          const selected=match.index?entry.node.splitText(match.index):entry.node;
          const span=doc.createElement('span'),ink=doc.createElement('span');span.className='cv-le-phrase-word';ink.className='cv-le-phrase-ink';selected.parentNode.insertBefore(span,selected);ink.append(selected);span.append(ink);wrappers.push(span);
          targets.push({...candidate,element:span,description:{...description,held:false}});
        }
      }
    }
    function setTargets(value) {
      clear();unwrap();targets=[];inputTargets=(value||[]).slice(0,3072);rebuild=false;
      if(!enabled()){rebuild=true;return;}
      for (const target of inputTargets) {
        if (!target.element || target.element.ownerDocument!==doc || !finite(target.t) || !finite(target.end) || target.t<0 || target.end<=target.t) continue;
        // Un repère de phrase ne devient jamais un découpage temporel des mots.
        if (target.kind!=='phrase' && !target.wordSync) continue;
        targets.push({...target,description:describe(target)});
        // Mot exact, intervalle de PHRASE conservé : aucun début de mot n'est inventé.
        if(target.kind==='phrase'&&!target.sourceWordSync)phraseWords(target);
      }
    }
    function craft(){
      // Objet dessiné localement : métal réfléchissant, verrière et éclairage.
      const ns='http://www.w3.org/2000/svg',svg=doc.createElementNS(ns,'svg'),id='cv-le-craft-'+(++craftSerial);
      svg.setAttribute('viewBox','0 0 160 64');svg.setAttribute('aria-hidden','true');svg.classList.add('cv-le-ufo');
      svg.innerHTML='<defs><linearGradient id="'+id+'-metal" x1="0" y1="0" x2="0" y2="1"><stop stop-color="var(--cv-le-depth)"/><stop offset=".45" stop-color="var(--cv-le-soft)"/><stop offset=".64" stop-color="var(--cv-le-depth)"/><stop offset="1" stop-color="var(--cv-le-ink)"/></linearGradient><radialGradient id="'+id+'-glass" cx=".35" cy=".2" r=".8"><stop stop-color="var(--cv-le-soft)" stop-opacity=".95"/><stop offset=".4" stop-color="var(--cv-le-ink)" stop-opacity=".65"/><stop offset="1" stop-color="var(--cv-le-depth)"/></radialGradient></defs><ellipse cx="80" cy="49" rx="43" ry="9" fill="var(--cv-le-depth)"/><path d="M48 34 C48 -4 112 -4 112 34Z" fill="url(#'+id+'-glass)"/><ellipse cx="80" cy="37" rx="70" ry="15" fill="url(#'+id+'-metal)"/><path d="M12 37 Q80 58 148 37" fill="none" stroke="var(--cv-le-soft)" stroke-width="1.6" opacity=".85"/><path d="M57 19 Q68 5 87 12" fill="none" stroke="var(--cv-le-soft)" stroke-width="2" opacity=".6"/><g fill="var(--cv-le-ink)"><ellipse cx="42" cy="43" rx="5" ry="2"/><ellipse cx="80" cy="47" rx="6" ry="2"/><ellipse cx="118" cy="43" rx="5" ry="2"/></g>';
      return svg;
    }
    function symbol(mode,variant){
      const paths={
        magic:'<path d="M23 46 67 12" stroke="var(--cv-le-depth)" stroke-width="8"/><path d="M24 43 65 12" stroke="url(#PAINT)" stroke-width="4"/><path d="m71 3 3 9 10 2-9 4-1 10-4-9-10-2 9-4Z" fill="url(#PAINT)"/><path d="M12 26Q30 1 54 16M43 50Q78 56 90 30" fill="none" stroke="var(--cv-le-soft)" opacity=".48"/>',
        kiss:'<path d="M9 30Q26 25 36 17Q44 13 50 20Q57 12 65 18Q77 26 91 30Q70 43 50 44Q28 43 9 30Z" fill="url(#PAINT)" stroke="var(--cv-le-depth)" stroke-width="1.4"/><path d="M12 30Q31 32 50 28Q68 32 88 30M25 26Q36 21 42 22" fill="none" stroke="var(--cv-le-soft)" stroke-width="1.7" opacity=".74"/><path d="M22 33Q50 51 79 33" fill="none" stroke="var(--cv-le-depth)" opacity=".5"/>',
        victim:'<path d="M50 4 78 14 75 34Q68 49 50 56Q32 49 25 34L22 14Z" fill="var(--cv-le-depth)" fill-opacity=".22" stroke="url(#PAINT)" stroke-width="2"/><path d="m51 8-6 15 10 7-10 12 6 10" fill="none" stroke="var(--cv-le-soft)" stroke-width="1.4"/><path d="M31 17 34 33Q38 42 44 45" fill="none" stroke="var(--cv-le-soft)" opacity=".3"/>',
        supernatural:'<path d="M8 40Q24 4 43 25T91 13Q77 47 56 35T8 40Z" fill="url(#PAINT)" opacity=".25"/><path d="M6 42Q28 6 49 27T94 11M17 49Q34 20 53 35T86 28" fill="none" stroke="var(--cv-le-soft)" stroke-width="1" opacity=".52"/>',
        lucky:'<path d="M49 30C26 33 24 10 36 8Q50 5 50 23Q51 5 65 8C79 12 72 35 53 31C76 28 81 49 66 51Q52 54 50 37Q48 56 34 51C18 45 29 28 49 30Z" fill="url(#PAINT)" stroke="var(--cv-le-depth)" stroke-width="1.2"/><path d="M50 30Q58 45 53 59M48 25 38 15M55 26 65 16M44 35 33 43M55 36 65 44" fill="none" stroke="var(--cv-le-soft)" stroke-width="1" opacity=".64"/>',
        vibrate:'<path d="M2 31H17L23 25 29 38 36 15 44 47 52 10 60 44 67 20 74 35 80 27 85 31H98" fill="none" stroke="var(--cv-le-soft)" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/><path d="M4 48Q30 40 48 48T97 48M4 9Q30 17 48 9T97 9" fill="none" stroke="var(--cv-le-ink)" opacity=".3"/>',
        broke:'<path d="M20 19 67 10Q73 8 75 16L78 44 23 49Z" fill="var(--cv-le-depth)" stroke="var(--cv-le-ink)" stroke-width="1.5"/><path d="M20 19 69 17 78 44 26 44Z" fill="url(#PAINT)"/><path d="M26 24 66 22M30 39 71 37" fill="none" stroke="var(--cv-le-depth)" stroke-width="1" opacity=".7"/><path d="M61 26H83V36H63Z" fill="var(--cv-le-depth)" stroke="var(--cv-le-soft)" opacity=".7"/><circle cx="73" cy="31" r="1.5" fill="var(--cv-le-soft)"/>',
        sleep:'<path d="M64 6C34 8 32 43 63 48C27 63 8 12 44 4Q53 2 64 6Z" fill="url(#PAINT)"/><path d="M35 17Q27 32 40 43M65 23l3 5 6 1-5 4-1 6-4-5-6-1 5-4Z" fill="none" stroke="var(--cv-le-soft)" stroke-width="1" opacity=".62"/>'
      };
      Object.assign(paths,{
        flowers:'<path d="M49 28C29 13 43 1 51 15C62 1 77 17 59 28C78 32 65 51 53 36C43 55 27 39 44 29Z" fill="url(#PAINT)"/><circle cx="51" cy="28" r="5" fill="var(--cv-le-soft)"/><path d="M51 36V58M51 51Q30 37 32 47Q35 56 51 55"/>',
        tobacco:'<path d="M20 41H78V49H20Z" fill="url(#PAINT)"/><path d="M63 41V49M78 41H84V49H78M81 34Q68 24 80 16Q86 12 79 5" stroke="var(--cv-le-soft)"/>',
        social:'<rect x="24" y="7" width="54" height="39" rx="11" fill="url(#PAINT)"/><path d="M36 45 31 56 49 45M46 18 60 27 46 35Z" stroke="var(--cv-le-depth)"/>',
        powder:'<path d="M24 44 39 29 48 34 57 23 76 44ZM32 49H73" fill="url(#PAINT)"/><circle cx="36" cy="21" r="1"/><circle cx="62" cy="12" r="1"/>',
        soda:'<path d="M34 17H66L61 55H39ZM42 28H60M49 18 55 3H69" fill="url(#PAINT)"/><circle cx="46" cy="37" r="2"/><circle cx="55" cy="44" r="2"/>',
        joy:'<circle cx="50" cy="30" r="22" fill="url(#PAINT)"/><path d="M37 34Q50 52 64 34M39 23H42M58 23H61" stroke="var(--cv-le-depth)" stroke-width="2"/>',
        sad:'<path d="M49 6C45 20 32 30 34 40C39 63 73 50 63 33Z" fill="url(#PAINT)"/><path d="M41 32Q34 44 45 47"/>',
        anger:'<path d="M25 44 34 27 27 13 47 20 58 4 62 25 81 24 67 39 71 53 49 46 37 56Z" fill="url(#PAINT)"/>',
        fear:'<path d="M50 7 77 23 68 48 50 56 30 45 23 22Z"/><path d="M40 27 44 28M57 28 61 27M46 42Q50 35 55 42"/>',
        lonely:'<circle cx="50" cy="17" r="7" fill="url(#PAINT)"/><path d="M37 53V39Q37 25 50 26Q64 25 64 39V53M17 53H82"/>',
        peace:'<path d="M20 45Q36 25 50 39Q68 21 82 36M25 55Q50 46 76 54M34 21 42 15 49 21M58 13 65 7 72 13"/>',
        hope:'<path d="M24 42H78M35 42Q35 13 64 14Q73 37 49 38M44 42 59 23M20 52H82M50 6V2M30 15 25 10M76 15 81 10"/>',
        jealousy:'<path d="M18 31Q50 7 82 31Q50 55 18 31Z"/><path d="M51 19 59 31 51 44 43 31Z" fill="url(#PAINT)"/>',
        shame:'<path d="M28 15Q29 55 50 54Q72 55 73 15M36 28 43 32M64 28 57 32M43 44Q50 39 57 44"/>',
        nostalgia:'<path d="M32 8H69V52H32ZM38 15H63V36H38Z" fill="url(#PAINT)"/><path d="M24 17 18 22 24 27M18 22Q21 7 37 5M39 43H62"/>',
        monster:'<path d="M31 19 22 5 40 13Q50 9 61 13L79 5 69 23Q78 50 51 55Q23 51 31 19Z" fill="url(#PAINT)"/><path d="M37 29 44 32M63 29 56 32M40 43 45 48 50 44 55 48 61 43" stroke="var(--cv-le-depth)" stroke-width="2"/>',
        heartbeat:'<path d="M51 53C19 35 20 13 36 11Q47 9 51 21Q57 7 72 14C87 29 66 45 51 53Z" fill="url(#PAINT)"/><path d="M20 31H36L43 22 50 39 56 28 61 32H81" stroke="var(--cv-le-depth)" stroke-width="1.5"/>',
        vision:'<path d="M15 31Q49 0 85 31Q49 62 15 31Z" fill="url(#PAINT)"/><circle cx="50" cy="31" r="12" stroke="var(--cv-le-depth)"/><circle cx="50" cy="31" r="5" fill="var(--cv-le-depth)"/><path d="M48 26 45 29" stroke="var(--cv-le-soft)"/>',
        divine:'<ellipse cx="50" cy="15" rx="27" ry="8" stroke="var(--cv-le-soft)" stroke-width="2"/><path d="M34 28 25 53M50 28V58M65 28 75 53M25 24 16 41M76 24 85 41" stroke="url(#PAINT)"/>',
        call:'<path d="M23 15Q25 51 53 47L48 36 40 38Q32 31 32 22L39 20 35 10Z" fill="url(#PAINT)"/><path d="M56 17Q74 25 60 39M64 10Q88 25 68 47"/>',
        wait:'<circle cx="50" cy="30" r="23"/><path d="M50 14V30L61 36M25 9 31 5M69 5 75 9" stroke="var(--cv-le-soft)" stroke-width="2"/>',
        spin:'<path d="M26 18Q51 -2 74 22L79 16 81 34 64 29 72 25Q51 7 31 22M76 43Q50 64 25 39L19 45 18 27 36 33 28 36Q50 53 71 39" fill="url(#PAINT)"/>',
        round:'<ellipse cx="50" cy="30" rx="32" ry="24"/><ellipse cx="50" cy="30" rx="22" ry="16" stroke="var(--cv-le-ink)"/><circle cx="79" cy="20" r="4" fill="url(#PAINT)"/>',
        betrayal:'<path d="M48 18C23 1 16 28 47 52L42 34 54 28ZM53 18C78 1 87 28 56 52L61 33 51 28Z" fill="url(#PAINT)"/>',
        loud:'<path d="M20 24H33L49 11V49L33 36H20ZM58 20Q69 30 58 40M67 12Q87 30 67 49"/>',
        desire:'<path d="M51 52C22 34 21 14 36 12Q48 9 51 21Q60 7 72 16C86 31 64 46 51 52Z" fill="url(#PAINT)"/>',
        leaf:'<path d="M21 48Q18 6 78 8Q81 52 27 48M23 53 64 21M40 39 38 24M52 29 67 32" fill="url(#PAINT)"/>',
        paper:'<path d="M28 6H61L75 20V54H28ZM61 6V21H75M37 29H64M37 37H64M37 45H56" fill="url(#PAINT)"/>',
        mystery:'<path d="M18 31Q50 0 83 31Q50 60 18 31Z"/><circle cx="50" cy="31" r="9" fill="url(#PAINT)"/><path d="M44 12 47 6M59 13 64 7"/>',
        precious:'<path d="M18 22 32 8H66L81 22 50 55ZM18 22H81M32 8 39 22 50 55 61 22 66 8M39 22 50 8 61 22" fill="url(#PAINT)"/>',
        life:'<path d="M50 55V32Q25 36 25 14Q47 12 50 32Q50 7 76 7Q77 30 53 33M37 55H64" fill="url(#PAINT)"/>',
        wasted:'<path d="M31 5H69M31 55H69M36 6Q35 23 49 30Q36 38 36 54M64 6Q65 23 51 30Q65 39 64 54M43 48H58M44 15H57"/>',
        investment:'<path d="M20 50V38H32V50M43 50V27H55V50M66 50V15H78V50M19 29 46 17 59 21 79 5M69 5H79V16"/>'
      });
      if(mode==='social')paths.social=({instagram:'<rect x="27" y="7" width="47" height="46" rx="13" fill="url(#PAINT)"/><circle cx="50" cy="30" r="12" stroke="var(--cv-le-depth)"/><circle cx="64" cy="17" r="2" stroke="var(--cv-le-depth)"/>',tiktok:'<path d="M54 45V8Q64 22 76 19V27Q65 29 61 25V44C62 61 32 60 31 44Q31 31 46 33V41Q39 38 39 45Q39 53 49 49Z" fill="url(#PAINT)"/>',snapchat:'<path d="M50 7Q33 7 34 28L25 33 34 39 31 47 42 46 50 52 59 46 70 48 66 39 75 33 66 28Q67 7 50 7Z" fill="url(#PAINT)"/><path d="M43 25H44M56 25H57" stroke="var(--cv-le-depth)"/>'})[variant]||paths.social;
      if(mode==='call'&&variant==='voice')paths.call='<path d="M20 19H56V40H42L32 50V40H20Z" fill="url(#PAINT)"/><path d="M65 18Q81 29 65 41M74 10Q97 30 74 50"/>';
      if(!paths[mode])return null;
      const svg=doc.createElementNS('http://www.w3.org/2000/svg','svg'),id='cv-le-symbol-'+(++craftSerial);
      svg.classList.add('cv-le-symbol');svg.setAttribute('viewBox','0 0 100 60');svg.setAttribute('aria-hidden','true');
      svg.innerHTML='<defs><linearGradient id="'+id+'" x2=".2" y2="1"><stop stop-color="var(--cv-le-soft)"/><stop offset=".42" stop-color="var(--cv-le-ink)"/><stop offset="1" stop-color="var(--cv-le-depth)"/></linearGradient></defs>'+paths[mode].replaceAll('PAINT',id);
      return svg;
    }
    function decorate(item){
      if(cinema?.accepts(item.description.mode)){cinema.decorate(item);return;}
      if(item.kind==='phrase'||!palettes[item.description.mode]||item.decoration)return;
      const mode=item.description.mode,node=doc.createElement('span');node.className='cv-le-decoration';node.setAttribute('aria-hidden','true');
      const palette=skyPalettes[item.description.variant]||socialPalettes[item.description.variant]||palettes[mode];
      for(let i=0;i<(particleCounts[mode]||6);i++){
        const piece=doc.createElement('i');piece.style.setProperty('--cv-le-i',String(i));
        if(scenes.has(mode)){
          const group=Math.floor(i/12);piece.style.setProperty('--cv-le-angle',(mode==='firework'?i%12*30+group*17:i*137.508)+'deg');
          piece.style.setProperty('--cv-le-radius',(.42+(i%4)*.12)+'em');piece.style.setProperty('--cv-le-group',String(group));
          piece.style.setProperty('--cv-le-tint',mode==='firework'?['#ffd69a','#a4e8e1','#e8a9d2'][group]:palette[i%2]);
        }
        node.append(piece);
      }
      if(mode==='alien')node.append(craft());
      const icon=symbol(mode,item.description.variant);if(icon)node.append(icon);
      item.element.append(node);item.decoration=node;
      ['ink','soft','depth'].forEach((name,i)=>item.element.style.setProperty('--cv-le-'+name,palette[i]));
      if(mode==='broken'){
        let glyphs=[...item.element.querySelectorAll('.cv-al-letter')];
        if(!glyphs.length)glyphs=[...item.element.querySelectorAll('.cv-al-syllable')];
        item.fractured=glyphs;for(const glyph of glyphs){glyph.classList.add('cv-le-fractured');glyph.dataset.leGlyph=glyph.textContent;}
      }
    }
    function update(state={}) {
      if (destroyed) return;
      if (!enabled() || state.reducedMotion || state.visible===false || !finite(state.time)) {suspend();return;}
      if(rebuild)setTargets(inputTargets);
      const next=new Set();let words=0,phrases=0;
      for (const item of targets) {
        if (state.time<item.t || state.time>=item.end || !item.element.isConnected) continue;
        if (item.kind==='phrase' ? ++phrases>4 : ++words>12) continue;
        next.add(item);
        const node=item.element,s=sample(item.description,state.time,item,state.energy,state.performance);
        if(!active.has(item)){
          node.classList.add(item.kind==='phrase'?'cv-le-phrase':'cv-le-word');
          node.dataset.leActive='true';node.dataset.leMode=item.description.mode;node.dataset.leRole=item.description.role;
          node.dataset.leTiming=item.wordSync?'word':'phrase';
          if(scenes.has(item.description.mode))node.dataset.leScene='space';
          if(item.description.variant)node.dataset.leVariant=item.description.variant;
          if(semanticModes.has(item.description.mode))node.dataset.leMaterial='semantic';
          if(item.kind!=='phrase')node.dataset.leText=String(item.text).slice(0,300);
          decorate(item);
        }
        if(s.emphasis>.1){if(!node.hasAttribute('data-le-accent'))node.dataset.leAccent='true';}else if(node.hasAttribute('data-le-accent'))node.removeAttribute('data-le-accent');
        if(item.description.held){
          if(!item.heldGlyphs){node.dataset.leHeld='true';item.heldGlyphs=[...node.querySelectorAll('.cv-al-letter')];item.glyphParts=item.heldGlyphs.map(glyph=>{const vowel=/[aeiouy]/i.test(fold(glyph.textContent));glyph.dataset.leVowel=String(vowel);return{fragment:item.fragments?.find(part=>part.element.contains(glyph)),weight:vowel?1:.2};});}
          for(const [i,glyph] of item.heldGlyphs.entries()){
            const {fragment,weight}=item.glyphParts[i];
            const singing=!fragment||state.time>=fragment.t&&state.time<fragment.end;
            const strength=singing?s.hold*weight:0;
            const ripple=Math.sin(s.age*(1.8+s.drive*1.6)-i*.62);
            write(glyph,'--cv-le-glyph-y',-strength*(.014+ripple*(.006+s.drive*.01)));
            write(glyph,'--cv-le-glyph-sx',1+strength*(.035+s.drive*.07));
            write(glyph,'--cv-le-glyph-sy',1+strength*(.02+(ripple*.5+.5)*(.02+s.drive*.035)));
          }
        }
        for(const [name,value] of Object.entries({x:s.x.toFixed(4)+'em',y:s.y.toFixed(4)+'em',sx:s.sx,sy:s.sy,r:s.rotate.toFixed(4)+'deg',env:s.env,p:s.p,age:s.age,glow:s.glow,hit:s.hit,fracture:s.fracture,hold:s.hold,drive:s.drive,attack:s.attack,flutter:s.flutter,emphasis:s.emphasis}))write(node,'--cv-le-'+name,value);
        cinema?.update(item,state.time,s.drive);
      }
      for(const item of active)if(!next.has(item))clean(item);
      active=next;
    }
    return Object.freeze({setTargets,update,setOptions(value){configured=value;if(!enabled())suspend();},getState:()=>({targets:targets.length,active:active.size,words:[...active].filter(t=>t.kind!=='phrase').length,phrases:[...active].filter(t=>t.kind==='phrase').length,held:[...active].filter(t=>t.description.held).length,cinema:cinema?.getState()||null}),destroy(){clear();unwrap();targets=[];inputTargets=[];destroyed=true;}});
  }
  global.CvLyricExpression=Object.freeze({describe,sample,mount,ownsMaterial:target=>{const mode=describe({...target,kind:'word'}).mode,token=fold(target.text).replace(/^[^\p{L}]+|[^\p{L}]+$/gu,'');return scenes.has(mode)||cinemaModes.has(mode)||semanticModes.has(mode)||lexicon.get(token)==='fatal';}});
})(window);
