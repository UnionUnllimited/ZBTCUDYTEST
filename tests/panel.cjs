// Run the actual panel functions with synthetic form values and a virtual clock.
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const panel = fs.readFileSync(path.join(__dirname, '../files-common/www/cgi-bin/panel'), 'utf8').replace(/\r/g, '');

function extract(name) {
  const offset = panel.indexOf('function ' + name + '(');
  assert(offset > 0, 'missing ' + name);
  const end = panel.indexOf('\n', offset);
  if (panel.slice(offset, end).trim().endsWith('}')) return panel.slice(offset, end);
  return panel.slice(offset, panel.indexOf('\n}', offset) + 2);
}
const code = ['isAscii','isAsciiNoSpace','hasCyrillic','k24Val','saveWifi','updateSsid24',
  'updateSsid5','initSsidFields','frRequest','frWaitOnline','frSave'].map(extract).join('\n');

let passed = 0;
function check(name, ok) {
  assert.ok(ok, name);
  passed++;
}
function fixture(a, b, reply='saved') {
  const fields = {}, queue = [], posted = [], errors = [], done = [];
  let time = 0, calls = 0;
  const values = {ssid_24:a, ssid_5:b, ssid_24_suffix:'', ssid_5_suffix:'', key_24:'example01',
    key_5:'example01', wifi5Box:'', wizSsid:'', wizKey:'example01', wizPass:'', wizWanPPP:'', frWifi:''};
  for (const [id,value] of Object.entries(values)) {
    fields[id] = {value,style:{display:['wifi5Box','wizWanPPP'].includes(id) ? 'none' : 'block'}};
  }
  const g = id => fields[id];
  const ctx = vm.createContext({
    g, document:{getElementById:g,querySelectorAll:()=>[]}, _ssid5Manual:false, _ssidPfx:'Titan-',
    clearFldErrs(){}, showFldErr(id,msg){ errors.push(msg); }, pact(action,data){ posted.push({action,...data}); },
    URLSearchParams, URL, sessionStorage:{setItem(){}}, frErr(msg){ if(msg) errors.push(msg); },
    frDone(title){ done.push(title); }, frInetShow(){}, ATL_CUR_LOGIN:'example', ATL_FACTORY:'1',
    ATL_CUR_24:a, ATL_CUR_KEY:'example01', ATL_LAN_IP:'example.invalid', _frLast:{online:1}, _frPollOn:false,
    Date:{now:()=>time},
    setTimeout(cb, ms){ const event={cb,at:time+ms}; queue.push(event); return event; },
    clearTimeout(event){ const i=queue.indexOf(event); if(i>=0) queue.splice(i,1); },
    fetch(url,opts){
      calls++;
      if(reply==='saved'){
        posted.push(Object.fromEntries(opts.body));
        return Promise.resolve({url:'http://example.invalid/'});
      }
      if(reply==='unreachable') return Promise.reject(new Error('offline'));
      if(reply==='stalled') return new Promise(()=>{});
      return Promise.resolve({ok:reply!=='http',json(){
        if(reply==='malformed') return Promise.reject(new Error('invalid JSON'));
        if(reply==='body stalled') return new Promise(()=>{});
        return {online:reply==='online' || (reply==='late' && calls===3) ? 1 : 0};
      }});
    }
  });
  vm.runInContext(code, ctx, {timeout:1000});
  ctx.initSsidFields();
  async function drain(){
    for(let i=0; i<50; i++){
      await new Promise(resolve=>setImmediate(resolve));
      if(!queue.length) return {time,calls};
      const next=queue.sort((a,b)=>a.at-b.at).shift();
      time=next.at;
      next.cb();
    }
    throw new Error('timer did not terminate for '+reply);
  }
  return {ctx,g,posted,errors,done,drain};
}

async function main(){
  const limit = Number(panel.match(/id="wizSsid"[^>]+maxlength="(\d+)"/)[1]);
  check('wizard field limit', limit===23);
  for (const n of [22,23,24,25,26]) {
    const {ctx,g,posted,errors}=fixture('Titan-Home','Titan-Home-5G');
    g('wizSsid').value='x'.repeat(n);
    ctx.frSave();
    check('wizard length '+n, n<=23 ? Buffer.byteLength(posted[0].ssid_5)===n+9 :
      posted.length===0 && errors.length===1);
  }
  for(const [a,b,want] of [['Home','Home-5G','Home-5G'],['Home','Other','Other'],['Home','Home','Home-5G'],
      ['Titan-Home','Other','Titan-Other'],['Titan-Home','Titan-Home-5G','Titan-Home-5G']]){
    const {ctx,g,posted}=fixture(a,b);
    g('key_24').value='example02';
    ctx.saveWifi();
    const res=posted[0];
    check('joint change '+a+'/'+b, res.ssid_24===a && res.ssid_5===want &&
      res.key_24==='example02' && res.key_5==='example02');
  }
  for(const [prefix,n,manual,accepted] of [['Titan-',23,false,true],['Titan-',24,false,false],
      ['Titan-',26,true,true],['',29,false,true],['',30,false,false],['',32,true,true],['',33,true,false]]){
    const {ctx,g,posted}=fixture(prefix+'Old',prefix+'Old-5G');
    if(manual){ g('ssid_5_suffix').value='Other'; ctx.updateSsid5(true); }
    g('ssid_24_suffix').value='x'.repeat(n);
    ctx.updateSsid24();
    ctx.saveWifi();
    check('sheet '+prefix+n+'/'+manual,!!posted.length===accepted &&
      (!accepted || [posted[0].ssid_24,posted[0].ssid_5].every(x=>Buffer.byteLength(x)<=32)));
  }
  const f=fixture('Home','Other');
  f.g('wifi5Box').style.display='';
  f.g('key_5').value='different';
  f.ctx.saveWifi();
  check('separate keys',f.posted[0].key_5==='different');
  const short=fixture('Home','Other');
  short.g('key_24').value='abc'; short.ctx.saveWifi();
  check('short key',short.posted.length===0 && short.errors.length===1);
  for(const open of [false,true]){
    const {ctx,g,posted}=fixture('Home','Other');
    g('wizSsid').value='Home'; g('frWifi').style.display=open?'block':'none';
    ctx.frSave();
    check('wizard expanded '+open, open ? posted[0].ssid_24==='Titan-Home' && posted[0].ssid_5==='Titan-Home-5G' :
      !posted[0].ssid_24 && !posted[0].ssid_5);
  }
  for(const reply of ['online','late','offline','unreachable','malformed','http','stalled','body stalled']){
    const {ctx,done,drain}=fixture('Home','Other',reply);
    ctx.frWaitOnline(10);
    const {time,calls}=await drain();
    const success=['online','late'].includes(reply);
    check('PPPoE '+reply,done.length===1 && (done[0]==='Готово')===success &&
      calls<=(reply==='online'?1:11) && time<=54000);
  }
  console.log('Panel checks passed:',passed);
}
main().catch(e=>{ console.error(e); process.exitCode=1; });
