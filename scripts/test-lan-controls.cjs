// Production embedded HTML, isolated browser + intercepted synthetic HTTP only.
// NODE_PATH must expose Playwright. Never connects to the running router.
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const { chromium } = require('playwright');
const root = path.resolve(__dirname, '..');
const source = fs.readFileSync(path.join(root, 'Sources/AudioMatrixRouter/LANControlServer.swift'), 'utf8');
const html = source.split('let lanControlHTML = #"""\n')[1].split('\n"""#')[0];
const artifactDir = path.join(root, '.manual-build/lan-preview199');
const copy = value => JSON.parse(JSON.stringify(value));
let model = {
  state:'運作中 · 合成測試', running:true, masterDB:-12, effectiveMasterDB:-25.1, masterUpperLimitDB:0,
  controlsLocked:false, lockReason:'', metersAvailable:true, inputMeters:[.1,.05], outputMeters:[.03,.02],
  routingProfiles:[{id:'12345678-1234-1234-1234-123456789abc',name:'電影 5.1.4'}, {id:'12345678-1234-1234-1234-123456789abd',name:'立體聲 <test>'}],
  routingProfilesAvailable:true,routingProfileAppliedID:'',routingProfileStatus:'請選擇後套用',
  matrix:{inputCount:2,outputCount:2,inputLabels:['Left','Right'],outputLabels:['L','R'],gainsDB:[0,-60,-60,0],activeRoutes:[{input:0,output:0,gainDB:0},{input:1,output:1,gainDB:0}]},
  quick:{
    loudness:{enabled:false,label:'關 · 已旁路',backend:'FIR · vDSP_conv',status:'合成狀態；不連線真實 App',needsAttention:false,canToggle:true},
    bass:{enabled:true,comparison:true,label:'開 · 作用中',status:'合成示例 · 主聲道 −4.2 dB／SUB −21.5 dB',configured:true,canToggle:true},
    dolby:{enabled:true,active:true,eligible:true,mode:'lfePeakLimited',status:'LFE 峰值限制 · 合成示例',canToggle:true},
    subSafety:{enabled:false,db:0,configuredDB:-18}
  }
};
let postCount=0, getCount=0, controlsCount=0, meterReadCount=0, rejectNext=false, disconnect=false;
let holdRead=false, releaseRead=null, heldRead=null;
const errors=[];
(async()=>{
  fs.mkdirSync(artifactDir,{recursive:true});
  const browser=await chromium.launch({headless:true, ...(process.env.AMR_TEST_BROWSER ? {executablePath:process.env.AMR_TEST_BROWSER} : {})});
  try {
    const context=await browser.newContext({viewport:{width:1280,height:1000}});
    const page=await context.newPage();
    page.on('pageerror',e=>errors.push(e.message));
    await context.route('**/*',async route=>{
      const request=route.request(), url=new URL(request.url());
      assert.equal(url.hostname,'amr-lan.test','Unexpected external request');
      if(url.pathname==='/') return route.fulfill({contentType:'text/html',body:html});
      assert.equal(url.searchParams.get('token'),'synthetic-only');
      if(disconnect) return route.abort('failed');
      if(request.method()==='GET') {
        getCount++; if(url.pathname==='/api/controls') controlsCount++;
        const snapshot=copy(model);
        snapshot.metersIncluded=url.searchParams.get('meters')!=='0';
        if(snapshot.metersIncluded) meterReadCount++;
        else { snapshot.inputMeters=[]; snapshot.outputMeters=[]; }
        if(url.pathname==='/api/controls') { delete snapshot.matrix; }
        if(holdRead) {
          holdRead=false; heldRead=snapshot;
          await new Promise(resolve=>{releaseRead=resolve;});
        }
        return route.fulfill({contentType:'application/json',body:JSON.stringify(snapshot)});
      }
      postCount++;
      if(rejectNext) { rejectNext=false; return route.fulfill({status:409,contentType:'application/json',body:JSON.stringify({error:'合成拒絕：FIR 正在切換'})}); }
      const body=request.postDataJSON();
      if(url.pathname==='/api/master') { model.masterDB=Math.max(-48,Math.min(model.masterUpperLimitDB,body.db)); model.effectiveMasterDB=model.masterDB-13.1; }
      else if(url.pathname==='/api/quick') {
        if(body.action==='bassComparison') model.quick.bass.comparison=body.enabled;
        else if(body.action==='dolbyMode') model.quick.dolby.mode=body.mode;
        else if(body.action==='subEnabled') { model.quick.subSafety.enabled=body.enabled; model.quick.subSafety.db=body.enabled?model.quick.subSafety.configuredDB:0; }
        else if(body.action==='subAttenuation') { model.quick.subSafety.configuredDB=body.db; model.quick.subSafety.db=model.quick.subSafety.enabled?body.db:0; }
        else if(body.action==='routingProfile') {
          assert(model.routingProfiles.some(p=>p.id===body.id));
          model.routingProfileAppliedID=body.id; model.routingProfileStatus='已套用（合成）';
        }
        else if(body.action==='retryLoudness') { model.quick.loudness.needsAttention=false; model.quick.loudness.status='重新設計中'; }
        else model.quick[body.action].enabled=body.enabled;
      } else if(url.pathname==='/api/router') model.running=body.running;
      else assert.equal(url.pathname,'/api/matrix');
      return route.fulfill({contentType:'application/json',body:JSON.stringify(model)});
    });
    await page.goto('http://amr-lan.test/?token=synthetic-only');
    const text=()=>page.locator('#masterValue').innerText();
    await page.waitForFunction(()=>document.querySelector('#masterValue').textContent.includes('-25.1'));
    assert.equal(postCount,0,'Initial read sent audio commands');
    // Selection alone must not mutate audio; apply shares the authenticated command.
    await page.locator('#routingProfile').selectOption(model.routingProfiles[0].id);
    await page.waitForTimeout(1100);
    assert.equal(postCount,0); assert.equal(await page.locator('#routingProfile').inputValue(),model.routingProfiles[0].id);
    await page.locator('#applyProfile').click();
    await page.waitForFunction(()=>document.querySelector('#profileCurrent').textContent.includes('電影'));
    const appliedID=model.routingProfileAppliedID;
    await page.locator('#routingProfile').selectOption(model.routingProfiles[1].id);
    rejectNext=true; await page.locator('#applyProfile').click();
    await page.waitForFunction(()=>!document.querySelector('#master').disabled);
    assert.equal(model.routingProfileAppliedID,appliedID,'Rejected profile replaced active routing');
    assert((await page.locator('#profileCurrent').innerText()).includes('電影'));
    // Pausing meters suppresses engine reads while other controls keep polling.
    await page.locator('#meterUpdates').uncheck();
    await page.waitForTimeout(600); const pausedReads=meterReadCount, pausedGets=getCount;
    await page.waitForTimeout(1200);
    assert.equal(meterReadCount,pausedReads); assert(getCount>pausedGets);
    assert((await page.locator('#meterStatus').innerText()).includes('關'));
    assert.equal(await page.evaluate(()=>localStorage.getItem('amr.lan.meterUpdates')),'0');
    await page.reload();
    await page.waitForFunction(()=>document.querySelector('#masterValue').textContent.includes('-25.1'));
    assert.equal(await page.locator('#meterUpdates').isChecked(),false);
    assert.equal(meterReadCount,pausedReads,'Reload lost saved meter preference');
    await page.locator('#meterUpdates').check();
    await page.waitForFunction(()=>document.querySelector('#inputMeters').textContent.includes('-20.0'));
    // Changes from App/menu must appear without interaction or full reload.
    model.masterDB=-21; model.effectiveMasterDB=-34.1; model.masterUpperLimitDB=-5;
    await page.waitForFunction(()=>document.querySelector('#masterValue').textContent.includes('-34.1'));
    assert.equal(await page.locator('#master').inputValue(),'-21');
    assert.equal(await page.locator('#master').getAttribute('max'),'-5');
    assert(controlsCount>0,'No lightweight polling');
    // Engine levels must change on a lightweight response, independently of UI caches.
    await page.evaluate(()=>{poll=0;});
    model.inputMeters=[.5,0]; model.outputMeters=[.25,.1];
    const oldControls=controlsCount;
    await page.waitForFunction(()=>document.querySelector('#inputMeters').textContent.includes('-6.0'));
    assert(controlsCount>oldControls);
    assert((await page.locator('#outputMeters').innerText()).includes('-12.0'));
    model.inputMeters=[0,0]; model.outputMeters=[0,0];
    await page.waitForFunction(()=>document.querySelectorAll('#inputMeters .active').length===0);
    assert.equal(await page.locator('#outputMeters .active').count(),0);
    model.metersAvailable=false;
    await page.waitForFunction(()=>document.querySelector('#meterStatus').textContent.includes('不可用'));
    model.metersAvailable=true; model.inputMeters=[.1,.05]; model.outputMeters=[.03,.02];
    await page.locator('#master').evaluate(el=>{el.value=-10;el.dispatchEvent(new Event('input',{bubbles:true}));});
    model.masterDB=-30; model.effectiveMasterDB=-43.1;
    await page.waitForTimeout(1100);
    assert.equal(await page.locator('#master').inputValue(),'-10','Polling overwrote active drag');
    await page.locator('#master').dispatchEvent('change');
    await page.waitForFunction(()=>document.querySelector('#masterValue').textContent.includes('-23.1'));
    assert.equal(model.masterDB,-10);
    // Gain draft also survives full matrix polls.
    await page.locator('#gain').evaluate(el=>{el.value=-8;el.dispatchEvent(new Event('input'));});
    await page.waitForTimeout(1600);
    assert.equal(await page.locator('#gain').inputValue(),'-8');
    for(const [id,key] of [['loudnessToggle','loudness'],['bassToggle','bass'],['dolbyToggle','dolby']]) {
      const prior=model.quick[key].enabled;
      await page.locator('#'+id).click();
      await page.waitForFunction(()=>!document.querySelector('#master').disabled);
      assert.equal(model.quick[key].enabled,!prior);
    }
    await page.locator('#bassComparison').click();
    await page.waitForFunction(()=>!document.querySelector('#master').disabled);
    assert.equal(model.quick.bass.comparison,false);
    await page.locator('#dolbyMode').selectOption('fullAlignment');
    await page.waitForFunction(()=>!document.querySelector('#master').disabled);
    assert.equal(model.quick.dolby.mode,'fullAlignment');
    await page.locator('#subDB').fill('-24.5');
    await page.waitForTimeout(1100);
    assert.equal(await page.locator('#subDB').inputValue(),'-24.5','Polling overwrote SUB draft');
    await page.locator('#subDB').press('Enter');
    await page.waitForFunction(()=>!document.querySelector('#subDB').disabled);
    assert.equal(model.quick.subSafety.configuredDB,-24.5);
    assert.equal(model.quick.subSafety.db,0,'Editing while off enabled SUB');
    await page.locator('#subEnabled').click();
    await page.waitForFunction(()=>document.querySelector('#subSafetyStatus').textContent.includes('開 · -24.5'));
    await page.locator('#subUp').click();
    await page.waitForFunction(()=>document.querySelector('#subSafetyStatus').textContent.includes('-23.5'));
    await page.locator('#subDown').click();
    await page.waitForFunction(()=>document.querySelector('#subSafetyStatus').textContent.includes('-24.5'));
    await page.locator('#subEnabled').click();
    await page.waitForFunction(()=>document.querySelector('#subSafetyStatus').textContent.includes('關 · 保留 -24.5'));
    assert.equal(model.quick.subSafety.db,0); assert.equal(model.quick.subSafety.configuredDB,-24.5);
    const invalidPosts=postCount;
    await page.locator('#subDB').fill('1'); await page.locator('#subDB').press('Enter');
    assert.equal(postCount,invalidPosts); assert((await page.locator('#notice').innerText()).includes('−48～0'));
    await page.locator('#subDB').fill('-24.5'); await page.locator('#subDB').press('Tab');
    model.quick.subSafety.configuredDB=-12;
    await page.waitForFunction(()=>document.querySelector('#subDB').value==='-12');
    assert.equal(model.masterDB,-10,'SUB control changed Master');
    await page.locator('#masterMinimum').click();
    await page.waitForFunction(()=>document.querySelector('#master').value==='-48');
    // Old GET returning after a completed write must not overwrite new state.
    holdRead=true;
    await page.waitForFunction(()=>true);
    for(let i=0;i<40 && !releaseRead;i++) await page.waitForTimeout(50);
    assert(releaseRead && heldRead);
    await page.evaluate(()=>setMaster(-18));
    releaseRead(); releaseRead=null;
    await page.waitForTimeout(100);
    assert((await text()).includes('-31.1'),'Stale GET overwrote POST result');
    // HTTP rejection is visible, reconciles intent and never replays a write.
    rejectNext=true; const beforeReject=postCount;
    await page.evaluate(()=>quick('bass',{enabled:true}));
    await page.waitForTimeout(1100);
    assert.equal(postCount,beforeReject+1);
    assert((await page.locator('#notice').innerText()).includes('合成拒絕'));
    assert.equal(await page.locator('#bassToggle').isChecked(),model.quick.bass.enabled);
    model.controlsLocked=true; model.lockReason='量測進行中（合成）';
    await page.waitForFunction(()=>document.querySelector('#master').disabled);
    const beforeLock=postCount; await page.evaluate(()=>quick('subEnabled',{enabled:true}));
    assert.equal(postCount,beforeLock);
    assert(await page.locator('#subDB').isDisabled());
    assert(await page.locator('#applyProfile').isDisabled());
    model.controlsLocked=false; model.lockReason='';
    await page.waitForFunction(()=>!document.querySelector('#master').disabled);
    disconnect=true;
    await page.waitForFunction(()=>document.querySelector('#master').disabled);
    assert(await page.locator('#dolbyToggle').isDisabled());
    assert((await page.locator('#meterStatus').innerText()).includes('過期'));
    disconnect=false;
    await page.waitForFunction(()=>!document.querySelector('#master').disabled);
    // No duplicate polls or audio writes from hidden-page monitoring.
    await page.evaluate(()=>Object.defineProperty(document,'hidden',{configurable:true,value:true}));
    await page.waitForTimeout(100); const hiddenGets=getCount;
    await page.waitForTimeout(1100); assert.equal(getCount,hiddenGets);
    await page.evaluate(()=>{Object.defineProperty(document,'hidden',{configurable:true,value:false});document.dispatchEvent(new Event('visibilitychange'));});
    model.quick.loudness.needsAttention=true; model.quick.loudness.label='開 · 更新失敗，舊曲線作用中';
    await page.waitForFunction(()=>!document.querySelector('#loudnessRetry').hidden);
    await page.locator('#loudnessRetry').click();
    await page.waitForFunction(()=>document.querySelector('#loudnessRetry').hidden);
    // Coherent display fixtures; pause polling while collecting layout images.
    model.quick.loudness.label='開 · 作用中'; model.quick.loudness.status='合成示例 · FIR 已套用';
    model.quick.bass.label='關'; model.quick.bass.status='分頻關閉，設定保留（合成）';
    model.quick.dolby.status='完整 +10 · 限制 Master 上限（合成）';
    await page.evaluate(()=>Object.defineProperty(document,'hidden',{configurable:true,value:true}));
    await page.evaluate(()=>refresh(true));
    await page.screenshot({path:path.join(artifactDir,'desktop.png'),fullPage:true});
    await page.setViewportSize({width:390,height:1000});
    for(const [name,y] of [['top',0],['controls',650],['matrix',1400]]) {
      await page.evaluate(y=>window.scrollTo(0,y),y);
      await page.screenshot({path:path.join(artifactDir,'mobile-'+name+'.png')});
    }
    assert(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth),'Mobile page overflows');
    assert.deepEqual(errors,[]);
    console.log('LAN production-page tests passed: changing input/output levels in quick snapshots, silence/unavailable/stale states, SUB numeric/step/on-off persistence and validation, external Master sync, draft protection, all quick commands, stale-read discard, rejection/no replay, locks, offline recovery, hidden pause, mobile layout. Synthetic HTTP only.');
    console.log('Routing profile select/apply/rejection and meter opt-out/no-read/persistence checks passed.');
  } finally { await browser.close(); }
})().catch(e=>{console.error(e);process.exitCode=1;});
