import Foundation

let mcpControlHTML = #"""
<!doctype html>
<html lang="zh-Hant"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>AMR MCP 模型控制</title>
<style>
:root{color-scheme:light dark;--bg:#f4f5f7;--card:white;--text:#18212a;--muted:#56616b;--line:#d5dbe1;--accent:#096cdb;--ok:#168451;--bad:#bd5610}*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:16px/1.55 system-ui,-apple-system,sans-serif}main{max-width:1200px;margin:auto;padding:24px}header,.row{display:flex;align-items:center;gap:12px;flex-wrap:wrap}header{justify-content:space-between}h1{font-size:28px;margin:0}h2{font-size:20px;margin:0 0 14px}p{margin:8px 0}.panel{padding:20px;background:var(--card);border:1px solid var(--line);border-radius:12px;margin-top:18px}.muted{color:var(--muted)}.ok{color:var(--ok)}.bad{color:var(--bad)}a{color:var(--accent)}button,select{font:inherit;color:var(--text);background:var(--card);border:1px solid var(--line);border-radius:8px;padding:8px 12px}button{cursor:pointer}button:disabled{opacity:.45;cursor:default}.lang-btn{padding:6px 11px;font-size:13px;font-weight:600;border-radius:999px}.danger{color:var(--bad)}.spread{justify-content:space-between}.job{border-top:1px solid var(--line);padding:12px 0}.job:first-child{border:0}details{padding:10px 0;border-top:1px solid var(--line)}summary{cursor:pointer;overflow-wrap:anywhere}pre{white-space:pre-wrap;overflow-wrap:anywhere;background:var(--bg);padding:12px;border-radius:8px;font:14px/1.5 ui-monospace,monospace;max-height:550px;overflow:auto}.status{font-weight:600}.tag{margin-left:10px;font-size:14px}.field{font-weight:600;margin-top:10px}.empty{color:var(--muted)}@media(prefers-color-scheme:dark){:root{--bg:#12171c;--card:#1d252d;--text:#e7edf4;--muted:#a9b4bf;--line:#394652;--accent:#65b6ff;--ok:#58d99b;--bad:#ffb270}}@media(max-width:600px){main{padding:16px 10px}.panel{padding:15px}h1{font-size:24px}}
</style></head><body><main>
<header><div><h1 id="pageTitle">MCP 模型控制</h1><p id="pageSub" class="muted">與 AMR 共用操作紀錄及量測進度</p></div><div class="row"><button id="langToggle" type="button" class="lang-btn" title="切換語言 / Switch Language">繁中 / EN</button><a id="routerLink" href="#">返回 LAN 控制</a></div></header>
<section class="panel"><h2 id="connHeading">連線與權限</h2><p id="connection" role="status" aria-live="polite">連線中…</p><p id="profile"></p><p id="status" class="muted"></p><p id="permission"></p><p id="permHint" class="muted">發聲與播放權限及音量上限，請在 App 的 MCP 頁面設定。</p><div class="row spread"><p id="measurement" class="status"></p><button id="stop" class="danger" disabled>停止模型工作</button></div><p id="error" class="bad" role="alert"></p></section>
<section class="panel"><h2 id="jobsHeading">目前與最近工作</h2><div id="jobs"></div></section>
<section class="panel"><div class="row spread"><h2 id="eventsHeading">操作紀錄</h2><select id="filter" aria-label="篩選操作紀錄"><option value="all">全部</option><option value="changes">更改／量測</option><option value="failed">失敗／中斷</option></select></div><p id="eventsHint" class="muted">展開可查看參數與回覆。連續相同查詢會合併次數，紀錄可在重開 App 後查看。</p><div id="events"></div></section>
<section class="panel"><details id="toolPanel"><summary id="toolsSummary">可用工具與參數</summary><div id="tools"></div></details></section>
</main><script>
'use strict';
const token=new URLSearchParams(location.search).get('token')||'';
const el=id=>document.getElementById(id);
const readTools=new Set(['amr_status','amr_plan','amr_report','amr_recording_analysis','amr_calibration_read']);
const stateNamesZh={running:'執行中',stopping:'停止中',succeeded:'已完成',failed:'失敗',cancelled:'已停止',interrupted:'上次中斷'};
const stateNamesEn={running:'Running',stopping:'Stopping',succeeded:'Completed',failed:'Failed',cancelled:'Stopped',interrupted:'Interrupted'};
const expanded=new Set(),detailsCache=new Map();
let polling=false,connected=false,latest=null,toolsLoaded=false,commandBusy=false;
let manualLang=localStorage.getItem('amr.web.lang')||'',serverLang='';
function currentLang(){const value=manualLang||serverLang||'zh-Hant';return String(value).toLowerCase().startsWith('en')?'en-US':'zh-Hant';}
const isEn=()=>currentLang()==='en-US';
const tr=(zh,en)=>isEn()?en:zh;
const stateName=state=>(isEn()?stateNamesEn:stateNamesZh)[state]||state;
function applyStaticLanguage(){
  const en=isEn();
  document.documentElement.lang=currentLang();
  document.title=en?'AMR MCP Model Control':'AMR MCP 模型控制';
  el('langToggle').textContent=en?'繁中 / EN (US)':'繁中 / EN';
  el('langToggle').setAttribute('aria-label',en?'Switch to Traditional Chinese':'切換為美式英語');
  el('pageTitle').textContent=tr('MCP 模型控制','MCP Model Control');
  el('pageSub').textContent=tr('與 AMR 共用操作紀錄及量測進度','Shared activity log and measurement progress with AMR');
  el('routerLink').textContent=tr('返回 LAN 控制','Back to LAN Control');
  el('connHeading').textContent=tr('連線與權限','Connection & Permissions');
  el('permHint').textContent=tr('發聲與播放權限及音量上限，請在 App 的 MCP 頁面設定。','Configure audio/playback permissions and level ceilings on the MCP page in the App.');
  el('stop').textContent=tr('停止模型工作','Stop Model Job');
  el('jobsHeading').textContent=tr('目前與最近工作','Active & Recent Jobs');
  el('eventsHeading').textContent=tr('操作紀錄','Activity Log');
  el('filter').setAttribute('aria-label',tr('篩選操作紀錄','Filter activity log'));
  el('filter').options[0].textContent=tr('全部','All');
  el('filter').options[1].textContent=tr('更改／量測','Changes / Measurements');
  el('filter').options[2].textContent=tr('失敗／中斷','Failed / Interrupted');
  el('eventsHint').textContent=tr('展開可查看參數與回覆。連續相同查詢會合併次數，紀錄可在重開 App 後查看。','Expand to inspect arguments and responses. Consecutive identical reads are grouped, and logs persist across App restarts.');
  el('toolsSummary').textContent=tr('可用工具與參數','Available Tools & Schemas');
  if(!latest)el('connection').textContent=tr('連線中…','Connecting…');
}
el('routerLink').href='/?token='+encodeURIComponent(token);
function node(tag,text,cls){const n=document.createElement(tag);if(text!==undefined)n.textContent=String(text);if(cls)n.className=cls;return n;}
function pretty(value){if(typeof value!=='string')return JSON.stringify(value,null,2);try{return JSON.stringify(JSON.parse(value),null,2);}catch{return value;}}
async function api(path,options={}){const response=await fetch(path+(path.includes('?')?'&':'?')+'token='+encodeURIComponent(token),{cache:'no-store',...options});let body;try{body=await response.json();}catch{throw Error(tr('AMR 回覆格式無效','Invalid AMR response format'));}if(!response.ok)throw Error(body.error||tr('AMR 暫時無法回覆','AMR is temporarily unavailable'));return body;}
function formatRemaining(seconds){if(seconds>=60){const m=Math.floor(seconds/60),s=seconds%60;return isEn()?(s?m+'m '+s+'s':m+'m'):(s?m+' 分 '+s+' 秒':m+' 分');}return isEn()?seconds+'s':seconds+' 秒';}
function permissionText(p){if(!p)return tr('尚未授權模型發聲或更改播放','Model audio output and playback changes are not authorized');const seconds=Math.max(0,Math.ceil((new Date(p.expires)-Date.now())/1000));const span=p.durationMinutes?(isEn()?' ('+p.durationMinutes+' min)':'（'+p.durationMinutes+' 分鐘）'):'';return isEn()?'Session grant'+span+' remaining '+formatRemaining(seconds)+' · Test signal max '+p.maximumSignalDBFS+' dBFS · SUB '+p.maximumSubDB+' dB · Master '+p.maximumMasterDB+' dB':'本輪權限'+span+'剩餘 '+formatRemaining(seconds)+' · 測試音上限 '+p.maximumSignalDBFS+' dBFS · SUB '+p.maximumSubDB+' dB · Master '+p.maximumMasterDB+' dB';}
async function loadJob(d,j){try{const full=await api('/api/mcp?job='+encodeURIComponent(j.id));if(d.isConnected&&d.open)d.querySelector('pre').textContent=pretty(full.result);}catch(error){if(d.isConnected)d.querySelector('pre').textContent=error.message;}}
function renderJobs(jobs){const root=el('jobs');root.replaceChildren();if(!jobs.length)root.append(node('p',tr('尚無模型啟動的工作','No model-started jobs yet'),'empty'));for(const j of [...jobs].reverse()){const box=node('div',undefined,'job');const row=node('div',undefined,'row spread');row.append(node('strong',j.title),node('span',stateName(j.state),j.state==='failed'?'bad':'status'));box.append(row,node('p',j.progress),node('p',j.id,'muted'));if(j.result){const d=node('details');d.append(node('summary',tr('結果與量測證據','Results & Measurement Evidence')),node('pre',pretty(j.result)));d.open=expanded.has(j.id);d.addEventListener('toggle',()=>{if(d.open){expanded.add(j.id);void loadJob(d,j);}else expanded.delete(j.id);});box.append(d);if(d.open)void loadJob(d,j);}root.append(box);}}
function eventBody(d,e){d.querySelectorAll('.event-body').forEach(n=>n.remove());const b=node('div',undefined,'event-body');b.append(node('p',e.tool,'muted'),node('div',tr('呼叫參數','Arguments'),'field'),node('pre',pretty(e.arguments)),node('div',tr('回覆與結果','Response & Result'),'field'),node('pre',pretty(e.result)));if(e.jobID)b.append(node('p',tr('工作 ','Job ')+e.jobID,'muted'));d.append(b);}
async function loadEvent(d,e){const key=e.id+'/'+e.updated;try{let full=detailsCache.get(key);if(!full){full=await api('/api/mcp?event='+encodeURIComponent(e.id));detailsCache.set(key,full);if(detailsCache.size>200)detailsCache.delete(detailsCache.keys().next().value);}if(d.isConnected&&d.open)eventBody(d,full);}catch(error){if(d.isConnected)eventBody(d,{...e,result:error.message});}}
function renderEvents(events){const root=el('events'),filter=el('filter').value;const values=[...events].reverse().filter(e=>filter==='failed'?['failed','cancelled','interrupted'].includes(e.state):filter==='changes'?!readTools.has(e.tool):true);root.replaceChildren();if(!values.length)root.append(node('p',tr('目前沒有符合的紀錄','No matching activity records'),'empty'));for(const e of values){const d=node('details'),summary=node('summary');summary.append(node('span',new Date(e.updated).toLocaleTimeString(isEn()?'en-US':'zh-TW')+(isEn()?'  ':'　')+e.title+(e.count>1?' ×'+e.count:'')),node('span',stateName(e.state),'tag '+(e.state==='failed'?'bad':'muted')));d.append(summary);d.open=expanded.has(e.id);if(d.open){eventBody(d,e);void loadEvent(d,e);}d.addEventListener('toggle',()=>{if(d.open){expanded.add(e.id);eventBody(d,e);void loadEvent(d,e);}else expanded.delete(e.id);});root.append(d);}}
function render(data){latest=data;el('connection').textContent=data.enabled?tr('本機 MCP 已開啟','Local MCP Enabled'):tr('本機 MCP 已關閉','Local MCP Disabled');el('connection').className=data.enabled?'ok':'muted';el('profile').textContent=tr('目前 Profile　','Active Profile  ')+data.profile;el('status').textContent=data.historyError||data.status;el('permission').textContent=permissionText(data.permission);el('measurement').textContent=data.measurement||(data.automatic?.running?data.automatic.message:'');el('stop').disabled=commandBusy||!(data.jobs.some(j=>['running','stopping'].includes(j.state))||data.automatic?.running);renderJobs(data.jobs||[]);renderEvents(data.events||[]);}
async function refresh(){if(polling||document.hidden)return;polling=true;try{const data=await api('/api/mcp');if(data.language&&data.language!==serverLang){serverLang=data.language;if(!manualLang)applyStaticLanguage();}connected=true;render(data);if(!commandBusy)el('error').textContent='';}catch(error){connected=false;el('connection').textContent=tr('與 AMR 的連線已中斷，畫面保留上次資料','Disconnected from AMR; showing last received state');el('connection').className='bad';el('error').textContent=error.message;el('stop').disabled=true;}finally{polling=false;}}
el('langToggle').addEventListener('click',()=>{manualLang=isEn()?'zh-Hant':'en-US';localStorage.setItem('amr.web.lang',manualLang);applyStaticLanguage();if(latest){render(latest);if(!connected){el('connection').textContent=tr('與 AMR 的連線已中斷，畫面保留上次資料','Disconnected from AMR; showing last received state');el('connection').className='bad';}}});
el('filter').addEventListener('change',()=>{if(latest)renderEvents(latest.events||[]);});
el('stop').addEventListener('click',async()=>{if(!connected||commandBusy)return;commandBusy=true;el('stop').disabled=true;try{await api('/api/mcp/stop',{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'});el('error').textContent=tr('已要求停止，等待量測保存及播放恢復完成。','Stop requested; waiting for measurement save and playback restore.');}catch(error){el('error').textContent=error.message;}finally{commandBusy=false;await refresh();}});
el('toolPanel').addEventListener('toggle',async()=>{if(!el('toolPanel').open||toolsLoaded)return;try{const data=await api('/api/mcp?tools=1');const root=el('tools');root.replaceChildren();for(const tool of data.tools||[]){const d=node('details');d.append(node('summary',tool.title||tool.name),node('p',tool.description,'muted'),node('pre',pretty(tool.inputSchema)));root.append(d);}toolsLoaded=true;}catch(error){el('tools').textContent=error.message;}});
applyStaticLanguage();
document.addEventListener('visibilitychange',()=>{if(!document.hidden)void refresh();});
void refresh();setInterval(()=>void refresh(),750);
</script></body></html>
"""#
