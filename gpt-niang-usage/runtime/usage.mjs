import fs from 'node:fs';
import path from 'node:path';
import {spawn} from 'node:child_process';
import readline from 'node:readline';
import {createHash,randomUUID} from 'node:crypto';
import {pluginVersion} from './metadata.mjs';
import {identifyPlan,quotaWindowLabel} from './plan.mjs';

const resetTime=value=>typeof value==='number' && Number.isFinite(value) && value>0 && value<=253402271999?value:null;
function quotaAmount(value) {
  // The service returns decimal strings for credit amounts, not currency.
  if(typeof value==='string' && !/^\d+(?:\.\d+)?$/.test(value.trim()))return null;
  if(typeof value!=='number' && typeof value!=='string')return null;
  const number=Number(value);
  return Number.isFinite(number) && number>=0?number:null;
}
function normalizeIndividual(raw) {
  if(!raw || typeof raw!=='object' || Array.isArray(raw))return null;
  const total=quotaAmount(raw.limit),amountUsed=quotaAmount(raw.used);
  const supplied=raw.remainingPercent;
  // Prefer the service's rounded percentage; derive only when it is absent.
  const remaining=supplied==null
    ?(total>0 && amountUsed!==null?Math.max(0,100*(1-amountUsed/total)):null)
    :(typeof supplied==='number' && Number.isFinite(supplied) && supplied>=0 && supplied<=100?supplied:null);
  if(remaining===null)return null;
  return {kind:'individual',label:'個人額度',minutes:null,used:100-remaining,remaining,
    resetsAt:resetTime(raw.resetsAt),total,amountUsed,
    amountRemaining:total!==null && amountUsed!==null?Math.max(0,total-amountUsed):null};
}

export function normalizeLimits(result, now=Date.now()) {
  const hasBuckets=result && Object.hasOwn(result,'rateLimitsByLimitId') && result.rateLimitsByLimitId!==null;
  const limit = hasBuckets ? result.rateLimitsByLimitId?.codex : result?.rateLimits;
  if(!limit || typeof limit!=='object' || Array.isArray(limit))return {ok:false,queryOk:false,source:'official',observedAt:now,...identifyPlan(null,null),windows:[],errorCode:'INVALID_LIMITS',error:'Codex 額度接口未返回有效額度資料'};
  const windows = [];
  let invalid=false;
  for (const key of ['primary','secondary']) {
    const raw = limit?.[key];
    const mins = raw?.windowDurationMins;
    const used = raw?.usedPercent;
    const reset = raw?.resetsAt;
    if(raw===null || raw===undefined)continue;
    if(typeof raw!=='object' || Array.isArray(raw) || !Number.isSafeInteger(mins) || mins<=0 || typeof used!=='number' || !Number.isFinite(used) || used<0 || used>100){invalid=true;continue;}
    if(windows.some(window=>window.minutes===mins)){invalid=true;continue;}
    // DateTimeOffset must also be able to represent the Beijing (+08:00) view.
    windows.push({label:quotaWindowLabel(mins),minutes:mins,used,remaining:100-used,resetsAt:resetTime(reset)});
  }
  windows.sort((a,b)=>a.minutes-b.minutes);
  if(limit.individualLimit!=null){
    const individual=normalizeIndividual(limit.individualLimit);
    if(individual)windows.unshift(individual);else invalid=true;
  }
  return {ok:windows.length>0,queryOk:!invalid,source:'official',observedAt:now,...identifyPlan(null,limit.planType),windows,...(invalid?{errorCode:'INVALID_WINDOWS',error:'Codex 額度接口返回的視窗資料不完整'}:windows.length===0?{errorCode:'NO_WINDOWS',error:'當前帳戶未提供可顯示的額度視窗'}:{})};
}

// Only a fingerprint of public account/read identity fields is persisted.
// Missing identity cannot safely authorize reuse of another query's snapshot.
export function accountFingerprint(account) {
  const fields=['id','accountId','chatgptAccountId','email'];
  const identity=fields.map(key=>[key,typeof account?.[key]==='string'?account[key].trim():null]).filter(([,value])=>value);
  if(identity.length===0)return null;
  // Plan labels can lag behind the account or change without a different
  // account/read identity. They must not split one account into two snapshot
  // keys, otherwise every refresh writes an empty placeholder and a failed
  // quota read loses the previous snapshot.
  return createHash('sha256').update(JSON.stringify([account.type,identity])).digest('hex');
}

// The desktop app replaces its hash-named CLI folder during updates. Resolve
// the executable on every refresh rather than pinning the install-time path.
export function resolveCodexExecutable(configuredPath,{env=process.env,platform=process.platform}={}) {
  const isFile=file=>{try{return fs.statSync(file).isFile();}catch{return false;}};
  if(typeof configuredPath==='string' && isFile(configuredPath))return configuredPath;
  const executable=platform==='win32'?'codex.exe':'codex';
  if(platform==='darwin'){
    // Finder launches with a minimal PATH. Prefer the CLI shipped with the app.
    // An explicit app root also lets tests isolate themselves from real logins.
    const applications=env.GPT_NIANG_CODEX_APP?[env.GPT_NIANG_CODEX_APP]:[
      '/Applications/Codex.app',
      ...(env.HOME?[path.join(env.HOME,'Applications','Codex.app')]:[]),
      '/Applications/ChatGPT.app',
      ...(env.HOME?[path.join(env.HOME,'Applications','ChatGPT.app')]:[])
    ];
    for(const app of applications){
      for(const relative of ['Contents/Resources/codex-cli/bin/codex','Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex','Contents/Resources/codex']){
        const file=path.join(app,relative);
        if(isFile(file))return file;
      }
    }
  }

  const localData=env.LOCALAPPDATA??env.LocalAppData;
  if(platform==='win32' && localData){
    const root=path.join(localData,'OpenAI','Codex','bin');
    const candidates=[];
    const add=file=>{try{const stat=fs.statSync(file);if(stat.isFile())candidates.push({file,modified:stat.mtimeMs});}catch{}};
    add(path.join(root,executable));
    try{for(const entry of fs.readdirSync(root,{withFileTypes:true})){if(entry.isDirectory())add(path.join(root,entry.name,executable));}}catch{}
    candidates.sort((a,b)=>b.modified-a.modified||a.file.localeCompare(b.file));
    if(candidates.length)return candidates[0].file;
  }
  for(const directory of (env.PATH??env.Path??'').split(platform==='win32'?';':':')){
    const trimmed=directory.trim().replace(/^"(.*)"$/,'$1');
    if(!trimmed)continue;
    const file=path.join(trimmed,executable);
    if(isFile(file))return file;
  }
  return configuredPath;
}

// Only three read-only protocol methods are sent. There is no thread or model call.
const NON_RETRYABLE_SPAWN_ERRORS=new Set(['ENOENT','EACCES','EPERM','EISDIR','ENOTDIR']);
const RENAME_RETRY_CODES=new Set(['EPERM','EBUSY','EACCES']);
const RENAME_WAIT_ARRAY=typeof SharedArrayBuffer==='function'?new Int32Array(new SharedArrayBuffer(4)):null;

export function createUsageClient({spawnProcess=spawn}={}) {
  let session=null;
  let disposed=false;
  let queue=Promise.resolve();
  const closeSession=(target,abortMessage=null)=>{
    if(!target || target.closed)return;
    target.closed=true;
    if(session===target)session=null;
    const pending=target.active;
    target.active=null;
    try{target.lines?.close();}catch{}
    if(target.onProcessExit)process.removeListener('exit',target.onProcessExit);
    try{target.proc?.stdin.end();target.proc?.kill();}catch{}
    if(abortMessage && pending)pending.onTransportFailure(abortMessage,null,false);
  };
  const openSession=cli=>{
    const proc=spawnProcess(cli,['app-server','--stdio'],{windowsHide:true,stdio:['pipe','pipe','pipe']});
    const target={cli,proc,lines:null,initialized:false,nextId:1,active:null,closed:false,onProcessExit:null};
    target.onProcessExit=()=>closeSession(target,'Codex 額度服務已結束');
    process.once('exit',target.onProcessExit);
    const failTransport=(message,errorCode=null,retryable=true)=>{
      if(target.closed)return;
      const pending=target.active;
      target.active=null;
      closeSession(target);
      pending?.onTransportFailure(message,errorCode,retryable);
    };
    proc.stderr.on('data',()=>{}).on('error',()=>{});
    proc.on('error',error=>{
      const code=error?.code??null;
      const retryable=!NON_RETRYABLE_SPAWN_ERRORS.has(code);
      failTransport(code==='ENOENT'?'未找到 Codex 程序，請檢查客戶端安裝':'無法啟動 Codex 額度服務',code,retryable);
    });
    proc.on('close',()=>failTransport('Codex 額度服務已結束',null,true));
    proc.stdout.on('error',()=>failTransport('Codex 額度連接已結束',null,true));
    proc.stdin.on('error',()=>failTransport('Codex 額度連接已結束',null,true));
    target.lines=readline.createInterface({input:proc.stdout});
    target.lines.on('error',()=>failTransport('Codex 額度連接已結束',null,true));
    target.lines.on('close',()=>failTransport('Codex 額度連接已結束',null,true));
    target.lines.on('line',line=>{target.active?.onLine(line);});
    session=target;
    return target;
  };
  const queryOnce=(target,{timeoutMs,fallbackTimeoutMs=10000,onAccount})=>new Promise(resolve=>{
    let finished=false,accountKey=null,account=null,planInfo=identifyPlan(null,null),expectedId=null,stage=null,directFallback=false;
    const failure=(error,errorCode)=>({ok:false,queryOk:false,error,windows:[],...planInfo,accountKey,clearPrevious:!accountKey,...(errorCode?{errorCode}:{})});
    const done=(data,{retryableTransport=false,dropSession=false}={})=>{
      if(finished)return;
      finished=true;
      clearTimeout(timer);
      if(target.active===active)target.active=null;
      if(dropSession)closeSession(target);
      resolve({data,retryableTransport});
    };
    let timer=setTimeout(()=>done(failure('查詢超時，稍後重試'),{dropSession:true}),timeoutMs);
    const send=data=>{
      try{target.proc.stdin.write(JSON.stringify(data)+'\n');}
      catch{done(failure('額度連接不可用'),{retryableTransport:true,dropSession:true});}
    };
    const sendAccountRead=()=>{
      stage='account';
      expectedId=target.nextId++;
      send({id:expectedId,method:'account/read',params:{refreshToken:false}});
    };
    const active={
      onTransportFailure:(message,errorCode,retryable)=>done(failure(message,errorCode),{retryableTransport:Boolean(retryable) && !disposed}),
      onLine:line=>{
        if(finished)return;
        if(line.length>2*1024*1024)return;
        let m;try{m=JSON.parse(line);}catch{return;}
        if(!m || typeof m!=='object' || Array.isArray(m))return;
        if(m.id!==expectedId)return;
        if(stage==='initialize'){
          if(m.error)return done(failure('Codex 額度接口未就緒'),{dropSession:true});
          target.initialized=true;
          expectedId=null;
          send({method:'initialized',params:{}});
          sendAccountRead();
        } else if(stage==='account'){
          if(m.error){
            const message=typeof m.error.message==='string'?m.error.message.trim().toLowerCase():'';
            if(m.error.code!==-32603 || message!=='workspace routing discovery timed out')return done(failure('暫時無法讀取登入狀態'));
            // The official quota response can still be available during routing
            // discovery failures. Clear the old identity before attempting it.
            try{onAccount(null);}catch{return done(failure('無法儲存帳戶切換狀態'));}
            directFallback=true;
            stage='limits';
            expectedId=target.nextId++;
            clearTimeout(timer);
            timer=setTimeout(()=>done(failure('查詢超時，稍後重試'),{dropSession:true}),fallbackTimeoutMs);
            send({id:expectedId,method:'account/rateLimits/read',params:{}});
            return;
          }
          const type=m.result?.account?.type;
          account=m.result?.account;
          planInfo=identifyPlan(account?.planType,null,type??null);
          // Account details and credentials are neither stored nor displayed.
          if(type!=='chatgpt' && type!=='chatgptAuthTokens')return done(failure('請在 Codex 中使用 ChatGPT 帳號登錄（API Key 不提供訂閱額度）','AUTH_MODE_UNSUPPORTED'));
          accountKey=accountFingerprint(m.result.account);
          try{onAccount(accountKey);}catch{return done(failure('無法儲存帳戶切換狀態'));}
          stage='limits';
          expectedId=target.nextId++;
          send({id:expectedId,method:'account/rateLimits/read',params:{}});
        } else if(stage==='limits'){
          if(m.error)return done(failure('暫時無法讀取額度，請檢查登入狀態或稍後重試','RATE_LIMITS_READ_FAILED'));
          if(directFallback){
            // accountId comes from the official quota response, not from local
            // credentials. It must be present, but is never stored or exposed.
            const id=m.result?.accountId;
            if(typeof id!=='string' || !id.trim() || id.length>1024 || /[\x00-\x1f\x7f]/.test(id))return done(failure('暫時無法讀取登入狀態'));
            const data=normalizeLimits(m.result);
            // A workspace identifier is not a verified user identity. A fresh
            // result may be displayed, but must not authorize stale reuse.
            data.clearPrevious=true;data.accountKey=null;data.accountVerified=false;
            return done(data);
          }
          const data=normalizeLimits(m.result);
          planInfo=identifyPlan(account?.planType,data.plan,account?.type);
          Object.assign(data,planInfo);
          const currentKey=accountFingerprint({...account,planType:data.plan});
          if(currentKey!==accountKey){accountKey=currentKey;try{onAccount(accountKey);}catch{return done(failure('無法儲存方案切換狀態'));}}
          data.clearPrevious=(data.queryOk && !data.ok) || !accountKey;
          data.accountKey=accountKey;
          done(data);
        }
      }
    };
    target.active=active;
    if(!target.initialized){
      stage='initialize';
      expectedId=target.nextId++;
      send({id:expectedId,method:'initialize',params:{clientInfo:{name:'gpt_niang_usage',title:'GPT 娘額度桌寵',version:pluginVersion}}});
    } else {
      sendAccountRead();
    }
  });
  const unavailable=(error='Codex 額度服務暫不可用')=>({ok:false,queryOk:false,error,windows:[],...identifyPlan(null,null),accountKey:null,clearPrevious:true});
  const runRead=async (cli,{timeoutMs=18000,fallbackTimeoutMs=10000,onAccount=()=>{}}={})=>{
    if(disposed)return unavailable('Codex 額度服務已結束');
    const startedAt=Date.now();
    const canReuse=Boolean(session && !session.closed && session.cli===cli && !session.proc.killed && session.proc.exitCode==null);
    if(!canReuse){
      closeSession(session);
      try{openSession(cli);}catch{return unavailable();}
    }
    const first=await queryOnce(session,{timeoutMs,fallbackTimeoutMs,onAccount});
    if(canReuse && first.retryableTransport && !disposed){
      const remainingMs=timeoutMs-(Date.now()-startedAt);
      if(remainingMs>250){
        closeSession(session);
        try{openSession(cli);}catch{return unavailable();}
        const retried=await queryOnce(session,{timeoutMs:remainingMs,fallbackTimeoutMs,onAccount});
        return retried.data;
      }
    }
    return first.data;
  };
  return {
    read(cli,options={}) {
      const task=queue.then(()=>runRead(cli,options));
      queue=task.then(()=>{},()=>{});
      return task;
    },
    close() {
      disposed=true;
      closeSession(session,'Codex 額度服務已結束');
    }
  };
}

export async function readUsage(cli, {timeoutMs=18000,fallbackTimeoutMs=10000,spawnProcess=spawn,onAccount=()=>{}}={}) {
  const client=createUsageClient({spawnProcess});
  try{return await client.read(cli,{timeoutMs,fallbackTimeoutMs,onAccount});}
  finally{client.close();}
}

export function atomicJson(file,data) {
  fs.mkdirSync(path.dirname(file),{recursive:true});
  const tmp=file+'.'+process.pid+'.'+randomUUID()+'.tmp';
  try{
    fs.writeFileSync(tmp,JSON.stringify(data,null,2)+'\n');
    for(let attempt=1;attempt<=4;attempt++){
      try{fs.renameSync(tmp,file);return;}
      catch(error){
        if(attempt===4 || !RENAME_RETRY_CODES.has(error?.code))throw error;
        if(RENAME_WAIT_ARRAY)Atomics.wait(RENAME_WAIT_ARRAY,0,0,10*attempt);
      }
    }
  }
  finally{try{fs.unlinkSync(tmp);}catch{}}
}

export function freshness(window,observedAt,now=Date.now()) {
  if(!window || !Number.isFinite(observedAt))return 'unavailable';
  if(Number.isFinite(window.resetsAt) && window.resetsAt>0 && window.resetsAt*1000<=now)return 'expired';
  return now-observedAt>180000?'stale':'fresh';
}
