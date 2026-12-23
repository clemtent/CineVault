/* Matières procédurales locales. Un contexte graphique par lecteur, aucune
   horloge propre et aucun média externe : CvAnimatedLyrics fournit chaque pose. */
(function(global){
  'use strict';
  const kinds={fire:0,smoke:1,explosion:2,water:3,sky:4},cap=8;
  const clamp=(v,a,b)=>Math.max(a,Math.min(b,v));
  function seedFor(target,start){let value=2166136261;const key=target.t+':'+((target.contextOffset||0)+start)+':'+target.text;for(const c of key)value=Math.imul(value^c.charCodeAt(0),16777619);return(value>>>0)/4294967296*31;}
  const vertex='attribute vec2 position;varying vec2 uv;void main(){uv=position*.5+.5;gl_Position=vec4(position,0.,1.);}';
  const fragment=String.raw`
precision highp float;
varying vec2 uv;
uniform sampler2D grain;
uniform float age,spanX,spanY,base,width,life,seed,variant;
uniform int kind;
float hash(float n){return fract(sin(n*12.9898+seed)*43758.5453);}
float grain3(vec3 p){vec3 a=floor(p),b=fract(p);b=b*b*(3.-2.*b);vec2 q=a.xy+vec2(37.,17.)*a.z+b.xy;vec2 v=texture2D(grain,(q+.5)/256.).rg;return mix(v.r,v.g,b.z);}
float fbm(vec3 p){return .57*grain3(p)+.29*grain3(p*2.03+17.7)+.14*grain3(p*4.09+9.2);}
vec3 thermal(float h){vec3 c=mix(vec3(.16,.025,.009),vec3(.96,.22,.016),smoothstep(.05,.5,h));c=mix(c,vec3(1.,.64,.12),smoothstep(.4,.8,h));return mix(c,vec3(1.,.96,.72),smoothstep(.8,1.,h));}
vec4 fire(vec2 p){
  float t=mod(age,128.);vec3 q=vec3(p.x*3.4,p.y*2.1-t*2.5,seed+t*.26);
  float swirl=fbm(q*.6);q.x+=(swirl-.5)*1.6;
  float n=fbm(q),density=0.;
  for(int j=0;j<7;j++){
    float i=float(j),height=.76+hash(i+20.)*.77+sin(t*(2.2+hash(i)) + i)*.15;
    float center=((i+.5)/7.-.5)*width+sin(p.y*4.7-t*2.9+i)*p.y*.07+(swirl-.5)*.19;
    float taper=clamp(1.-p.y/height,0.,1.);
    float radius=(width/7.+.06)*(.13+taper*.6);
    float jet=exp(-pow(abs((p.x-center)/max(.015,radius)),1.7));
    density+=jet*pow(taper,.63);
  }
  density=clamp(density*(.45+n*.8),0.,1.);
  float edge=(1.-smoothstep(width*.49,width*.55+.12,abs(p.x)))*smoothstep(-.03,.25,p.y)*(1.-smoothstep(1.4,1.9,p.y));
  float h=clamp(density*.68+n*.25-p.y*.1,0.,1.);float a=density*edge*.83;
  vec3 c=thermal(h);float sparks=0.;
  for(int j=0;j<10;j++){float i=float(j),phase=fract(t*(.55+hash(i)*.25)+hash(i+5.));vec2 center=vec2((hash(i+2.)-.5)*width+sin(phase*4.+i)*.12,phase*1.9);float d=length((p-center)*vec2(1.,.65));sparks+=exp(-d*d*3800.)*sin(phase*3.14159);}
  c=mix(c,vec3(1.,.76,.29),clamp(sparks,0.,1.));return vec4(c,clamp(a+sparks*.85,0.,.96));
}
float cloudDensity(vec3 p,float t,bool sky){
  if(sky){
    vec3 a=(p-vec3(-width*.22,1.3,0.))/vec3(width*.39+.15,.43,.55);
    vec3 b=(p-vec3(width*.2,1.5,.12))/vec3(width*.31+.1,.62,.58);
    vec3 c=(p-vec3(width*.39,1.24,-.1))/vec3(width*.24+.1,.36,.48);
    float shape=1.-min(length(a),min(length(b),length(c)));
    float n=fbm(p*3.8+vec3(-t*.13,t*.045,seed));
    return smoothstep(-.24,.42,shape+(n-.48)*.76)*.8;
  }
  float sway=sin(p.y*2.5-t*.6)*.16+sin(p.y*4.1+t*.35)*.07;
  float wide=width*.27+.17+p.y*.15;
  float shape=exp(-pow((p.x-sway)/wide,2.)*2.5)*exp(-p.z*p.z*2.5);
  float n=fbm(vec3(p.x*2.7,p.y*1.9-t*.65,p.z*2.3+seed+t*.06));
  return smoothstep(.28,.76,n)*shape*smoothstep(-.12,.15,p.y)*(1.-smoothstep(1.6,2.45,p.y));
}
vec4 vapor(vec2 p,bool sky){
  float t=mod(age,128.),transmission=1.;vec3 color=vec3(0.);
  for(int j=0;j<10;j++){
    float z=-.85+float(j)*.17;vec3 q=vec3(p,z);float d=cloudDensity(q,t,sky);
    float lit=clamp(.55+(d-cloudDensity(q+vec3(-.07,.16,-.12),t,sky))*2.4,.12,1.);
    vec3 dark=sky?vec3(.23,.36,.49):vec3(.12,.15,.19),bright=sky?vec3(.98,.99,1.):vec3(.68,.73,.79);
    if(sky&&variant>1.5){dark=vec3(.36,.29,.38);bright=vec3(1.,.84,.68);}
    if(sky&&variant>.5&&variant<1.5){dark=vec3(.07,.11,.23);bright=vec3(.52,.65,.84);}
    float alpha=1.-exp(-d*(sky?.62:.58));color+=transmission*alpha*mix(dark,bright,lit);transmission*=1.-alpha;
  }
  float a=1.-transmission;return vec4(color/max(a,.001),a*(sky?.82:.86));
}
vec4 blast(vec2 p){
  float t=min(age,16.),r=.14+.96*(1.-exp(-t*3.9)),transmission=1.;vec3 color=vec3(0.);
  vec2 pos=vec2(p.x/max(.65,width*.47),p.y-.66-t*.055);
  for(int j=0;j<10;j++){
    float z=-1.+float(j)*.2;vec3 q=vec3(pos,z);float n=fbm(q*4.1+vec3(seed,t*-.44,t*.2));
    float rough=length(q)+(n-.5)*.65;float d=(1.-smoothstep(r-.17,r+.1,rough))*(.3+n*.85);
    float detail=grain3(q*12.+vec3(t*.3,seed,t));
    float heat=exp(-t*.95)*(1.45-rough*.7)+(n-.47)*.9*exp(-t*.22)+detail*.13*exp(-t*.3);
    float lit=clamp(.5+(n-grain3(q*4.1+vec3(-.15,.2,-.1)+vec3(seed,t*-.44,t*.2)))*1.8,.1,.95);
    vec3 smoke=mix(vec3(.055,.055,.06),vec3(.48,.43,.38),lit);
    vec3 c=mix(smoke,thermal(clamp(heat,0.,1.)),smoothstep(.12,.55,heat));
    float a=1.-exp(-d*.52);color+=transmission*a*c;transmission*=1.-a;
  }
  float a=1.-transmission;vec3 c=color/max(a,.001);
  float rr=length(vec2(pos.x,pos.y*.85)),front=exp(-pow((rr-(.18+t*1.85))/.023,2.))*exp(-t*3.2);
  float sparks=0.;
  for(int j=0;j<12;j++){float i=float(j),angle=i*2.39996+seed,velocity=.65+hash(i)*.8;vec2 center=vec2(cos(angle),sin(angle))*velocity*(1.-exp(-t*2.7));center.y-=t*t*.1;float d=length(pos-center);sparks+=exp(-d*d*5200.)*exp(-t*.65);}
  c=mix(c,vec3(1.,.71,.33),clamp(front+sparks,0.,1.));return vec4(c,clamp(a+front*.65+sparks*.8,0.,.96));
}
vec4 water(vec2 p){
  float t=mod(age,128.);vec3 c=vec3(.12,.36,.48);float a=0.;
  float ellipse=length(vec2(p.x/max(.7,width*.55),p.y/.16));
  float waves=sin(p.x*17.+t*2.4+sin(p.x*7.-t))*.5+.5;
  float caustic=pow(clamp(1.-abs(sin(p.x*10.+sin(p.y*31.+t*1.3)+t)),0.,1.),12.);
  float edge=1.-smoothstep(.84,1.03,ellipse);
  c=mix(vec3(.06,.19,.28),vec3(.68,.92,.98),waves*.38+caustic*.6);a=edge*(.12+caustic*.38);
  float ring=exp(-pow((ellipse-fract(t*.65)*1.05)/.025,2.))*(1.-fract(t*.65));a+=ring*.28;
  for(int j=0;j<6;j++){
    float i=float(j),phase=fract(t*(.38+hash(i)*.12)+hash(i+11.));
    float x=(hash(i+4.)-.5)*width*.83,y=.72-phase*phase*1.12;
    vec2 radius=vec2(.045+hash(i+9.)*.026,.06+phase*.055);vec2 q=(p-vec2(x,y))/radius;
    float d=dot(q,q);if(d<1.){
      float z=sqrt(max(0.,1.-d));vec3 normal=normalize(vec3(q*.8,z));
      float spec=pow(max(0.,dot(normal,normalize(vec3(-.4,.65,1.)))),28.);
      float fresnel=pow(1.-z,2.);vec3 glass=mix(vec3(.08,.25,.34),vec3(.67,.91,.97),fresnel*.75+z*.18)+vec3(spec*.75);
      float da=(.22+fresnel*.52+spec*.65)*(1.-smoothstep(.82,1.,d))*smoothstep(0.,.09,phase);
      c=mix(c,glass,da/max(a+da,.001));a=a+da*(1.-a);
    }
  }
  return vec4(c,clamp(a,0.,.9));
}
void main(){
  vec2 p=vec2((uv.x-.5)*spanX,uv.y*spanY-base);vec4 result;
  if(kind==0)result=fire(p);else if(kind==1)result=vapor(p,false);else if(kind==2)result=blast(p);else if(kind==3)result=water(p);else result=vapor(p,true);
  float edge=smoothstep(0.,.035,uv.x)*smoothstep(0.,.035,uv.y)*(1.-smoothstep(.965,1.,uv.x))*(1.-smoothstep(.965,1.,uv.y));
  float a=result.a*edge*life;gl_FragColor=vec4(result.rgb*a,a);
}`;
  function mount(root,options={}){
    const doc=root.ownerDocument,win=doc.defaultView||global;
    let targets=[],active=0,draws=0,destroyed=false,gl=null,canvas=null,program=null,buffer=null,texture=null,uniforms={},failed=false,lastDraw=-Infinity,lastTime=null,configured=options.semanticEffects;
    if(doc!==global.document&&!doc.getElementById('cv-lyric-natural-style'))try{const sheet=global.document.getElementById('cv-lyric-natural-style')?.sheet;if(sheet){const style=doc.createElement('style');style.id='cv-lyric-natural-style';style.textContent=[...sheet.cssRules].map(r=>r.cssText).join('\n');doc.head.append(style);}}catch(_){}
    const shader=(type,source)=>{const s=gl.createShader(type);gl.shaderSource(s,source);gl.compileShader(s);if(!gl.getShaderParameter(s,gl.COMPILE_STATUS)){const error=gl.getShaderInfoLog(s);gl.deleteShader(s);throw new Error(error);}return s;};
    function init(){
      if(gl||failed||destroyed)return;
      canvas=doc.createElement('canvas');canvas.className='cv-lyric-natural';canvas.setAttribute('aria-hidden','true');canvas.hidden=true;
      try{
        gl=canvas.getContext('webgl',{alpha:true,premultipliedAlpha:true,antialias:false,depth:false,stencil:false,preserveDrawingBuffer:true,powerPreference:'low-power'});
        if(!gl)throw new Error('WebGL indisponible');
        const vs=shader(gl.VERTEX_SHADER,vertex),fs=shader(gl.FRAGMENT_SHADER,fragment);program=gl.createProgram();gl.attachShader(program,vs);gl.attachShader(program,fs);gl.linkProgram(program);gl.deleteShader(vs);gl.deleteShader(fs);
        if(!gl.getProgramParameter(program,gl.LINK_STATUS))throw new Error(gl.getProgramInfoLog(program));
        gl.useProgram(program);buffer=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,buffer);gl.bufferData(gl.ARRAY_BUFFER,new Float32Array([-1,-1,1,-1,-1,1,1,1]),gl.STATIC_DRAW);const location=gl.getAttribLocation(program,'position');gl.enableVertexAttribArray(location);gl.vertexAttribPointer(location,2,gl.FLOAT,false,0,0);
        const noise=new Uint8Array(256*256),data=new Uint8Array(256*256*4);let value=0x7e2a4b31;
        for(let i=0;i<noise.length;i++){value^=value<<13;value^=value>>>17;value^=value<<5;noise[i]=value&255;}
        for(let y=0;y<256;y++)for(let x=0;x<256;x++){const i=y*256+x;data[i*4]=noise[i];data[i*4+1]=noise[((y+17)&255)*256+((x+37)&255)];data[i*4+3]=255;}
        texture=gl.createTexture();gl.bindTexture(gl.TEXTURE_2D,texture);gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,256,256,0,gl.RGBA,gl.UNSIGNED_BYTE,data);
        for(const [key,value] of [[gl.TEXTURE_MIN_FILTER,gl.LINEAR],[gl.TEXTURE_MAG_FILTER,gl.LINEAR],[gl.TEXTURE_WRAP_S,gl.REPEAT],[gl.TEXTURE_WRAP_T,gl.REPEAT]])gl.texParameteri(gl.TEXTURE_2D,key,value);
        for(const name of ['age','spanX','spanY','base','width','life','seed','variant','kind'])uniforms[name]=gl.getUniformLocation(program,name);
        gl.uniform1i(gl.getUniformLocation(program,'grain'),0);gl.enable(gl.BLEND);gl.blendFunc(gl.ONE,gl.ONE_MINUS_SRC_ALPHA);gl.clearColor(0,0,0,0);
        canvas.addEventListener('webglcontextlost',lost);root.append(canvas);
      }catch(error){failed=true;dispose();console.warn('Paroles : rendu naturel indisponible, effets de secours conservés.',error.message);}
    }
    function lost(event){event.preventDefault();failed=true;root.removeAttribute('data-natural-render');if(canvas)canvas.hidden=true;active=0;}
    function dispose(){if(canvas)canvas.removeEventListener('webglcontextlost',lost);if(gl){if(texture)gl.deleteTexture(texture);if(buffer)gl.deleteBuffer(buffer);if(program)gl.deleteProgram(program);gl.getExtension('WEBGL_lose_context')?.loseContext();}canvas?.remove();gl=null;canvas=null;program=buffer=texture=null;}
    function clear(preserve=false){const painted=active>0||canvas&&!canvas.hidden;active=0;if(!preserve&&root.hasAttribute('data-natural-render'))root.removeAttribute('data-natural-render');if(painted&&gl&&!gl.isContextLost())gl.clear(gl.COLOR_BUFFER_BIT);if(canvas&&!canvas.hidden)canvas.hidden=true;}
    function enabled(){try{const value=typeof configured==='function'?configured():configured;return value!==false&&value?.enabled!==false&&options.getAnimationsEnabled?.()!==false;}catch(_){return false;}}
    function setTargets(input){
      clear();targets=[];
      for(const target of (input||[]).slice(0,3072)){
        if(!target.element||!Number.isFinite(target.t)||!Number.isFinite(target.end)||target.end<=target.t)continue;
        const matches=global.CvLyricWordEffects?.detect(target.text,target.context||target.text,target.contextOffset||0)||[];
        for(const m of matches)if(m.category in kinds)targets.push({...target,category:m.category,start:m.start,stop:m.end,variant:m.variant,seed:seedFor(target,m.start)});
        for(const m of String(target.text).matchAll(/[\p{L}\p{M}]+(?:['’][\p{L}\p{M}]+)*/gu)){
          const d=global.CvLyricExpression?.describe({...target,text:m[0],context:target.context||target.text,contextOffset:(target.contextOffset||0)+m.index,kind:'word'});
          if(d?.mode==='sky')targets.push({...target,category:'sky',start:m.index,stop:m.index+m[0].length,variant:d.variant,seed:seedFor(target,m.index)});
        }
        if(targets.length>=2048)break;
      }
      if(targets.length&&enabled())init();
    }
    function rangeFor(item){
      const walker=doc.createTreeWalker(item.element,win.NodeFilter?.SHOW_TEXT||4);let node,offset=0,start,end;
      while((node=walker.nextNode())){const finish=offset+node.length;if(!start&&item.start<finish)start={node,offset:item.start-offset};if(item.stop<=finish){end={node,offset:item.stop-offset};break;}offset=finish;}
      if(!start||!end)return null;const range=doc.createRange();range.setStart(start.node,start.offset);range.setEnd(end.node,end.offset);return range.getBoundingClientRect();
    }
    function update(state={}){
      if(destroyed)return;
      if(!enabled()||state.reducedMotion||state.visible===false||doc.hidden||!Number.isFinite(state.time)){clear();return;}
      if(!gl&&targets.length&&!failed)init();
      if(!gl||failed||gl.isContextLost())return;
      const now=win.performance.now();if(state.playing&&!state.seek&&lastTime!==null&&Math.abs(state.time-lastTime)<1&&now-lastDraw<32)return;
      lastDraw=now;lastTime=state.time;
      // Aucun mot concerné : ne pas forcer une mise en page du lecteur vide.
      const visibleTargets=[];
      for(const item of targets){
        if(state.time<item.t||state.time>=item.end||!item.element.isConnected)continue;
        let value;try{const settings=typeof configured==='function'?configured():configured;value=(settings?.categories||settings)?.[item.category];}catch(_){value=false;}
        if(value!==false)visibleTargets.push(item);
      }
      if(!visibleTargets.length){clear(true);if(root.dataset.naturalRender!=='true')root.dataset.naturalRender='true';return;}
      const bounds=root.getBoundingClientRect(),items=[];if(!bounds.width||!bounds.height){clear();return;}
      for(const item of visibleTargets){
        if(items.length>=cap)break;
        const rect=rangeFor(item);if(!rect?.width||!rect.height||rect.bottom<bounds.top||rect.top>bounds.bottom||rect.right<bounds.left||rect.left>bounds.right)continue;
        items.push({item,rect});
      }
      if(!items.length){clear(true);if(root.dataset.naturalRender!=='true')root.dataset.naturalRender='true';return;}
      const scale=Math.min(1,1440/bounds.width,1000/bounds.height,Math.sqrt(1100000/(bounds.width*bounds.height)));
      const w=Math.max(1,Math.round(bounds.width*scale)),h=Math.max(1,Math.round(bounds.height*scale));if(canvas.width!==w||canvas.height!==h){canvas.width=w;canvas.height=h;}
      gl.clear(gl.COLOR_BUFFER_BIT);gl.useProgram(program);gl.bindTexture(gl.TEXTURE_2D,texture);
      for(const {item,rect} of items){
        const unit=rect.height,left=rect.left-bounds.left-unit*.38,top=rect.top-bounds.top-unit*1.2,ww=rect.width+unit*.76,hh=unit*2.58;
        gl.viewport(Math.round(left*scale),Math.round((bounds.height-top-hh)*scale),Math.max(1,Math.round(ww*scale)),Math.max(1,Math.round(hh*scale)));
        const age=Math.max(0,state.time-item.t),attack=clamp(age/.18,0,1),release=clamp((item.end-state.time)/.2,0,1);
        const values={age,spanX:ww/unit,spanY:hh/unit,base:.38,width:rect.width/unit,life:attack*release,seed:item.seed,variant:item.variant==='night'?1:item.variant==='dusk'?2:0};
        for(const [key,value] of Object.entries(values))gl.uniform1f(uniforms[key],value);gl.uniform1i(uniforms.kind,kinds[item.category]);gl.drawArrays(gl.TRIANGLE_STRIP,0,4);
      }
      active=items.length;draws++;if(canvas.hidden)canvas.hidden=false;if(root.dataset.naturalRender!=='true')root.dataset.naturalRender='true';
    }
    return Object.freeze({setTargets,update,clear,setOptions(value){configured=value;if(!enabled())clear();else if(targets.length)init();},available:()=>!!gl&&!failed&&!gl.isContextLost(),getState:()=>({backend:gl&&!failed?'webgl':'fallback',active,draws,candidates:targets.length,width:canvas?.width||0,height:canvas?.height||0,independentFrame:false}),destroy(){if(destroyed)return;destroyed=true;clear();dispose();targets=[];}});
  }
  global.CvLyricNaturalEffects=Object.freeze({mount});
})(window);
