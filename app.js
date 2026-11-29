(()=>{
const $=s=>document.querySelector(s);
const N=4, ZERO=60/66;
const fmt=t=>{t=Math.max(0,t);const m=Math.floor(t/60),s=Math.floor(t%60);return m+':'+String(s).padStart(2,'0')};
const fmt1=t=>{t=Math.max(0,t);return fmt(t)+'.'+Math.floor((t%1)*10)};
const clamp=(v,a,b)=>Math.max(a,Math.min(b,v));

/* ---------- saved settings ---------- */
const ls={get(k,d){try{const v=localStorage.getItem(k);return v==null?d:JSON.parse(v)}catch(e){return d}},
          set(k,v){try{localStorage.setItem(k,JSON.stringify(v))}catch(e){}}};
const defTrack=i=>({name:'Track '+(i+1),vol:ZERO,pan:0,mute:false,solo:false,hpf:0,low:0,mid:0,freq:.5,high:0,drive:0,comp:0,char:0});
const defSong=()=>({tracks:[0,1,2,3].map(defTrack),armed:0,bookmark:null,bpm:120,beats:4,click:false,clickVol:.7,countIn:1,preroll:2,loop:{on:false,a:0,b:0,snap:true}});
function fixSong(s){const d=defSong();s={...d,...(s||{})};s.tracks=[0,1,2,3].map(i=>({...defTrack(i),...((s.tracks||[])[i]||{})}));s.loop={...d.loop,...(s.loop||{})};return s}
let songs=ls.get('qp.songs',null);                     // {list:[{id,name}], current}
const dev={input:'',latMs:0,monitor:false,...ls.get('qp.device',{})};
let S=defSong(), songId=null;                          // the open song's settings (a blank one until loaded)
let saveT=null;
const save=()=>{clearTimeout(saveT);saveT=setTimeout(()=>{ls.set('qp.song.'+songId,S);ls.set('qp.songs',songs);ls.set('qp.device',dev)},250)};

/* ---------- audio storage (IndexedDB, on this phone) ---------- */
let idb=null;
function openDB(){return new Promise(res=>{try{const r=indexedDB.open('quatre-pistes',1);r.onupgradeneeded=()=>r.result.createObjectStore('tracks');r.onsuccess=()=>res(r.result);r.onerror=()=>res(null)}catch(e){res(null)}})}
function idbPut(k,v){return new Promise(res=>{try{if(!idb)return res();const tx=idb.transaction('tracks','readwrite');v?tx.objectStore('tracks').put(v,k):tx.objectStore('tracks').delete(k);tx.oncomplete=tx.onerror=()=>res()}catch(e){res()}})}
function idbGet(k){return new Promise(res=>{try{if(!idb)return res(null);const r=idb.transaction('tracks').objectStore('tracks').get(k);r.onsuccess=()=>res(r.result||null);r.onerror=()=>res(null)}catch(e){res(null)}})}
const data=[null,null,null,null], abuf=[null,null,null,null], undo={track:null,prev:null};
const saveTrack=i=>idbPut(songId+':'+i,data[i]?{pcm:data[i].pcm,sr:data[i].sr}:null);

/* ---------- maths ---------- */
const faderGain=p=>p<=.01?0:Math.pow(10,(66*p-60)/20);
const faderDb=p=>{if(p<=.01)return '−∞';const d=66*p-60;return (d>0.05?'+':'')+d.toFixed(1)};
const hpfHz=v=>v<=.005?10:20*Math.pow(20,v);
const midHz=v=>200*Math.pow(25,v);
const charHz=v=>20000*Math.pow(.25,v);
const curves={};
function curve(d){if(d<.01)return null;const k=Math.round(d*40);if(curves[k])return curves[k];const n=2048,c=new Float32Array(n),a=1+k*.6,nm=Math.tanh(a);for(let i=0;i<n;i++){const x=i/(n-1)*2-1;c[i]=Math.tanh(a*x)/nm}return curves[k]=c}
function resample(pcm,from,to){if(from===to)return pcm;const len=Math.round(pcm.length*to/from),out=new Float32Array(len),r=from/to;for(let i=0;i<len;i++){const x=i*r,j=Math.floor(x),f=x-j;out[i]=(pcm[j]||0)*(1-f)+(pcm[j+1]||0)*f}return out}
const duration=()=>data.reduce((m,d)=>d?Math.max(m,d.pcm.length/d.sr):m,0);
const soloOn=()=>S.tracks.some(t=>t.solo);
const beatDur=()=>60/S.bpm, barDur=()=>beatDur()*S.beats;

/* ---------- engine ---------- */
let ctx=null,master=null,chains=[],clickBus=null;
function buildChain(c,dest,live){
  const n={c,live};
  n.input=c.createGain();
  n.hp=c.createBiquadFilter();n.hp.type='highpass';n.hp.Q.value=.707;
  n.lo=c.createBiquadFilter();n.lo.type='lowshelf';n.lo.frequency.value=150;
  n.mid=c.createBiquadFilter();n.mid.type='peaking';n.mid.Q.value=.9;
  n.hi=c.createBiquadFilter();n.hi.type='highshelf';n.hi.frequency.value=7000;
  n.drv=c.createWaveShaper();n.drv.oversample='2x';
  n.chr=c.createBiquadFilter();n.chr.type='lowpass';n.chr.Q.value=.5;   // CHAR: tape-style top-end roll-off
  n.warm=c.createBiquadFilter();n.warm.type='lowshelf';n.warm.frequency.value=220;
  n.comp=c.createDynamicsCompressor();n.comp.knee.value=8;n.comp.attack.value=.004;n.comp.release.value=.18;
  n.makeup=c.createGain();n.fader=c.createGain();n.mute=c.createGain();n.rec=c.createGain();
  const seq=[n.input,n.hp,n.lo,n.mid,n.hi,n.drv,n.chr,n.warm,n.comp,n.makeup,n.fader,n.mute,n.rec];
  if(c.createStereoPanner){n.pan=c.createStereoPanner();seq.push(n.pan)}
  for(let i=0;i<seq.length-1;i++)seq[i].connect(seq[i+1]);
  const last=seq[seq.length-1];last.connect(dest);
  if(live){n.an=c.createAnalyser();n.an.fftSize=512;n.buf=new Float32Array(512);last.connect(n.an)}
  return n;
}
function setp(n,param,v){if(n.live)param.setTargetAtTime(v,n.c.currentTime,.012);else param.value=v}
function apply(n,t,solo){
  setp(n,n.hp.frequency,hpfHz(t.hpf));
  setp(n,n.lo.gain,t.low*12);setp(n,n.mid.gain,t.mid*12);setp(n,n.mid.frequency,midHz(t.freq));setp(n,n.hi.gain,t.high*12);
  n.drv.curve=curve(Math.max(t.drive,t.char*.25));
  setp(n,n.chr.frequency,charHz(t.char));setp(n,n.warm.gain,t.char*3);
  setp(n,n.comp.threshold,-40*t.comp);setp(n,n.comp.ratio,1+7*t.comp);setp(n,n.makeup.gain,Math.pow(10,t.comp*10/20));
  setp(n,n.fader.gain,faderGain(t.vol));
  setp(n,n.mute.gain,(t.mute||(solo&&!t.solo))?0:1);
  if(n.pan)setp(n,n.pan.pan,t.pan);
}
function applyAll(){if(!ctx)return;const s=soloOn();chains.forEach((n,i)=>apply(n,S.tracks[i],s))}
function ensureCtx(){
  if(!ctx){
    const AC=window.AudioContext||window.webkitAudioContext,o={latencyHint:'interactive'},r=micRate();
    if(r)o.sampleRate=r;
    try{ctx=new AC(o)}catch(e){ctx=new AC({latencyHint:'interactive'})}
    ctxMic=!!stream;
    master=ctx.createGain();master.connect(ctx.destination);
    clickBus=ctx.createGain();clickBus.connect(ctx.destination);   // straight out: never in a bounce
    chains=[0,1,2,3].map(()=>buildChain(ctx,master,true));applyAll();
  }
  if(ctx.state!=='running')ctx.resume();
}
function getBuf(i){const d=data[i];if(!d||!d.pcm.length)return null;if(!abuf[i]){const b=ctx.createBuffer(1,d.pcm.length,d.sr);b.getChannelData(0).set(d.pcm);abuf[i]=b}return abuf[i]}

/* ---------- transport ---------- */
// Playback is a list of segments: {t: context time it starts, p: song time at that moment, e: song time it ends}.
// Normal play is one endless segment. A loop adds a new segment, scheduled ahead, each time the last one ends,
// so the audio and the click repeat with no gap. p0/t0 are the first segment (used for recording and count-in).
let playing=false,t0=0,p0=0,srcs=[],head=0,looping=false,segs=[],clickedUntil=0;
const loopOK=()=>S.loop.on&&S.loop.b-S.loop.a>.05;
const ctxAt=st=>t0+(st-p0);
function segAt(ct){let s=segs[0];for(const x of segs)if(x.t<=ct)s=x;return s}
const songAt=ct=>{const s=segAt(ct);return s.p+(ct-s.t)};
const now=()=>{if(!playing)return head;const s=segAt(ctx.currentTime);return Math.max(s.p,s.p+(ctx.currentTime-s.t))};
function playSeg(sg){for(let i=0;i<N;i++){const b=getBuf(i);if(!b||sg.p>=b.duration)continue;const s=ctx.createBufferSource();s.buffer=b;s.connect(chains[i].input);
  s.start(sg.t,sg.p);if(isFinite(sg.e))s.stop(sg.t+(sg.e-sg.p));s.onended=()=>{const k=srcs.indexOf(s);if(k>=0)srcs.splice(k,1);try{s.disconnect()}catch(e){}};srcs.push(s)}}
function stopSources(){srcs.slice().forEach(s=>{s.onended=null;try{s.stop()}catch(e){}try{s.disconnect()}catch(e){}});srcs=[]}
function startAt(pos,delay,noLoop){
  p0=Math.max(0,pos);
  looping=!noLoop&&loopOK();
  if(looping&&(p0>=S.loop.b))p0=S.loop.a;                     // past the loop: start at its beginning
  t0=ctx.currentTime+delay;playing=true;
  segs=[{t:t0,p:p0,e:looping?S.loop.b:Infinity}];playSeg(segs[0]);clickedUntil=ctx.currentTime;
}
function play(){ensureCtx();if(playing)return;startAt(head,.03);ui()}
function stop(){if(!playing)return;if(rec)endRecord();head=now();stopSources();playing=false;looping=false;ui()}
function seek(t){t=Math.max(0,t);if(rec)endRecord();if(playing){stopSources();startAt(t,.03)}else head=t;ui()}
const restartIfPlaying=()=>{if(playing&&!rec)seek(now())};

/* ---------- metronome ---------- */
let lastBeatShown=-1;
function blip(at,accent){
  const o=ctx.createOscillator(),g=ctx.createGain();o.type='square';o.frequency.value=accent?1760:1100;
  const v=S.clickVol*(accent?.5:.32);g.gain.setValueAtTime(0,at);g.gain.linearRampToValueAtTime(v,at+.001);g.gain.exponentialRampToValueAtTime(.0001,at+.035);
  o.connect(g);g.connect(clickBus);o.start(at);o.stop(at+.04);
}
function countIn(endAt,bars){const bd=beatDur(),n=bars*S.beats;for(let i=0;i<n;i++)blip(endAt-(n-i)*bd,i%S.beats===0)}
function scheduler(){
  if(!ctx||!playing)return;
  const horizon=ctx.currentTime+.15;
  if(looping){                                                   // queue the next pass of the loop
    let last=segs[segs.length-1];
    while(last.t+(last.e-last.p)<horizon+.1){const ns={t:last.t+(last.e-last.p),p:S.loop.a,e:S.loop.b};segs.push(ns);playSeg(ns);last=ns}
    while(segs.length>4&&segs[1].t<=ctx.currentTime)segs.shift();
  }
  if(S.click){
    const bd=beatDur();
    for(const sg of segs){
      const from=Math.max(clickedUntil,sg.t),to=Math.min(horizon,sg.t+(sg.e-sg.p));if(to<=from)continue;
      for(let k=Math.ceil((sg.p+(from-sg.t))/bd-1e-6);;k++){const st=k*bd,at=sg.t+(st-sg.p);if(at>=to||st>=sg.e)break;if(at>=from-1e-6)blip(Math.max(at,ctx.currentTime),((k%S.beats)+S.beats)%S.beats===0)}
    }
  }
  clickedUntil=horizon;
}
setInterval(scheduler,25);

/* ---------- microphone, monitoring, recording ---------- */
let stream=null,micNode=null,sink=null,proc=null,monGain=null,inAn=null,inBuf=null,rec=null,waiting=false;
// Two ways to open the mic. Studio asks iOS for no processing; standard lets iOS process it like a call.
// Some iPhones give silence in studio mode, so the mic test and a silent take can switch to standard.
async function openMic(){
  const c=dev.micMode==='std'?{}:{echoCancellation:false,noiseSuppression:false,autoGainControl:false};
  if(dev.input)c.deviceId={exact:dev.input};
  const ask=c=>navigator.mediaDevices.getUserMedia({audio:Object.keys(c).length?c:true});
  let s;
  try{s=await ask(c)}
  catch(e){if(!dev.input)throw e;dev.input='';save();delete c.deviceId;s=await ask(c)}
  const t=s.getAudioTracks()[0];
  if(t&&t.muted)await new Promise(r=>{t.addEventListener('unmute',r,{once:true});setTimeout(r,1200)});   // iOS starts some mics muted for a moment
  return s;
}
const stopRecorder=mr=>new Promise(r=>{let d=false;const fin=()=>{if(!d){d=true;r()}};if(mr.state==='inactive')return fin();mr.addEventListener('stop',fin);setTimeout(fin,1500);try{mr.stop()}catch(e){fin()}});
// iOS gives a silent mic to an audio engine that was started before the mic opened, or that runs at a
// different sample rate from it. So once the mic is open, the engine is rebuilt to match if needed.
let ctxMic=false;
const micRate=()=>{try{return stream&&stream.getAudioTracks()[0].getSettings().sampleRate||0}catch(e){return 0}};
async function ensureMic(){
  if(!stream){
    if(!navigator.mediaDevices||!navigator.mediaDevices.getUserMedia)throw new Error('nomic');
    try{if(navigator.audioSession)navigator.audioSession.type='play-and-record'}catch(e){}
    stream=await openMic();listInputs();
  }
  const r=micRate();
  if(ctx&&(!ctxMic||(r&&r!==ctx.sampleRate)))rebuildCtx();
  ensureCtx();
  await wake();
  if(!micNode){
    micNode=ctx.createMediaStreamSource(stream);
    inAn=ctx.createAnalyser();inAn.fftSize=512;inBuf=new Float32Array(512);micNode.connect(inAn);
    monGain=ctx.createGain();monGain.gain.value=dev.monitor?1:0;micNode.connect(monGain);monGain.connect(ctx.destination);
  }
  if(!sink){sink=ctx.createGain();sink.gain.value=0;sink.connect(ctx.destination)}
}
// iOS can pause the audio engine when the mic or headphones change. Try to wake it; if it won't, build a fresh one.
async function wake(){
  if(!ctx)return;
  const tryResume=()=>Promise.race([ctx.resume().catch(()=>{}),new Promise(r=>setTimeout(r,700))]);
  if(ctx.state!=='running')await tryResume();
  if(ctx.state!=='running'){rebuildCtx();await tryResume()}
}
function rebuildCtx(){
  const was=playing&&!rec?now():null;
  if(playing){stopSources();playing=false;looping=false}
  [micNode,monGain,inAn].forEach(n=>{try{n&&n.disconnect()}catch(e){}});micNode=monGain=inAn=null;
  try{ctx&&ctx.close()}catch(e){}
  ctx=null;sink=null;for(let i=0;i<N;i++)abuf[i]=null;
  ensureCtx();
  if(was!=null){startAt(was,.05);ui()}                              // keep playing where it was
}
async function resetAudio(){
  if(rec)endRecord();stop();dropMic();
  try{if(ctx)ctx.close()}catch(e){}ctx=null;sink=null;ctxMic=false;for(let i=0;i<N;i++)abuf[i]=null;
  try{await ensureMic()}catch(e){ensureCtx();micBlocked(e);return}
  renderInputs();ui();toast('Audio reset. Recording from '+(liveLabel()||'the mic')+'.');
}
document.addEventListener('pointerdown',()=>{if(ctx&&ctx.state!=='running')ctx.resume().catch(()=>{})},true);
document.addEventListener('visibilitychange',()=>{if(!document.hidden&&ctx&&ctx.state!=='running')ctx.resume().catch(()=>{})});
function dropMic(){if(stream){stream.getTracks().forEach(t=>t.stop());stream=null}[micNode,monGain,inAn].forEach(n=>{try{n&&n.disconnect()}catch(e){}});micNode=monGain=inAn=null}
const LOG=[];
function logE(where,e){LOG.push(new Date().toTimeString().slice(0,8)+' '+where+': '+(e&&e.name?e.name+' '+(e.message||''):String(e)));if(LOG.length>15)LOG.shift()}
window.addEventListener('error',e=>logE('error',e.message));
window.addEventListener('unhandledrejection',e=>logE('promise',e.reason));
const micBlocked=e=>{logE('mic',e);toast(e&&e.name==='NotAllowedError'?'Microphone access is off. Turn it on in Settings → Safari → Microphone, then try again.':'The mic didn’t open ('+((e&&e.name)||'unknown')+'). Try IN → Mic test.')};

async function toggleRecord(){
  ensureCtx();
  if(waiting)return;
  if(rec){endRecord();if(playing)seek(now());return}
  const a=S.armed;
  if(a==null){toast('Arm a track first: tap R on a strip.');return}
  waiting=true;
  try{await ensureMic()}catch(e){waiting=false;micBlocked(e);return}
  waiting=false;
  proc=ctx.createScriptProcessor(4096,1,1);micNode.connect(proc);proc.connect(sink);
  const lat=(ctx.outputLatency||0)+(ctx.baseLatency||0)+(dev.latMs||0)/1000;
  let from,until=null;
  if(playing){
    from=now();if(looping&&from<S.loop.b)until=S.loop.b;          // punch in during a loop: punch out at its end
    if(looping){const keep=from;stopSources();startAt(keep,.02,true);from=keep}
  }else{
    if(loopOK()){head=S.loop.a;until=S.loop.b}                     // loop on: record just the loop
    from=head;
    if(S.countIn>0){const d=S.countIn*barDur();startAt(head,d,true);countIn(t0,S.countIn)}   // clicks first, then the tape rolls
    else startAt(head-(S.preroll||0),.05,true);                    // hear a little before the punch point
  }
  rec={track:a,chunks:[],place:null,from,until,peak:0,mr:null,mrPlace:null};
  try{if(window.MediaRecorder){const mr=new MediaRecorder(stream),r0=rec;mr.parts=[];
    mr.ondataavailable=e=>{if(e.data&&e.data.size)mr.parts.push(e.data)};
    mr.onstart=()=>{r0.mrPlace=songAt(ctx.currentTime)-lat};
    mr.start(250);rec.mr=mr}}catch(e){logE('recorder start',e)}
  const g=chains[a].rec.gain;g.cancelScheduledValues(0);g.setValueAtTime(g.value,ctx.currentTime);g.setValueAtTime(0,Math.max(ctx.currentTime,ctxAt(from)));
  proc.onaudioprocess=e=>{if(!rec)return;const x=e.inputBuffer.getChannelData(0);
    if(rec.place==null)rec.place=songAt(ctx.currentTime-x.length/ctx.sampleRate)-lat;
    rec.chunks.push(new Float32Array(x))};
  ui();
}
// Cut a take to the recorded section: drop count-in and pre-roll, stop at the loop end.
function placeTake(pcm,sr,place,r){
  const skip=Math.round((r.from-place)*sr);
  let take=pcm,start=Math.round(place*sr);
  if(skip>0){take=pcm.subarray(Math.min(skip,pcm.length));start=Math.round(r.from*sr)}
  if(start<0){take=take.subarray(Math.min(-start,take.length));start=0}
  if(r.until!=null){const max=Math.round(r.until*sr)-start;if(max>0&&take.length>max)take=take.subarray(0,max)}
  let pk=0;for(let i=0;i<take.length;i+=8){const v=Math.abs(take[i]);if(v>pk)pk=v}
  return {take,start,ok:take.length>sr*.05&&pk>=1e-5,empty:take.length<=sr*.05};
}
function endRecord(){
  const r=rec;rec=null;
  if(proc){proc.onaudioprocess=null;try{micNode.disconnect(proc)}catch(e){}try{proc.disconnect()}catch(e){}proc=null}
  const g=chains[r.track].rec.gain;g.cancelScheduledValues(0);setp(chains[r.track],g,1);
  const len=r.chunks.reduce((s,c)=>s+c.length,0);
  let res=null;
  if(r.place!=null&&len){const pcm=new Float32Array(len);let o=0;r.chunks.forEach(c=>{pcm.set(c,o);o+=c.length});res=placeTake(pcm,ctx.sampleRate,r.place,r)}
  if(res&&res.ok){writeTake(r.track,res.take,res.start,ctx.sampleRate);toast('Take saved on '+S.tracks[r.track].name+'.');if(r.mr)try{r.mr.stop()}catch(e){}}
  else if(r.mr)fromRecorder(r);                                    // the engine heard nothing: use the backup recording
  else if(!res||!res.empty)toast('That take was silent. Tap IN → Reset audio and try again.');
  ui();
}
async function decodeAudio(ab){return new Promise((res,rej)=>{const p=ctx.decodeAudioData(ab,res,rej);if(p&&p.then)p.then(res,rej)})}
function toMono(b){const m=new Float32Array(b.length);for(let c=0;c<b.numberOfChannels;c++){const d=b.getChannelData(c);for(let i=0;i<d.length;i++)m[i]+=d[i]/b.numberOfChannels}return m}
function silentBoth(){
  if(dev.micMode!=='std'){dev.micMode='std';save();dropMic();ensureMic().catch(()=>{});toast('The mic sent silence, so I switched it to standard mode. Record the take again.')}
  else toast('The mic sent silence again. Tap IN → Mic test and send me a screenshot.');
}
async function fromRecorder(r){
  status('Saving take…');
  try{
    const mr=r.mr;
    await stopRecorder(mr);
    const blob=new Blob(mr.parts,{type:mr.mimeType||'audio/mp4'});
    if(!blob.size)throw new Error('empty');
    const b=await decodeAudio(await blob.arrayBuffer());
    const res=placeTake(toMono(b),b.sampleRate,r.mrPlace!=null?r.mrPlace:r.from,r);
    status('');
    if(res.ok){writeTake(r.track,res.take,res.start,b.sampleRate);toast('Take saved on '+S.tracks[r.track].name+'.')}
    else silentBoth();
  }catch(e){logE('backup recorder',e);status('');silentBoth()}
  ui();
}
function writeTake(i,take,start,sr){
  const old=data[i];const oldPcm=old?resample(old.pcm,old.sr,sr):new Float32Array(0);
  undo.track=i;undo.prev=old;
  const out=new Float32Array(Math.max(oldPcm.length,start+take.length));out.set(oldPcm);out.set(take,start);
  data[i]={pcm:out,sr};abuf[i]=null;saveTrack(i);renderStrips();
}

/* ---------- inputs ---------- */
const latIn=$('#latIn');
let inputs=[];                                                   // [{id,label}]
const short=l=>((l||'Mic').replace(/microphone/i,'').trim().split(/\s+/)[0]||'Mic').slice(0,8);
const liveLabel=()=>stream&&stream.getAudioTracks()[0]?stream.getAudioTracks()[0].label:'';
async function listInputs(){
  try{const devs=(await navigator.mediaDevices.enumerateDevices()).filter(d=>d.kind==='audioinput'&&d.deviceId&&d.deviceId!=='default');
    inputs=devs.map((d,i)=>({id:d.deviceId,label:d.label||''}))}catch(e){inputs=[]}
  renderInputs();ui();
}
function renderInputs(){
  const L=$('#inList');if(!L)return;L.textContent='';
  const named=inputs.filter(d=>d.label);
  $('#inFind').hidden=named.length>0;
  const live=liveLabel();
  named.forEach(d=>{const b=document.createElement('button');b.className='box btn inopt';b.textContent=d.label;
    const on=dev.input?dev.input===d.id:(live&&live===d.label);b.setAttribute('aria-pressed',!!on);
    b.onclick=()=>pickInput(d.id);L.append(b)});
  $('#inLive').textContent=live||'not open yet';
  $('#monToggle').setAttribute('aria-pressed',dev.monitor);$('#monToggle').textContent=dev.monitor?'ON':'OFF';
  latIn.value=dev.latMs||0;$('#latNote').textContent=(dev.latMs||0)+' ms';
}
async function pickInput(id){
  if(rec){toast('Punch out before switching inputs.');return}
  dev.input=id;save();dropMic();
  try{await ensureMic()}catch(e){micBlocked(e);return}
  const live=liveLabel(),want=(inputs.find(d=>d.id===id)||{}).label;
  renderInputs();ui();
  toast(want&&live&&live!==want?'iOS kept '+live+'. Disconnect it to use '+want+'.':'Recording from '+(live||want)+'.');
}
$('#inFind').onclick=async()=>{try{await ensureMic()}catch(e){micBlocked(e);return}await listInputs()};
$('#inBtn').onclick=()=>{if(openSheet('inputSheet')){renderInputs();if(stream||inputs.some(d=>d.label))listInputs()}};
$('#monToggle').onclick=async()=>{
  dev.monitor=!dev.monitor;save();
  if(dev.monitor){try{await ensureMic()}catch(e){dev.monitor=false;save();renderInputs();micBlocked(e);return}toast('Monitoring on. Use headphones, or it will feed back.')}
  if(monGain)monGain.gain.setTargetAtTime(dev.monitor?1:0,ctx.currentTime,.02);
  renderInputs();ui();
};
if(navigator.mediaDevices&&navigator.mediaDevices.addEventListener)navigator.mediaDevices.addEventListener('devicechange',()=>{listInputs();if(!rec)wake()});
$('#inReset').onclick=resetAudio;
$('#inTest').onclick=micTest;
const VERSION='v8';
const peakDb=a=>{let p=0;for(let i=0;i<a.length;i++){const v=Math.abs(a[i]);if(v>p)p=v}return p>0?(20*Math.log10(p)).toFixed(1)+' dB':'silent'};
async function micTest(){
  const out=$('#testOut'),L=[];const w=t=>{L.push(t);out.textContent=L.join('\n')};
  out.hidden=false;$('#inTest').disabled=true;const was=dev.micMode||'raw';
  try{
    if(rec)endRecord();stop();
    w('Version '+VERSION+(navigator.standalone?' · home screen':' · Safari')+' · mode now: '+(was==='std'?'standard':'studio'));
    ensureCtx();await wake();
    w('Engine '+ctx.state+', '+ctx.sampleRate+' Hz');
    const res={};
    for(const mode of ['raw','std']){
      const name=mode==='std'?'Standard':'Studio';
      dev.micMode=mode;dropMic();
      try{await ensureMic()}catch(e){w(name+': mic would not open ('+(e.name||e)+')');continue}
      const tr=stream.getAudioTracks()[0];
      w(name+': '+tr.label+(tr.muted?' (MUTED)':'')+' · engine '+ctx.state+' '+ctx.sampleRate+' Hz · talk for 2 s…');
      let calls=0,pk=0,an=0;const pr=ctx.createScriptProcessor(4096,1,1);
      pr.onaudioprocess=e=>{calls++;const x=e.inputBuffer.getChannelData(0);for(let i=0;i<x.length;i+=4){const v=Math.abs(x[i]);if(v>pk)pk=v}};
      micNode.connect(pr);pr.connect(sink);
      const parts=[];let mr=null;try{mr=new MediaRecorder(stream);mr.ondataavailable=e=>{if(e.data&&e.data.size)parts.push(e.data)};mr.start(250)}catch(e){}
      const poll=setInterval(()=>{if(!inAn)return;inAn.getFloatTimeDomainData(inBuf);for(let i=0;i<inBuf.length;i++){const v=Math.abs(inBuf[i]);if(v>an)an=v}},50);
      await new Promise(r=>setTimeout(r,2000));
      clearInterval(poll);pr.onaudioprocess=null;try{micNode.disconnect(pr)}catch(e){}try{pr.disconnect()}catch(e){}
      const db=v=>v>0?(20*Math.log10(v)).toFixed(0)+' dB':'silent';
      w('  meter '+db(an)+' · engine '+calls+' blocks, '+db(pk));
      let rp='n/a';
      if(mr){await stopRecorder(mr);const blob=new Blob(parts,{type:mr.mimeType||'audio/mp4'});rp=blob.size+' bytes';
        if(blob.size){try{const b=await decodeAudio(await blob.arrayBuffer());rp+=', '+peakDb(toMono(b))}catch(e){rp+=', decode failed'}}}
      w('  recorder '+rp);
      res[mode]=Math.max(an,pk);
    }
    const best=res.raw>1e-4?'raw':res.std>1e-4?'std':null;
    dev.micMode=best||was;save();dropMic();await ensureMic().catch(()=>{});
    w(best?'→ Using '+(best==='std'?'standard':'studio')+' mode. Try recording now.':'→ Both modes were silent.');
  }catch(e){logE('mic test',e);w('Stopped: '+(e.name||'')+' '+(e.message||e));dev.micMode=was;save()}
  if(LOG.length)w('Errors:\n'+LOG.join('\n'));
  w('Screenshot this and send it to Claude.');
  $('#inTest').disabled=false;
}
latIn.oninput=()=>{dev.latMs=+latIn.value;$('#latNote').textContent=dev.latMs+' ms';save()};

/* ---------- import ---------- */
const fileIn=$('#fileIn');
fileIn.onchange=async()=>{const f=fileIn.files[0];fileIn.value='';if(!f)return;ensureCtx();
  const a=S.armed;if(a==null){toast('Arm a track first, then import.');return}
  try{const b=await decodeAudio(await f.arrayBuffer());const m=toMono(b);
    stop();writeTake(a,m,Math.round(head*b.sampleRate),b.sampleRate);closeSheets();toast('Imported into '+S.tracks[a].name+' at '+fmt(head)+'.');ui();
  }catch(e){toast("That file couldn't be read. Try .m4a, .mp3 or .wav.")}};

/* ---------- bounce ---------- */
function wav(chs,sr){const n=chs[0].length,c=chs.length,b=new DataView(new ArrayBuffer(44+n*c*2));const w=(o,s)=>{for(let i=0;i<s.length;i++)b.setUint8(o+i,s.charCodeAt(i))};
  w(0,'RIFF');b.setUint32(4,36+n*c*2,true);w(8,'WAVE');w(12,'fmt ');b.setUint32(16,16,true);b.setUint16(20,1,true);b.setUint16(22,c,true);b.setUint32(24,sr,true);b.setUint32(28,sr*c*2,true);b.setUint16(32,c*2,true);b.setUint16(34,16,true);w(36,'data');b.setUint32(40,n*c*2,true);
  let o=44;for(let i=0;i<n;i++)for(let k=0;k<c;k++){const v=clamp(chs[k][i],-1,1);b.setInt16(o,v<0?v*32768:v*32767,true);o+=2}return new Uint8Array(b.buffer)}
const CRC=(()=>{const t=new Uint32Array(256);for(let n=0;n<256;n++){let c=n;for(let k=0;k<8;k++)c=c&1?0xEDB88320^(c>>>1):c>>>1;t[n]=c>>>0}return t})();
const crc32=u=>{let c=0xFFFFFFFF;for(let i=0;i<u.length;i++)c=CRC[(c^u[i])&255]^(c>>>8);return (c^0xFFFFFFFF)>>>0};
function zip(files){const enc=new TextEncoder(),parts=[],cd=[];let off=0;
  for(const f of files){const name=enc.encode(f.name),crc=crc32(f.data),sz=f.data.length;
    const h=new DataView(new ArrayBuffer(30));h.setUint32(0,0x04034b50,true);h.setUint16(4,20,true);h.setUint16(12,0x21,true);h.setUint32(14,crc,true);h.setUint32(18,sz,true);h.setUint32(22,sz,true);h.setUint16(26,name.length,true);
    parts.push(new Uint8Array(h.buffer),name,f.data);
    const c=new DataView(new ArrayBuffer(46));c.setUint32(0,0x02014b50,true);c.setUint16(4,20,true);c.setUint16(6,20,true);c.setUint16(14,0x21,true);c.setUint32(16,crc,true);c.setUint32(20,sz,true);c.setUint32(24,sz,true);c.setUint16(28,name.length,true);c.setUint32(42,off,true);
    cd.push(new Uint8Array(c.buffer),name);off+=30+name.length+sz}
  const cdSize=cd.reduce((s,p)=>s+p.length,0);const e=new DataView(new ArrayBuffer(22));e.setUint32(0,0x06054b50,true);e.setUint16(8,files.length,true);e.setUint16(10,files.length,true);e.setUint32(12,cdSize,true);e.setUint32(16,off,true);
  return new Blob([...parts,...cd,new Uint8Array(e.buffer)],{type:'application/zip'})}
const safe=s=>(s||'song').replace(/[^\w\- ]+/g,'').trim().replace(/\s+/g,'-')||'song';
async function offerFile(blob,name){
  const file=new File([blob],name,{type:'application/zip'});
  if(navigator.canShare&&navigator.canShare({files:[file]})){try{await navigator.share({files:[file],title:name});return 'shared'}catch(e){if(e&&e.name==='AbortError')return 'cancelled'}}
  const a=document.createElement('a');a.href=URL.createObjectURL(blob);a.download=name;document.body.append(a);a.click();setTimeout(()=>{URL.revokeObjectURL(a.href);a.remove()},4000);return 'downloaded';
}
async function bounce(){
  const dur=duration();if(!dur){toast('Nothing to bounce yet.');return}
  stop();status('Rendering mix…');
  try{
    const sr=44100,oc=new OfflineAudioContext(2,Math.ceil((dur+.5)*sr),sr),s=soloOn();
    data.forEach((d,i)=>{if(!d)return;const n=buildChain(oc,oc.destination,false);apply(n,S.tracks[i],s);const b=oc.createBuffer(1,d.pcm.length,d.sr);b.getChannelData(0).set(d.pcm);const src=oc.createBufferSource();src.buffer=b;src.connect(n.input);src.start(0)});
    const out=await oc.startRendering();
    const files=[{name:'mix.wav',data:wav([out.getChannelData(0),out.getChannelData(1)],sr)}];
    data.forEach((d,i)=>{if(d)files.push({name:(i+1)+'-'+safe(S.tracks[i].name)+'-dry.wav',data:wav([d.pcm],d.sr)})});
    status('');
    const r=await offerFile(zip(files),safe(songName())+'.zip');
    if(r!=='cancelled')toast('Mix and '+(files.length-1)+' track'+(files.length>2?'s':'')+' ready.');
  }catch(e){status('');toast('The bounce didn’t finish. Try again.')}
}

/* ---------- controls ---------- */
function dbl(el,fn){let last=0;el.addEventListener('pointerdown',()=>{const t=performance.now();if(t-last<300){fn();last=0}else last=t})}
function knob(host,o){
  const wrap=document.createElement('div');wrap.className='knobwrap'+(o.third?' third':'');
  const k=document.createElement('div');k.className='knob';k.tabIndex=0;k.setAttribute('role','slider');k.setAttribute('aria-label',o.label);
  k.innerHTML='<svg viewBox="0 0 48 48"><path class="arc"/><circle class="face" cx="24" cy="24" r="20"/><line class="ptr" x1="24" y1="24" x2="24" y2="7"/></svg>';
  wrap.append(k);
  if(o.showLabel!==false){const lab=document.createElement('label');lab.textContent=o.label.toUpperCase();wrap.append(lab)}
  let out=null;if(o.out){out=document.createElement('output');wrap.append(out)}
  const arc=k.querySelector('.arc'),ptr=k.querySelector('.ptr');
  const pt=a=>{const r=(a-90)*Math.PI/180;return [24+22.5*Math.cos(r),24+22.5*Math.sin(r)]};
  function draw(){const v=o.get(),f=(v-o.min)/(o.max-o.min),ang=-135+270*f;
    ptr.setAttribute('x1',24+Math.sin(ang*Math.PI/180)*6);ptr.setAttribute('y1',24-Math.cos(ang*Math.PI/180)*6);
    ptr.setAttribute('x2',24+Math.sin(ang*Math.PI/180)*17);ptr.setAttribute('y2',24-Math.cos(ang*Math.PI/180)*17);
    const fz=(o.def-o.min)/(o.max-o.min),a0=-135+270*Math.min(f,fz),a1=-135+270*Math.max(f,fz);
    if(a1-a0<2)arc.setAttribute('d','');else{const [x0,y0]=pt(a0),[x1,y1]=pt(a1);arc.setAttribute('d','M'+x0+' '+y0+' A22.5 22.5 0 '+(a1-a0>180?1:0)+' 1 '+x1+' '+y1)}
    k.setAttribute('aria-valuenow',v.toFixed(2));if(out)out.textContent=o.out(v)}
  let sy=0,sv=0;
  k.addEventListener('pointerdown',e=>{k.setPointerCapture(e.pointerId);sy=e.clientY;sv=o.get()});
  k.addEventListener('pointermove',e=>{if(!k.hasPointerCapture(e.pointerId))return;o.set(clamp(sv+(sy-e.clientY)/170*(o.max-o.min),o.min,o.max));draw()});
  dbl(k,()=>{o.set(o.def);draw()});
  k.addEventListener('keydown',e=>{const st=(o.max-o.min)/40;if(e.key==='ArrowUp'||e.key==='ArrowRight'){o.set(Math.min(o.max,o.get()+st));draw();e.preventDefault()}if(e.key==='ArrowDown'||e.key==='ArrowLeft'){o.set(Math.max(o.min,o.get()-st));draw();e.preventDefault()}});
  host.append(wrap);draw();return draw;
}
function fader(host,i){
  const f=document.createElement('div');f.className='fader';f.tabIndex=0;f.setAttribute('role','slider');
  f.innerHTML='<div class="slot"></div><div class="zero"></div><div class="cap"></div>';host.append(f);
  const cap=f.querySelector('.cap'),zero=f.querySelector('.zero'),pad=18;
  function draw(){const h=f.clientHeight-pad*2,v=S.tracks[i].vol;cap.style.top=(pad+(1-v)*h)+'px';zero.style.top=(pad+(1-ZERO)*h)+'px';
    f.setAttribute('aria-label',S.tracks[i].name+' level');f.setAttribute('aria-valuetext',faderDb(v)+' dB');$('#db'+i).textContent=faderDb(v)+' dB'}
  let sy=0,sv=0;
  f.addEventListener('pointerdown',e=>{f.setPointerCapture(e.pointerId);sy=e.clientY;sv=S.tracks[i].vol});
  f.addEventListener('pointermove',e=>{if(!f.hasPointerCapture(e.pointerId))return;S.tracks[i].vol=clamp(sv+(sy-e.clientY)/(f.clientHeight-pad*2),0,1);changed();draw()});
  dbl(f,()=>{S.tracks[i].vol=ZERO;changed();draw()});
  f.addEventListener('keydown',e=>{if(e.key==='ArrowUp'||e.key==='ArrowDown'){S.tracks[i].vol=clamp(S.tracks[i].vol+(e.key==='ArrowUp'?.02:-.02),0,1);changed();draw();e.preventDefault()}});
  return draw;
}
const changed=()=>{applyAll();save()};

/* ---------- mixer ---------- */
const mixer=$('#mixer'),strips=[],faderDraws=[],panDraws=[],meters=[];
for(let i=0;i<N;i++){
  const s=document.createElement('div');s.className='strip';
  s.innerHTML='<button class="shead" aria-label="Track '+(i+1)+' settings"><span class="num">'+(i+1)+'</span><span class="nm"></span><span class="has" hidden></span></button>';
  s.querySelector('.shead').onclick=()=>openDetail(i);
  panDraws[i]=knob(s,{get:()=>S.tracks[i].pan,set:v=>{S.tracks[i].pan=v;changed()},min:-1,max:1,def:0,label:'Pan',showLabel:false});
  const fw=document.createElement('div');fw.className='fadewrap';s.append(fw);
  faderDraws[i]=fader(fw,i);
  const m=document.createElement('div');m.className='meter';m.innerHTML='<i></i>';fw.append(m);meters[i]=m.firstChild;
  const db=document.createElement('div');db.className='db';db.id='db'+i;s.append(db);
  const arm=document.createElement('button');arm.className='box arm';arm.textContent='R';s.append(arm);
  arm.onclick=()=>{if(rec){toast('Punch out before changing the armed track.');return}S.armed=S.armed===i?null:i;save();ui();if(S.armed!=null)ensureMic().catch(micBlocked)};
  const ms=document.createElement('div');ms.className='ms';ms.innerHTML='<button class="box m">M</button><button class="box s">S</button>';s.append(ms);
  ms.querySelector('.m').onclick=()=>{S.tracks[i].mute=!S.tracks[i].mute;changed();ui()};
  ms.querySelector('.s').onclick=()=>{S.tracks[i].solo=!S.tracks[i].solo;changed();ui()};
  mixer.append(s);strips[i]=s;
}
function renderStrips(){strips.forEach((s,i)=>{const t=S.tracks[i];
  s.querySelector('.nm').textContent=t.name==='Track '+(i+1)?'':t.name;s.querySelector('.has').hidden=!data[i];
  s.querySelector('.arm').setAttribute('aria-pressed',S.armed===i);s.querySelector('.m').setAttribute('aria-pressed',t.mute);s.querySelector('.s').setAttribute('aria-pressed',t.solo)})}
const redrawControls=()=>{faderDraws.forEach(d=>d());panDraws.forEach(d=>d())};

/* ---------- sheets ---------- */
const sheets=['detail','tempo','loopSheet','inputSheet','songs','menu','help'].map(id=>$('#'+id));
function closeSheets(){sheets.forEach(s=>s.hidden=true);redrawControls();ui()}
function openSheet(id){const el=$('#'+id),was=!el.hidden;sheets.forEach(s=>s.hidden=true);el.hidden=was;if(was)redrawControls();ui();return !was}
document.querySelectorAll('[data-close]').forEach(b=>b.onclick=closeSheets);

let detailTrack=0;
const trackName=$('#trackName');
function openDetail(i){
  if(!openSheet('detail')&&detailTrack===i)return;
  $('#detail').hidden=false;detailTrack=i;const t=S.tracks[i];
  trackName.value=t.name;const d=data[i];$('#detailLen').textContent=d?fmt(d.pcm.length/d.sr):'empty';
  const g=$('#knobgrid');g.textContent='';
  const pm=v=>(v>0?'+':'')+(v*12).toFixed(1)+' dB';
  const K=(label,key,min,max,def,out,third)=>knob(g,{get:()=>t[key],set:v=>{t[key]=v;changed();if(key==='pan')panDraws[i]()},min,max,def,label,out,third});
  K('Pan','pan',-1,1,0,v=>Math.abs(v)<.02?'C':(v<0?'L':'R')+Math.round(Math.abs(v)*100));
  K('Comp','comp',0,1,0,v=>v<.01?'off':(1+7*v).toFixed(1)+':1');
  K('HPF','hpf',0,1,0,v=>v<=.005?'off':Math.round(hpfHz(v))+' Hz');
  K('Lo','low',-1,1,0,pm);
  K('Mid','mid',-1,1,0,pm,true);
  K('Frq','freq',0,1,.5,v=>{const h=midHz(v);return h>=1000?(h/1000).toFixed(1)+' kHz':Math.round(h)+' Hz'},true);
  K('Hi','high',-1,1,0,pm,true);
  K('Drive','drive',0,1,0,v=>Math.round(v*100)+'%');
  K('Char','char',0,1,0,v=>v<.01?'clean':Math.round(v*100)+'% tape');
}
trackName.oninput=()=>{S.tracks[detailTrack].name=trackName.value.trim()||('Track '+(detailTrack+1));save();renderStrips()};
trackName.onkeydown=e=>{if(e.key==='Enter')trackName.blur()};

/* tempo sheet */
function seg(host,vals,label,get,set){host.textContent='';vals.forEach(v=>{const b=document.createElement('button');b.className='box';b.textContent=label(v);b.setAttribute('aria-pressed',get()===v);b.onclick=()=>{set(v);save();seg(host,vals,label,get,set);ui()};host.append(b)})}
function renderTempo(){
  $('#bpmVal').textContent=S.bpm;$('#clickVol').value=S.clickVol;
  seg($('#beatsSeg'),[2,3,4,6],v=>v+'/4',()=>S.beats,v=>{S.beats=v});
  seg($('#countSeg'),[0,1,2],v=>v?v+' bar':'Off',()=>S.countIn,v=>{S.countIn=v});
  seg($('#preSeg'),[0,2,4],v=>v?v+' s':'Off',()=>S.preroll,v=>{S.preroll=v});
}
const setBpm=v=>{const old=barDur();S.bpm=clamp(Math.round(v),30,300);if(S.loop.snap&&S.loop.b>S.loop.a){const k=barDur()/old;S.loop.a*=k;S.loop.b*=k}save();renderTempo();restartIfPlaying();ui()};
$('#bpmDown').onclick=()=>setBpm(S.bpm-1);$('#bpmUp').onclick=()=>setBpm(S.bpm+1);
let taps=[];
$('#tapBtn').onclick=()=>{const t=performance.now();taps=taps.filter(x=>t-x<2500);taps.push(t);if(taps.length>=2){const gaps=taps.slice(1).map((x,i)=>x-taps[i]);setBpm(60000/(gaps.reduce((a,b)=>a+b)/gaps.length))}};
$('#clickVol').oninput=e=>{S.clickVol=+e.target.value;save()};
$('#tempoBtn').onclick=()=>{if(openSheet('tempo'))renderTempo()};
$('#clickBtn').onclick=()=>{ensureCtx();S.click=!S.click;save();ui()};

/* loop */
const barOf=t=>Math.round(t/barDur())+1;
const snapT=t=>S.loop.snap?Math.max(0,Math.round(t/barDur())*barDur()):Math.max(0,t);
const minLoop=()=>S.loop.snap?barDur():.25;
const loopLabel=()=>S.loop.snap?'bars '+barOf(S.loop.a)+'–'+(barOf(S.loop.b)-1):fmt1(S.loop.a)+'–'+fmt1(S.loop.b);
function renderLoop(){$('#loopA').textContent=fmt1(S.loop.a)+(S.loop.snap?' (bar '+barOf(S.loop.a)+')':'');$('#loopB').textContent=fmt1(S.loop.b);
  $('#loopToggle').setAttribute('aria-pressed',S.loop.on);$('#loopToggle').textContent=S.loop.on?'ON':'OFF';
  $('#snapToggle').setAttribute('aria-pressed',S.loop.snap);$('#snapToggle').textContent=S.loop.snap?'ON':'OFF';
  const bars=Math.round((S.loop.b-S.loop.a)/barDur());
  seg($('#lenSeg'),[1,2,4,8],v=>String(v),()=>S.loop.b>S.loop.a&&Math.abs((S.loop.b-S.loop.a)-v*barDur())<.01?v:-1,v=>{S.loop.b=S.loop.a+v*barDur();restartIfPlaying();renderLoop()})}
function loopChanged(){save();restartIfPlaying();ui()}
$('#loopBtn').onclick=()=>{
  if(!S.loop.on&&!(S.loop.b-S.loop.a>.05)){const bd=barDur();S.loop.a=Math.floor(now()/bd)*bd;S.loop.b=S.loop.a+4*bd;S.loop.snap=true}
  S.loop.on=!S.loop.on;loopChanged();
  if(S.loop.on)toast('Looping '+loopLabel()+'. Drag the ends on the bar below to change it.');
  if(!$('#loopSheet').hidden)renderLoop();
};
$('#setA').onclick=()=>{S.loop.a=snapT(now());if(S.loop.b-S.loop.a<minLoop())S.loop.b=S.loop.a+4*barDur();loopChanged();renderLoop()};
$('#setB').onclick=()=>{const b=snapT(now());if(b-S.loop.a<minLoop()){toast('The end has to be after the start.');return}S.loop.b=b;loopChanged();renderLoop()};
$('#loopToggle').onclick=()=>{if(!S.loop.on&&!(S.loop.b-S.loop.a>.05)){toast('Set a start and end first.');return}S.loop.on=!S.loop.on;loopChanged();renderLoop()};
$('#snapToggle').onclick=()=>{S.loop.snap=!S.loop.snap;if(S.loop.snap){S.loop.a=snapT(S.loop.a);S.loop.b=Math.max(S.loop.a+barDur(),snapT(S.loop.b))}loopChanged();renderLoop()};
$('#mLoop').onclick=()=>{openSheet('loopSheet');renderLoop()};

/* songs */
const songName=()=>(songs.list.find(s=>s.id===songId)||{}).name||'Song';
let delArmed=null;
function renderSongs(){
  const L=$('#songList');L.textContent='';
  songs.list.forEach(sg=>{
    const row=document.createElement('div');row.className='song';
    const open=document.createElement('button');open.className='box open';open.textContent=sg.name;open.setAttribute('aria-current',sg.id===songId);
    open.onclick=()=>{if(sg.id===songId){renameSong();return}loadSong(sg.id).then(closeSheets)};
    const del=document.createElement('button');del.className='box del'+(delArmed===sg.id?' armed':'');del.textContent=delArmed===sg.id?'DELETE':'✕';del.setAttribute('aria-label','Delete '+sg.name);
    del.onclick=async()=>{if(songs.list.length===1){toast('Keep at least one song.');return}if(delArmed!==sg.id){delArmed=sg.id;renderSongs();return}
      delArmed=null;for(let i=0;i<N;i++)await idbPut(sg.id+':'+i,null);try{localStorage.removeItem('qp.song.'+sg.id)}catch(e){}
      songs.list=songs.list.filter(x=>x.id!==sg.id);if(sg.id===songId)await loadSong(songs.list[0].id);save();renderSongs()};
    row.append(open,del);L.append(row)});
}
function renameSong(){const row=[...$('#songList').children].find(r=>r.querySelector('[aria-current="true"]'));if(!row)return;
  const inp=document.createElement('input');inp.value=songName();inp.maxLength=32;inp.className='box';inp.style.cssText='height:48px;padding:0 12px;font:inherit;font-size:.84rem;width:100%';
  row.firstChild.replaceWith(inp);inp.focus();inp.select();
  const done=()=>{const v=inp.value.trim();if(v){songs.list.find(s=>s.id===songId).name=v;save();$('#songBtn').textContent=v}renderSongs()};
  inp.onblur=done;inp.onkeydown=e=>{if(e.key==='Enter')inp.blur()}}
$('#songBtn').onclick=()=>{delArmed=null;if(openSheet('songs'))renderSongs()};
$('#newSong').onclick=async()=>{const id='s'+Date.now().toString(36);let n=songs.list.length+1;while(songs.list.some(s=>s.name==='Song '+n))n++;
  songs.list.push({id,name:'Song '+n});ls.set('qp.song.'+id,defSong());await loadSong(id);renderSongs();toast('New song started. Tap its name to rename it.')};

async function loadSong(id){
  if(playing)stop();
  songId=id;songs.current=id;S=fixSong(ls.get('qp.song.'+id,null));
  for(let i=0;i<N;i++){const v=await idbGet(id+':'+i);data[i]=v&&v.pcm?{pcm:v.pcm,sr:v.sr}:null;abuf[i]=null}
  undo.track=null;undo.prev=null;head=0;
  $('#songBtn').textContent=songName();applyAll();renderStrips();redrawControls();save();ui();
}

/* menu */
function menuState(){const a=S.armed;$('#mUndo').disabled=undo.track==null;$('#mUndoNote').textContent=undo.track==null?'':'('+S.tracks[undo.track].name+')';
  $('#mClear').disabled=a==null||!data[a];$('#mClearNote').textContent=a==null?'':'('+S.tracks[a].name+')';$('#mImport').disabled=a==null;$('#mBounce').disabled=!duration()}
$('#menuBtn').onclick=()=>{clearArmed=false;$('#mClear').textContent='ERASE';if(openSheet('menu'))menuState()};
$('#helpBtn').onclick=()=>openSheet('help');
$('#mBounce').onclick=()=>{closeSheets();bounce()};
$('#mImport').onclick=()=>fileIn.click();
$('#mUndo').onclick=()=>{if(undo.track==null)return;stop();const i=undo.track;data[i]=undo.prev;abuf[i]=null;saveTrack(i);undo.track=null;undo.prev=null;closeSheets();toast('Last take removed.')};
let clearArmed=false;
$('#mClear').onclick=()=>{const a=S.armed;if(a==null||!data[a])return;if(!clearArmed){clearArmed=true;$('#mClear').textContent='SURE?';return}
  clearArmed=false;stop();undo.track=a;undo.prev=data[a];data[a]=null;abuf[a]=null;saveTrack(a);closeSheets();toast(S.tracks[a].name+' erased. Undo is in the menu.')};

/* transport buttons */
const bPlay=$('#bPlay');let holdT=null,held=false;
bPlay.addEventListener('pointerdown',()=>{held=false;holdT=setTimeout(()=>{held=true;ensureCtx();S.bookmark=now();save();toast('Bookmark at '+fmt(S.bookmark)+'.');ui()},550)});
bPlay.addEventListener('pointerup',()=>{clearTimeout(holdT);if(!held)playing?stop():play()});
bPlay.addEventListener('pointerleave',()=>clearTimeout(holdT));
bPlay.addEventListener('click',e=>{if(e.detail===0)playing?stop():play()});
bPlay.addEventListener('contextmenu',e=>e.preventDefault());
$('#bStart').onclick=()=>{const t=now();seek(S.bookmark!=null&&t>S.bookmark+.3?S.bookmark:0)};
$('#bBack').onclick=()=>seek(now()-15);
$('#bFwd').onclick=()=>seek(now()+15);
$('#bRec').onclick=toggleRecord;
document.addEventListener('keydown',e=>{if(e.target.closest('input,select,.knob,.fader,button'))return;if(e.code==='Space'){e.preventDefault();playing?stop():play()}if(e.key==='r')toggleRecord()});

const scrub=$('#scrub');
let frozenSpan=null;
const span=()=>frozenSpan||Math.max(duration()*1.08,now(),S.loop.b*1.15,10);   // the bar fits the song, so a short loop is easy to grab
const scrubTo=e=>{const r=scrub.getBoundingClientRect();return clamp((e.clientX-r.left)/r.width,0,1)*span()};
let scrubbing=false,scrubPos=0,dragEnd=null;
scrub.addEventListener('pointerdown',e=>{
  scrub.setPointerCapture(e.pointerId);
  const r=scrub.getBoundingClientRect(),x=e.clientX-r.left,sp=span();
  if(S.loop.b-S.loop.a>.05){const xa=S.loop.a/sp*r.width,xb=S.loop.b/sp*r.width,da=Math.abs(x-xa),db=Math.abs(x-xb);
    if(Math.min(da,db)<22){dragEnd=db<=da?'b':'a';frozenSpan=sp;return}}
  scrubbing=true;scrubPos=scrubTo(e);if(!playing)head=scrubPos});
scrub.addEventListener('pointermove',e=>{
  if(dragEnd){const t=snapT(scrubTo(e)),m=minLoop();
    if(dragEnd==='a')S.loop.a=Math.min(t,S.loop.b-m);else S.loop.b=Math.max(t,S.loop.a+m);
    $('#status').textContent='Loop '+loopLabel();return}
  if(!scrubbing)return;scrubPos=scrubTo(e);if(!playing)head=scrubPos});
scrub.addEventListener('pointerup',()=>{
  if(dragEnd){dragEnd=null;frozenSpan=null;loopChanged();if(!$('#loopSheet').hidden)renderLoop();return}
  if(!scrubbing)return;scrubbing=false;seek(scrubPos)});
scrub.addEventListener('keydown',e=>{if(e.key==='ArrowLeft')seek(now()-5);if(e.key==='ArrowRight')seek(now()+5)});

/* ---------- toast, status ---------- */
let toastT=null;
function toast(msg){const t=$('#toast');t.textContent=msg;t.hidden=false;clearTimeout(toastT);toastT=setTimeout(()=>t.hidden=true,2200)}
let statusOverride='';
function status(s){statusOverride=s;ui()}

function ui(){
  if(!S)return;
  renderStrips();
  bPlay.setAttribute('aria-pressed',playing);bPlay.textContent=playing?'STOP':'PLAY';
  const counting=rec&&ctx&&ctx.currentTime<ctxAt(rec.from);
  const rb=$('#bRec');rb.setAttribute('aria-pressed',!!rec&&!counting);rb.classList.toggle('wait',!!counting);
  $('#clickBtn').setAttribute('aria-pressed',S.click);
  $('#tempoBtn').textContent='♩'+S.bpm+' · '+S.beats+'/4';
  $('#loopBtn').setAttribute('aria-pressed',S.loop.on);
  $('#inBtn').textContent='IN: '+short(liveLabel()||(inputs.find(d=>d.id===dev.input)||{}).label||'Mic')+(dev.monitor?' ◉':'');
  const st=$('#status');
  if(statusOverride)st.textContent=statusOverride;
  else if(counting)st.textContent='Count-in…';
  else if(rec)st.textContent='Recording '+S.tracks[rec.track].name+(rec.until!=null?' · stops at the loop end':' · tap ■ to punch out');
  else if(S.armed==null)st.textContent='Tap R on a strip to arm it';
  else if(!duration())st.textContent=S.tracks[S.armed].name+' armed · tap the red square to record';
  else st.textContent=S.tracks[S.armed].name+' armed'+(S.loop.on?' · loop '+loopLabel()+' · ● records just the loop':'');
}

/* ---------- frame loop ---------- */
function tick(){
  if(S){
    const dur=duration();
    if(rec&&rec.until!=null&&now()>=rec.until+.15){endRecord();stopSources();playing=false;head=S.loop.a;ui()}   // loop take done
    else if(playing&&!rec&&!looping&&now()>=dur+.05&&ctx.currentTime>t0){stopSources();playing=false;head=dur;ui()}
    const t=now(),sp=span(),shown=scrubbing?scrubPos:t;
    $('#tNow').textContent=fmt(shown);$('#tLeft').textContent='-'+fmt(Math.max(0,dur-shown));
    $('#scrubHead').style.left=(shown/sp*100)+'%';
    const mk=$('#scrubMark');mk.hidden=S.bookmark==null;if(S.bookmark!=null)mk.style.left=(S.bookmark/sp*100)+'%';
    const lp=$('#scrubLoop');lp.hidden=!(S.loop.b>S.loop.a);if(!lp.hidden){lp.style.left=(S.loop.a/sp*100)+'%';lp.style.width=((S.loop.b-S.loop.a)/sp*100)+'%';lp.style.opacity=S.loop.on?1:.45;const la=$('#lhA'),lb=$('#lhB');la.style.left=lp.style.left;lb.style.left=((S.loop.b)/sp*100)+'%'}
    $('#lhA').hidden=$('#lhB').hidden=lp.hidden;
    scrub.setAttribute('aria-valuemax',sp.toFixed(1));scrub.setAttribute('aria-valuenow',shown.toFixed(1));
    // beat light and count-in status
    if(ctx&&playing){const b=Math.floor(songAt(ctx.currentTime)/beatDur());if(b!==lastBeatShown){lastBeatShown=b;$('#beatDot').classList.add('on');setTimeout(()=>$('#beatDot').classList.remove('on'),90);if(rec)ui()}}
    // meters: playback per track, the mic on the armed track while recording or monitoring
    let inPk=0;if(inAn&&S.armed!=null){inAn.getFloatTimeDomainData(inBuf);for(let j=0;j<inBuf.length;j+=2){const v=Math.abs(inBuf[j]);if(v>inPk)inPk=v}}
    for(let i=0;i<N;i++){let pk=0;
      if(S.armed===i&&inAn)pk=inPk;
      else if(ctx&&playing){const n=chains[i];n.an.getFloatTimeDomainData(n.buf);for(let j=0;j<n.buf.length;j+=2){const v=Math.abs(n.buf[j]);if(v>pk)pk=v}}
      const db=pk>0?20*Math.log10(pk):-60,h=clamp((db+60)/60,0,1);meters[i].style.height=(h*100)+'%';meters[i].classList.toggle('hot',db>-3)}
  }
  requestAnimationFrame(tick);
}

/* ---------- start ---------- */
window.addEventListener('resize',redrawControls);
if('serviceWorker' in navigator&&location.protocol==='https:')navigator.serviceWorker.register('sw.js').catch(()=>{});
try{navigator.storage&&navigator.storage.persist&&navigator.storage.persist()}catch(e){}
(async()=>{
  idb=await openDB();
  if(!songs||!songs.list||!songs.list.length){
    // first start, or moving over from the first version (one session, tracks stored as 0-3)
    songs={list:[{id:'s1',name:'Song 1'}],current:'s1'};
    const old=ls.get('quatre.params',null),s=defSong();
    if(old&&Array.isArray(old.tracks))old.tracks.forEach((t,i)=>{s.tracks[i]={...s.tracks[i],...t}});
    if(old){s.armed=old.armed??0;s.bookmark=old.bookmark??null;if(old.latMs)dev.latMs=old.latMs;if(old.input)dev.input=old.input}
    ls.set('qp.song.s1',s);
    for(let i=0;i<N;i++){const v=await idbGet(i);if(v&&v.pcm){await idbPut('s1:'+i,v);await idbPut(i,null)}}
    ls.set('qp.songs',songs);
  }
  await loadSong(songs.list.some(s=>s.id===songs.current)?songs.current:songs.list[0].id);
  requestAnimationFrame(tick);
})();
})();
