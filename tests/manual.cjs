// Integration test of the embedded manual, printed label and panel.
// Requires playwright and Chromium. Responses come from this checkout only.
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const {chromium} = require('playwright');
const www = path.join(__dirname, '../files-common/www');
const read = file => fs.readFileSync(path.join(www, file), 'utf8').replace(/\r/g, '');
const base = 'http://192.0.2.1';
const panel = read('cgi-bin/panel');
const g = {
  ES_24_SSID:'Titan-TEST', ES_5_SSID:'Titan-TEST-5G', ES_24_SUFFIX:'TEST', ES_24_KEY:'sampleKey1',
  ES_5_KEY:'sampleKey1', ES_CUR_24:'Titan-TEST', ES_CUR_5:'Titan-TEST-5G', ES_CUR_LOGIN:'admin',
  ES_CUR_24_JS:'Titan-TEST', ES_24_KEY_JS:'sampleKey1', ES_LAN_IP:'192.0.2.1',
  SETUP_DONE:'1', FACTORY:'1', SUPPORT:'0', DEFAULT_WARN:'0', VPN_TGL:'on', ST_INET:'Подключён',
  HERO_TITLE:'Всё работает', BYPASS_ACT:'bypass_disable', BYPASS_LABEL:'Включён', BYPASS_BTN:'Отключить VPN',
  LINK_SUB:'https://t.me/titan_routers_bot', ES_VPN_ROW:'Авто', GUEST_SAVE_LABEL:'Включить гостевую сеть',
  PW_OPTIONS:'<option value="auto" selected>Авто (самый быстрый)</option><option value="p-1">Sample</option>'
};
// The CGI template is an unquoted shell heredoc. Substitute only synthetic values.
function renderPanel(setup) {
  const values = {...g,SETUP_DONE:setup ? '0':'1'};
  const template = panel.split('cat <<HTML\n').pop().split('\nHTML\n')[0];
  assert.ok(template.includes('id="vpnSheet"'));
  return template.replace(/^.*\$\{(?:ERR|MSG):\+.*$/gm,'')
    .replace(/\$\{(\w+)\}/g, (_,name)=>values[name] || '').replace(/\\([\\$\x60])/g,'$1');
}
function renderLogin() {
  const values = {...g,LOGIN_HINT:panel.match(/^  LOGIN_HINT="([^"]+)"/m)[1],
    LOGIN_LOST:panel.match(/^LOGIN_LOST='([^']+)'/m)[1],ES_LOGIN_MODEL:'TR3000',ES_MAC:'02:00:00:00:00:01'};
  const template=panel.split('cat <<HTML\n').find(t=>t.includes('name="action" value="login"')).split('\nHTML\n')[0];
  return template.replace(/^.*\$\{(?:ERR|MSG):\+.*$/gm,'')
    .replace(/\$\{ES_LOGIN_MODEL:\+(.+)\}/g,'$1')
    .replace(/\$\{(\w+)\}/g, (_,name)=>values[name] || '').replace(/\\([\\$\x60])/g,'$1');
}
const checks = [];
function check(name, value) { assert.ok(value, name); checks.push(name); }
const expected = 'quickstart mac wifi panel wizard status diag internet vpn youtube devices guest traffic access subscription update problems faq reset support'.split(' ');
const problems = [];
async function main(){
  const browser = await chromium.launch({executablePath:process.env.TITAN_CHROME || undefined, headless:true});
  try {
    const context = await browser.newContext({viewport:{width:375,height:812}, reducedMotion:'reduce', serviceWorkers:'block'});
    context.setDefaultTimeout(4000);
    const page = await context.newPage();
    page.on('pageerror', err=>problems.push(err.message));
    const received = [];
    const api = {
      api_label:{error:'login'},api_wan:{online:1,cable:1,ip:'192.0.2.2'},api_devices:{devices:[]},api_status:{},api_stats:{},
      api_ping_nodes:{auto:33,'p-1':45},api_ota:{build:257,running:false,status:'attempt_limit'},
      api_pay_state:{ok:true,plans:[{id:1,title:'Example',price:100}]}
    };
    await context.route('**/*',async route=>{
      const req=route.request(), u=new URL(req.url());
      if(u.origin!==base){ problems.push('unexpected external request '+u.origin); return route.abort(); }
      // Model uHTTPd's trailing-slash redirect with a separate intercepted navigation.
      if(u.pathname==='/instruction') return route.fulfill({contentType:'text/html',body:`<script>location.replace('/instruction/')</script>`});
      if(u.pathname==='/cgi-bin/panel'){
        if(req.method()==='POST'){
          received.push(Object.fromEntries(new URLSearchParams(req.postData())));
          return route.fulfill({status:200,contentType:'text/html',body:'saved'});
        }
        const action=u.searchParams.get('action');
        if(action){
          if(!(action in api)) problems.push('unexpected panel call '+action);
          return route.fulfill({json:api[action]||{}});
        }
        return route.fulfill({contentType:'text/html; charset=utf-8',body:u.searchParams.has('login')?renderLogin():renderPanel(u.searchParams.has('new'))});
      }
      if(u.pathname==='/cgi-bin/my-mac') return route.fulfill({body:'sample MAC'});
      const file = u.pathname+(u.pathname.endsWith('/')?'index.html':'');
      if(!['/instruction.html','/instruction/index.html','/my-mac/index.html','/logo.png',
           '/label/index.html','/label/qrcode.js','/fonts/rubik-cyrillic.woff2','/fonts/rubik-latin.woff2'].includes(file)){
        problems.push('missing '+file); return route.abort();
      }
      return route.fulfill({path:path.join(www, file)});
    });
    const labelData={ssid:'Titan-TEST', key:'sampleKey1', ip:'192.0.2.1', user:'admin',pass:'sampleKey2'};
    await page.goto(base+'/label/#d='+Buffer.from(JSON.stringify(labelData)).toString('base64'));
    await page.waitForSelector('#qrDoc svg',{state:'attached'});
    const codes=await page.evaluate(()=>{
      const draw=text=>{
        const q=window.qrcode(0,'M'); q.addData(text); q.make();
        let d='';
        for(let r=0;r<q.getModuleCount();r++) for(let c=0;c<q.getModuleCount();c++)
          if(q.isDark(r,c)) d+='M'+(c+2)+' '+(r+2)+'h1v1h-1z';
        return d;
      };
      return [document.querySelector('#qrWifi path').getAttribute('d')===draw('WIFI:T:WPA;S:Titan-TEST;P:sampleKey1;;'),
              document.querySelector('#qrDoc path').getAttribute('d')===draw('http://192.0.2.1/instruction')];
    });
    check('label Wi-Fi payload for 2.4 GHz',codes[0]);
    check('label manual URL payload',codes[1]);
    check('valid label can be printed',await page.locator('#printBtn').isVisible());
    await page.goto(base+'/cgi-bin/panel?login=1');
    for(const width of [320,360,375,390,420,421,768]){
      await page.setViewportSize({width,height:820});
      await page.evaluate(()=>document.fonts.ready);
      const fits=await page.locator('.mac-row').evaluate(row=>{
        const box=row.getBoundingClientRect();
        const parts=[...row.children].map(c=>c.getBoundingClientRect());
        const overlaps=(a,b)=>a.left<b.right && a.right>b.left && a.top<b.bottom && a.bottom>b.top;
        return document.documentElement.scrollWidth<=innerWidth &&
          parts.every((r,i)=>r.width>0 && r.left>=box.left && r.right<=box.right &&
            !parts.slice(i+1).some(other=>overlaps(r,other))) &&
          row.querySelector('#mac').scrollWidth<=row.querySelector('#mac').clientWidth+1;
      });
      check('login MAC and copy feedback fit '+width,fits);
    }
    await page.setViewportSize({width:375,height:812});
    check('login uses label password',(await page.locator('.hint').first().textContent()).includes('пароль панели'));
    check('login warns about settings loss',(await page.locator('.hint').last().textContent()).includes('Reset от 3 секунд сбросит настройки'));
    await page.locator('a[href="/instruction/#problems"]').click();
    await page.waitForURL(base+'/instruction/#problems');
    check('login help reaches recovery',await page.locator('#problems').isVisible());
    await page.locator('#problems a[href="/label/"]').click();
    await page.getByText(/Для повторной печати войдите/).waitFor();
    check('reprint explains reset',(await page.locator('#msg').textContent()).includes('сбросит настройки'));
    check('no blank label',await page.locator('#preview').isHidden());
    check('no print before login',await page.locator('#printBtn').isHidden());
    check('sign-in path available',await page.getByText('Панель',{exact:true}).isVisible());
    api.api_label={error:'none'};
    await page.reload();
    await page.getByText(/На этом роутере нет своих паролей/).waitFor();
    check('legacy label absent',await page.locator('#preview').isHidden() && await page.locator('#actions').isHidden());
    api.api_label=labelData;
    await page.reload();
    await page.locator('#qrDoc svg').waitFor();
    check('reprint with data',await page.locator('#printBtn').isVisible() && await page.locator('#preview').isVisible());
    check('label shows both names',await page.locator('#lSsid').textContent()===labelData.ssid &&
      await page.locator('#lSsid5').textContent()===labelData.ssid+'-5G');
    check('panel and Wi-Fi passwords distinct',await page.locator('#lPanel').textContent()===labelData.user+' / '+labelData.pass &&
      await page.locator('#lKey').textContent()===labelData.key && labelData.key!==labelData.pass);
    await page.goto(base+'/instruction');
    await page.waitForURL(base+'/instruction/');
    check('label landing page',page.url()===base+'/instruction/');
    await page.evaluate(()=>document.fonts.ready);
    check('local Rubik',await page.evaluate(()=>document.fonts.check('16px Rubik','Инструкция Titan')));
    const statusText=await page.locator('#status').innerText();
    const statuses=new Set([...panel.matchAll(/\bHERO_TITLE="([^"]+)"/g)].map(m=>m[1]));
    check('status names found in panel',statuses.size>=8);
    for(const title of statuses) check('manual explains '+title,statusText.includes(title));
    // Keep quoted UI labels aligned with the actual panel, including hidden sheets.
    const manual=await page.locator('main').textContent();
    const labels=new Set([...manual.matchAll(/«([^»]+)»/g)].map(m=>m[1]));
    const missing=[...labels].filter(label=>!panel.toLowerCase().includes(label.toLowerCase()));
    check('menu labels: '+missing.join(', '),labels.size>20 && !missing.length);
    const links=await page.locator('.toc a').evaluateAll(nodes=>nodes.map(a=>a.hash.slice(1)));
    assert.deepEqual(links,expected);
    const broken=await page.evaluate(()=>{
      const ids=[...document.querySelectorAll('[id]')].map(e=>e.id);
      if(ids.length!==new Set(ids).size) return ['duplicate id'];
      return [...document.querySelectorAll('[href^="#"]')].map(e=>e.getAttribute('href').slice(1)).filter(id=>!document.getElementById(id));
    });
    check('unique ids and local fragments',broken.length===0);
    for(const id of expected){
      await page.locator('.toc a[href="#'+id+'"]').click();
      const bounds=await page.locator('#'+id).boundingBox();
      check('link '+id, page.url().endsWith('#'+id) && bounds.y>=52 && bounds.y<780);
    }
    await page.goto(base+'/instruction.html?from=box#mac');
    await page.waitForURL(base+'/instruction/?from=box#mac');
    check('legacy fragment', (await page.locator('#mac').boundingBox()).y>=52);
    for(const width of [320,360,390,768,1366]){
      await page.setViewportSize({width,height:820});
      await page.goto(base+'/instruction/');
      await page.evaluate(()=>document.fonts.ready);
      for(const mode of ['light','dark']){
        if((await page.locator('html').getAttribute('data-theme'))!==mode) await page.locator('#themeBtn').click();
        const layout=await page.evaluate(()=>({
          width:document.documentElement.scrollWidth,
          clipped:[...document.querySelectorAll('section,header a,.toc a,summary,li,.button')].filter(el=>el.scrollWidth>el.clientWidth+1).map(el=>el.tagName+' '+el.textContent.trim().slice(0,24)),
          bottom:document.querySelector('#quickstart .button').getBoundingClientRect().bottom
        }));
        if(process.env.TITAN_SCREENSHOTS && [320,390,1366].includes(width))
          await page.screenshot({path:path.join(process.env.TITAN_SCREENSHOTS,'manual-'+width+'-'+mode+'.png')});
        check('layout '+width+' '+mode+' '+JSON.stringify(layout), layout.width<=width && !layout.clipped.length && layout.bottom<=820);
      }
    }
    await page.reload();
    check('theme persisted',(await page.locator('#themeBtn').getAttribute('aria-pressed'))==='true');
    for(const summary of await page.locator('summary').all()){
      await summary.click();
      check('expand answer',await summary.evaluate(s=>s.parentElement.open));
    }
    await page.locator('a[href="/my-mac/"]').click();
    await page.waitForURL(base+'/cgi-bin/my-mac');
    check('MAC route',true);
    await page.setViewportSize({width:375,height:812});
    await page.goto(base+'/instruction/');
    await page.locator('#quickstart .button').click();
    check('panel route',page.url()===base+'/cgi-bin/panel');
    for(const [label,id] of [['Wi-Fi','wifiSheet'],['Устройства','devSheet'],['Подписка','paySheet'],['VPN','vpnSheet']]){
      await page.locator('.g-name').filter({hasText:new RegExp('^'+label+'$')}).first().click();
      await page.waitForSelector('#'+id+'.on');
      check('sheet '+id,true);
      if(id==='paySheet'){
        await page.getByText('Example',{exact:true}).waitFor();
        check('browser subscription',true);
      }
      if(id!=='vpnSheet') await page.keyboard.press('Escape');
    }
    await page.locator('#srvList button[data-v="p-1"]').click();
    await page.waitForSelector('body:text-is("saved")');
    check('one click selects server',received.length===1 && received[0].action==='pw_change_node' && received[0].pw_node==='p-1');
    for(const separate of [false,true]){
      await page.goto(base+'/cgi-bin/panel');
      await page.locator('.g-name').filter({hasText:/^Wi-Fi$/}).first().click();
      await page.locator('#ssid_24_suffix').fill('x'.repeat(24));
      await page.locator('#key_24').fill('sharedKey1');
      await page.getByText('Сохранить Wi-Fi',{exact:true}).click();
      await page.getByText(/Имя сети 5 ГГц длиннее/).first().waitFor();
      check('oversize 5 GHz blocked',received.length===(separate?2:1));
      await page.locator('#ssid_24_suffix').fill('Home');
      check('linked name',await page.locator('#ssid_5_suffix').inputValue()==='Home-5G');
      if(separate){
        await page.locator('#wifi5Link').click();
        await page.locator('#key_5').fill('otherKey2');
        await page.locator('#ssid_5_suffix').fill('Office');
        await page.locator('#ssid_24_suffix').fill('Study');
      }
      await page.getByText('Сохранить Wi-Fi',{exact:true}).click();
      await page.waitForSelector('body:text-is("saved")');
      const sent=received.at(-1);
      check('Wi-Fi form',sent.action==='my_wifi' && sent.ssid_24===(separate?'Titan-Study':'Titan-Home'));
      check('second SSID',sent.ssid_5===(separate?'Titan-Office':'Titan-Home-5G'));
      check('passwords',sent.key_24==='sharedKey1' && sent.key_5===(separate?'otherKey2':'sharedKey1'));
    }
    await page.goto(base+'/cgi-bin/panel');
    await page.locator('#burgerBtn').click();
    check('Telegram subscription in menu',(await page.locator('#mainNav a').filter({hasText:/^Подписка$/}).getAttribute('onclick')).includes(g.LINK_SUB));
    await page.getByText('Обновить роутер',{exact:true}).click();
    await page.waitForSelector('#acc-update',{state:'visible'});
    check('firmware menu',page.url().endsWith('?page=adv&ota=1'));
    await page.locator('#ota-status').filter({hasText:'три попытки'}).waitFor();
    check('attempt limit translated',true);
    await page.goto(base+'/cgi-bin/panel?new=1');
    await page.waitForSelector('#wizOverlay.on');
    check('first run opens wizard',await page.locator('#frSaveBtn').isVisible());
    await page.locator('#frWifiLink').click();
    check('first run name limit',await page.locator('#wizSsid').getAttribute('maxlength')==='23');
    assert.deepEqual(problems,[]);
    console.log('Browser checks passed:',checks.length);
  } finally { await browser.close(); }
}
main().catch(e=>{ console.error(problems,e); process.exitCode=1; });
