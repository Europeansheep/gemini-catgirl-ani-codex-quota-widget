import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {createHash,randomUUID} from 'node:crypto';
import {deflateRawSync} from 'node:zlib';
import {spawn,spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {versionParts,inspectZip,validatePackage,validateExtractedPackage,safeZipName,runUpdate,acquireUpdateLock} from '../runtime/update.mjs';
import {requestRefresh} from '../runtime/refresh-client.mjs';

const required=JSON.parse(fs.readFileSync(new URL('../runtime/install-files.json',import.meta.url),'utf8'));
function crc(bytes){let value=0xffffffff;for(const byte of bytes){value^=byte;for(let bit=0;bit<8;bit++)value=(value>>>1)^((value&1)?0xedb88320:0);}return (value^0xffffffff)>>>0;}
export function zipFixture(files,{mode=0x8000,compressed=false,expandedOverride}={}) {
  let offset=0;const local=[],central=[];
  for(const [name,value] of Object.entries(files)) {
    const raw=Buffer.from(name),data=Buffer.from(value),packed=compressed?deflateRawSync(data):data;
    const head=Buffer.alloc(30);head.writeUInt32LE(0x04034b50);head.writeUInt16LE(20,4);head.writeUInt16LE(0x800,6);head.writeUInt16LE(compressed?8:0,8);
    head.writeUInt32LE(crc(data),14);head.writeUInt32LE(packed.length,18);head.writeUInt32LE(expandedOverride??data.length,22);head.writeUInt16LE(raw.length,26);
    const entry=Buffer.alloc(46);entry.writeUInt32LE(0x02014b50);entry.writeUInt16LE(0x314,4);entry.writeUInt16LE(20,6);entry.writeUInt16LE(0x800,8);entry.writeUInt16LE(compressed?8:0,10);
    entry.writeUInt32LE(crc(data),16);entry.writeUInt32LE(packed.length,20);entry.writeUInt32LE(expandedOverride??data.length,24);entry.writeUInt16LE(raw.length,28);entry.writeUInt32LE((mode<<16)>>>0,38);entry.writeUInt32LE(offset,42);
    local.push(head,raw,packed);central.push(entry,raw);offset+=30+raw.length+packed.length;
  }
  const directory=Buffer.concat(central),end=Buffer.alloc(22);end.writeUInt32LE(0x06054b50);end.writeUInt16LE(Object.keys(files).length,8);end.writeUInt16LE(Object.keys(files).length,10);end.writeUInt32LE(directory.length,12);end.writeUInt32LE(offset,16);
  return Buffer.concat([...local,directory,end]);
}
function packageFiles(version='1.3.3') {
  const files=Object.fromEntries(required.map(name=>['GPT娘额度挂件/gpt-niang-usage/'+name,'fixture']));
  for(const name of ['package.json','.codex-plugin/plugin.json'])files['GPT娘额度挂件/gpt-niang-usage/'+name]=JSON.stringify({version});
  files['GPT娘额度挂件/gpt-niang-usage/runtime/install-files.json']=JSON.stringify(required);
  files['GPT娘额度挂件/.agents/plugins/marketplace.json']='{}';return files;
}
function temporary(t) {
  // macOS exposes its temporary directory through /var -> /private/var.
  // Give the Windows updater fixture a canonical path without weakening link checks.
  const dir=fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'gpt-niang-update-')));
  t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));return dir;
}
function setup(t) {
  const dir=temporary(t),config={appDir:path.join(dir,'app','gpt-niang-usage'),dataDir:path.join(dir,'data'),version:'1.1.0',updateAgent:path.join(dir,'agent')};
  fs.mkdirSync(config.appDir,{recursive:true});
  fs.mkdirSync(config.dataDir);
  return config;
}
test('the updater configuration accepts only stable versions',()=>{
  assert.deepEqual(versionParts('v1.1.0'),[1n,1n,0n]);
  for(const version of ['1.3.3-rc.1','01.3.3','1.3','1.3.3+repack'])assert.equal(versionParts(version),null);
});
test('ZIP validation rejects traversal, Windows invalid names, links, executables and duplicates',()=>{
  for(const name of ['../bad','root/../bad','/bad','root\\bad','root/a:stream','root/CON.txt','root/a.','root/b ','root/a.exe','root/b.DLL','root/.git/config'])assert.throws(()=>safeZipName(name));
  assert.throws(()=>inspectZip(zipFixture({'root/link':'x'},{mode:0xa000})));
  assert.throws(()=>inspectZip(zipFixture({'root/A.txt':'a','root/a.txt':'b'})));
  assert.throws(()=>inspectZip(zipFixture({'root/file':'a','root/file/child':'b'})));
  assert.throws(()=>inspectZip(zipFixture({'one/a':'a','two/b':'b'})));
});
test('ZIP entry limits, decompression limits, CRC and local path checks precede extraction',()=>{
  assert.throws(()=>inspectZip(zipFixture(Object.fromEntries(Array.from({length:1001},(_,i)=>['root/'+i,''])))));
  assert.throws(()=>inspectZip(zipFixture({'root/bomb':'x'},{compressed:true,expandedOverride:101*1024*1024})));
  const bytes=zipFixture({'root/a':'abc'});bytes[30+6]^=1;assert.throws(()=>inspectZip(bytes));
  const wrong=zipFixture({'root/a':'abc'});wrong[30]^=1;assert.throws(()=>inspectZip(wrong));
  assert.throws(()=>inspectZip(Buffer.alloc(50*1024*1024+1)));
  const normal=inspectZip(zipFixture(packageFiles(),{compressed:true}));validatePackage(normal,'1.3.3');
});
test('version and required-file validation rejects incomplete packages',()=>{
  assert.throws(()=>validatePackage(inspectZip(zipFixture(packageFiles('9.0.0'))),'1.3.3'));
  const files=packageFiles();delete files['GPT娘额度挂件/gpt-niang-usage/runtime/watch.mjs'];assert.throws(()=>validatePackage(inspectZip(zipFixture(files)),'1.3.3'));
});
test('candidate files are compared to the validated archive again before replacement',t=>{
  const dir=temporary(t),files=packageFiles(),bytes=zipFixture(files),archive=path.join(dir,'release.zip');
  fs.writeFileSync(archive,bytes);
  const hash=createHash('sha256').update(bytes).digest('hex'),candidate=path.join(dir,'GPT娘额度挂件');
  for(const [name,data] of Object.entries(files)){
    const file=path.join(dir,name);fs.mkdirSync(path.dirname(file),{recursive:true});fs.writeFileSync(file,data);
  }
  validateExtractedPackage(archive,candidate,'1.3.3',hash);
  fs.writeFileSync(path.join(candidate,'gpt-niang-usage','Install.ps1'),'changed');
  assert.throws(()=>validateExtractedPackage(archive,candidate,'1.3.3',hash));
});
test('manual and old automatic modes perform no network or installation work',async t=>{
  for(const bound of [false,true]){
    const config=setup(t),preferences=path.join(config.dataDir,'update-preferences.json');
    fs.writeFileSync(preferences,'{"automatic":true}');
    const configFile=path.join(config.appDir,'installation.json');
    fs.writeFileSync(configFile,JSON.stringify(config));
    if(bound){
      fs.mkdirSync(config.updateAgent);
      fs.writeFileSync(path.join(config.updateAgent,'binding.json'),JSON.stringify(config));
      fs.writeFileSync(path.join(config.updateAgent,'update-transaction.json'),'{"phase":"prepared"}');
    }
    const before=bound?fs.readdirSync(config.updateAgent):null;
    const unexpected=()=>assert.fail('Update requested an external operation');
    for(const mode of ['manual','automatic','automatic-enabled']){
      await runUpdate(config,{mode,fetchBytes:unexpected,launch:unexpected,cleanup:unexpected});
      if(process.platform==='win32'){
        const entry=fileURLToPath(new URL('../runtime/update.mjs',import.meta.url));
        const result=spawnSync(process.execPath,[entry,configFile,mode],{windowsHide:true,encoding:'utf8',timeout:5000});
        assert.equal(result.status,0,result.stderr);
      }
    }
    assert.deepEqual(fs.readdirSync(config.dataDir),['update-preferences.json']);
    assert.equal(fs.readFileSync(preferences,'utf8'),'{"automatic":true}');
    if(bound){
      assert.deepEqual(fs.readdirSync(config.updateAgent),before);
      assert.equal(fs.readFileSync(path.join(config.updateAgent,'update-transaction.json'),'utf8'),'{"phase":"prepared"}');
    }else assert.equal(fs.existsSync(config.updateAgent),false);
  }
});
test('a cleanup failure preserves its transaction and can be retried',async t=>{
  const config=setup(t),journal=path.join(config.updateAgent,'update-transaction.json');
  fs.mkdirSync(config.updateAgent);
  const record=JSON.stringify({phase:'committed',cleanupPending:true});
  fs.writeFileSync(journal,record);
  await runUpdate(config,{mode:'cleanup',cleanup:async()=>{throw new Error('Backup is occupied');}});
  const status=path.join(config.dataDir,'update-status.json');
  assert.equal(fs.readFileSync(journal,'utf8'),record);
  assert.equal(JSON.parse(fs.readFileSync(status)).phase,'cleanup-failed');
  await runUpdate(config,{mode:'cleanup',cleanup:async()=>{fs.writeFileSync(journal,JSON.stringify({phase:'committed'}));}});
  assert.equal(JSON.parse(fs.readFileSync(status)).phase,'manual-only');
});
test('real cleanup helper reclaims an interrupted cache and releases its lock',{skip:process.platform!=='win32'},async t=>{
  const config=setup(t),token=randomUUID(),job=path.join(config.dataDir,'updates',token);
  fs.mkdirSync(job,{recursive:true});fs.mkdirSync(config.updateAgent,{recursive:true});
  fs.writeFileSync(path.join(job,'update-job.json'),JSON.stringify({schema:1,token,appDir:config.appDir,dataDir:config.dataDir}));
  fs.writeFileSync(path.join(job,'release.zip'),'interrupted');
  for(const name of ['update-helper.ps1','update-common.ps1','supervisor-task.ps1','install-preflight.ps1']){
    fs.copyFileSync(new URL('../runtime/'+name,import.meta.url),path.join(config.updateAgent,name));
  }
  const executable=path.join(process.env.WINDIR,'System32','WindowsPowerShell','v1.0','powershell.exe');
  const identity=spawnSync(executable,['-NoProfile','-Command','[Security.Principal.WindowsIdentity]::GetCurrent().User.Value'],{windowsHide:true,encoding:'utf8',timeout:15000});
  assert.equal(identity.status,0,identity.stderr);
  fs.writeFileSync(path.join(config.updateAgent,'binding.json'),JSON.stringify({sid:identity.stdout.trim(),appDir:config.appDir,dataDir:config.dataDir}));
  await runUpdate(config,{mode:'cleanup'});
  assert.equal(fs.existsSync(job),false);
  assert.equal(fs.existsSync(path.join(config.updateAgent,'update.lock')),false);
});
test('cross-process lock is exclusive and a foreign token cannot release it',t=>{
  const dir=temporary(t),lock=acquireUpdateLock(dir);assert.equal(acquireUpdateLock(dir),null);
  const ownerFile=path.join(dir,'update.lock','owner.json');fs.writeFileSync(ownerFile,JSON.stringify({pid:process.pid,token:'foreign'}));lock.release();assert.ok(fs.existsSync(ownerFile));
});
test('cleanup leaves damaged and unfinished transactions for recovery',async t=>{
  const config=setup(t),file=path.join(config.updateAgent,'update-transaction.json');
  fs.mkdirSync(config.updateAgent);
  for(const contents of ['{broken','{"phase":"prepared"}']){
    fs.writeFileSync(file,contents);
    let called=false;
    await runUpdate(config,{mode:'cleanup',cleanup:async()=>{called=true;}});
    assert.equal(called,false);
    assert.equal(fs.readFileSync(file,'utf8'),contents);
    assert.equal(JSON.parse(fs.readFileSync(path.join(config.dataDir,'update-status.json'))).phase,'cleanup-failed');
  }
});
test('concurrent stale Windows lock recovery grants ownership to one live process',{skip:process.platform!=='win32'},async t=>{
  const dir=temporary(t),lockDir=path.join(dir,'update.lock');fs.mkdirSync(lockDir);fs.writeFileSync(path.join(lockDir,'owner.json'),'{"pid":0,"token":"stale"}');
  const module=new URL('../runtime/update.mjs',import.meta.url).href;
  const code=`import {acquireUpdateLock} from ${JSON.stringify(module)};const lock=acquireUpdateLock(process.argv[1]);console.log(JSON.stringify({token:lock?.owner.token??null}));process.stdin.resume();process.stdin.once('data',()=>{lock?.release();process.exit(0);});`;
  const children=Array.from({length:2},()=>spawn(process.execPath,['--input-type=module','-e',code,dir],{windowsHide:true,stdio:['pipe','pipe','pipe']}));
  t.after(()=>{for(const child of children)if(child.exitCode===null)child.kill();});
  const owners=await Promise.all(children.map(child=>new Promise((resolve,reject)=>{
    const timeout=setTimeout(()=>reject(new Error('Lock bridge timed out')),20000);let out='',err='';
    child.stdout.on('data',chunk=>{out+=chunk;if(out.includes('\n')){clearTimeout(timeout);resolve(JSON.parse(out.split('\n')[0]));}});
    child.stderr.on('data',chunk=>{err+=chunk;});child.on('error',reject);
    child.on('exit',code=>{clearTimeout(timeout);if(code!==0)reject(new Error('Lock bridge failed: '+err));});
  })));
  assert.equal(owners.filter(owner=>owner.token).length,1);
  await Promise.all(children.map(child=>new Promise(resolve=>{child.once('exit',resolve);child.stdin.end('release\n');})));
});
test('quota requests return retryable UPDATING without starting a worker',async t=>{
  const config=setup(t);fs.writeFileSync(path.join(config.dataDir,'update-installing.json'),JSON.stringify({pid:process.pid}));
  const snapshot=await requestRefresh(config,'unused',{startWorker:()=>assert.fail('Worker must not start')});assert.equal(snapshot.retryable,true);assert.equal(snapshot.errorCode,'UPDATING');
});
