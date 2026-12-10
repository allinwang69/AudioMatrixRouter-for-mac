// Production HTML with synthetic HTTP only. Never connects to the real Router.
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const { chromium } = require('playwright');
const root = path.resolve(__dirname, '..');
const source = fs.readFileSync(path.join(root, 'Sources/AudioMatrixRouter/MCPControlHTML.swift'), 'utf8');
const html = source.split('let mcpControlHTML = #"""\n')[1].split('\n"""#')[0];
const folder = path.join(root, '.manual-build/mcp-preview209');
const jobID = '00000000-0000-4000-8000-000000000001';
const eventID = '00000000-0000-4000-8000-000000000002';
const hostile = '<img src=x onerror="window.injected=true">';
const model = {
  enabled: true, profile: 'Sample Profile', status: '最近呼叫 DRC Before',
  permission: {expires: new Date(Date.now()+300000).toISOString(), maximumSignalDBFS:-35, maximumSubDB:-24.5, maximumMasterDB:-30},
  measurement:'Rrs · 共同參考 · 第 2 次', automatic:{running:false},
  jobs:[{id:jobID,title:'Timing／交越 · Rrs',state:'running',progress:'主聲道 pilot 預檢',result:''}],
  events:[{id:eventID,started:new Date().toISOString(),updated:new Date().toISOString(),tool:'amr_calibration_measure',title:'量測與單顆補量',state:'running',arguments:JSON.stringify({channelIDs:['Out1'],note:hostile}),result:'已送出',jobID,count:1}],
  tools:[{name:'amr_calibration_measure',title:'量測與單顆補量',description:'與 App 共用原流程',inputSchema:{type:'object',properties:{signalDBFS:{type:'number',maximum:-18}}}}]
};
let reads=0,posts=0,detailReads=0,fail=false;
const errors=[];
(async()=>{
  fs.mkdirSync(folder,{recursive:true});
  const browser=await chromium.launch({headless:true,...(process.env.AMR_TEST_BROWSER?{executablePath:process.env.AMR_TEST_BROWSER}:{})});
  try{
    const context=await browser.newContext({viewport:{width:1180,height:1300}});
    await context.route('**/*',async route=>{
      const request=route.request(),url=new URL(request.url());
      assert.equal(url.hostname,'amr-mcp.test');
      if(url.pathname==='/mcp')return route.fulfill({contentType:'text/html',body:html});
      assert.equal(url.searchParams.get('token'),'synthetic-only');
      if(fail)return route.abort('failed');
      if(request.method()==='POST'){
        posts++;
        assert.equal(url.pathname,'/api/mcp/stop');
        model.jobs[0].state='stopping';
        return route.fulfill({contentType:'application/json',body:'{"state":"stopping"}'});
      }
      reads++;
      let result=JSON.parse(JSON.stringify(model));
      if(url.searchParams.has('event')){detailReads++;result=result.events[0];}
      else if(!url.searchParams.has('tools'))delete result.tools;
      return route.fulfill({contentType:'application/json',body:JSON.stringify(result)});
    });
    const page=await context.newPage();
    page.on('pageerror',error=>errors.push(error.message));
    await page.goto('http://amr-mcp.test/mcp?token=synthetic-only');
    await page.waitForFunction(()=>document.querySelector('#profile').textContent.includes('Sample Profile'));
    assert.equal(posts,0,'Page load changed audio');
    assert((await page.locator('#permission').innerText()).includes('-24.5'));
    assert((await page.locator('#routerLink').getAttribute('href')).includes('token=synthetic-only'));
    await page.locator('#events summary').first().click();
    await page.waitForFunction(()=>document.querySelector('#events pre')?.textContent.includes('Out1'));
    assert.equal(JSON.parse(await page.locator('#events pre').first().innerText()).note,hostile);
    assert.equal(await page.locator('#events img').count(),0,'Model text became HTML');
    assert.equal(await page.evaluate(()=>window.injected),undefined);
    await page.waitForTimeout(1000);
    assert(await page.locator('#events details').first().evaluate(el=>el.open),'Refresh closed expanded log');
    assert(detailReads>0);
    await page.locator('#filter').selectOption('failed');
    assert((await page.locator('#events').innerText()).includes('沒有符合'));
    model.jobs[0].state='failed';model.jobs[0].progress='訊噪比未通過，保存 Raw';
    model.events[0].state='failed';model.events[0].result='SNR 14 dB，請補量 Out1';
    model.events[0].updated=new Date().toISOString();
    await page.waitForFunction(()=>document.querySelector('#events').textContent.includes('量測與單顆補量'));
    assert((await page.locator('#jobs').innerText()).includes('失敗'));
    await page.locator('#toolPanel summary').first().click();
    await page.waitForFunction(()=>document.querySelector('#tools').textContent.includes('量測與單顆補量'));
    assert.equal(posts,0,'Viewing tools changed audio');
    model.jobs[0].state='running';
    await page.waitForFunction(()=>!document.querySelector('#stop').disabled);
    await page.locator('#stop').click();
    await page.waitForTimeout(300);
    assert.equal(posts,1,'Stop duplicated or retried');
    await page.screenshot({path:path.join(folder,'mcp-web-wide.png'),fullPage:true});
    await page.setViewportSize({width:390,height:844});
    await page.screenshot({path:path.join(folder,'mcp-web-mobile.png'),fullPage:true});
    assert(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth+1),'Mobile page overflows');
    fail=true;
    await page.waitForFunction(()=>document.querySelector('#connection').textContent.includes('連線已中斷'));
    assert(await page.locator('#stop').isDisabled());
    assert((await page.locator('#profile').innerText()).includes('Sample Profile'));
    assert.deepEqual(errors,[]);
    assert(reads>=3);
    console.log('MCP LAN polling, shared progress, full event details, filtering, safe model text, mobile layout, one-shot stop and disconnect state passed. Synthetic traffic only.');
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
