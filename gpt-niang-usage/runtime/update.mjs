import fs from 'node:fs';
import path from 'node:path';
import {createHash, randomUUID} from 'node:crypto';
import {inflateRawSync} from 'node:zlib';
import {spawn,spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {atomicJson} from './usage.mjs';

const MAX_ZIP = 50 * 1024 * 1024, MAX_EXPANDED = 100 * 1024 * 1024;
const read = file => {try{return JSON.parse(fs.readFileSync(file,'utf8'));}catch{return null;}};
const readTransaction = file => {
  if(!fs.existsSync(file))return null;
  const record=read(file);
  if(!record || typeof record!=='object' || Array.isArray(record))throw new Error('Invalid update transaction; recover it before starting another update');
  return record;
};
const alive = pid => {try{process.kill(pid,0);return true;}catch{return false;}};
export function versionParts(version) {
  const match = /^v?(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.exec(version);
  return match ? match.slice(1).map(BigInt) : null;
}
let crcTable;
function crc32(bytes) {
  crcTable??=Array.from({length:256},(_,n)=>{for(let i=0;i<8;i++)n=(n&1)?0xedb88320^(n>>>1):n>>>1;return n>>>0;});
  let crc=0xffffffff;for(const byte of bytes)crc=crcTable[(crc^byte)&255]^(crc>>>8);
  return (crc^0xffffffff)>>>0;
}
export function safeZipName(name) {
  if(!name || name.includes('\\') || name.startsWith('/') || /[\x00-\x1f\x7f:<>"|?*]/.test(name))throw new Error('Unsafe ZIP path');
  const pieces=name.replace(/\/$/,'').split('/');
  if(name.length>1024 || pieces.some(part=>!part || part.length>255 || ['.','..','.git'].includes(part.toLowerCase()) || /[. ]$/.test(part) || /^(con|prn|aux|nul|conin\$|conout\$|com[1-9¹²³]|lpt[1-9¹²³])(?:\.|$)/i.test(part)))throw new Error('Illegal Windows ZIP path');
  if(/\.(exe|dll)$/i.test(name))throw new Error('Unexpected executable in update');
}

// Validate the central directory and every local record before writing any file.
// ZIP64, encryption, links, duplicate paths and overlapping records are not supported.
export function inspectZip(bytes) {
  if(bytes.length>MAX_ZIP || bytes.length<22)throw new Error('Invalid ZIP size');
  let end=-1;
  for(let i=bytes.length-22;i>=Math.max(0,bytes.length-65557);i--)if(bytes.readUInt32LE(i)===0x06054b50 && i+22+bytes.readUInt16LE(i+20)===bytes.length){end=i;break;}
  if(end<0)throw new Error('ZIP directory missing');
  const count=bytes.readUInt16LE(end+10),offset=bytes.readUInt32LE(end+16),size=bytes.readUInt32LE(end+12);
  if(!count || count>1000 || bytes.readUInt16LE(end+4) || bytes.readUInt16LE(end+6) || bytes.readUInt16LE(end+8)!==count || offset+size!==end)throw new Error('Unsupported ZIP directory');
  let cursor=offset,total=0;const entries=[],names=new Set(),ranges=[];
  for(let i=0;i<count;i++) {
    if(cursor+46>end || bytes.readUInt32LE(cursor)!==0x02014b50)throw new Error('Invalid ZIP entry');
    const flags=bytes.readUInt16LE(cursor+8),method=bytes.readUInt16LE(cursor+10),crc=bytes.readUInt32LE(cursor+16),compressed=bytes.readUInt32LE(cursor+20),expanded=bytes.readUInt32LE(cursor+24);
    const length=bytes.readUInt16LE(cursor+28),extra=bytes.readUInt16LE(cursor+30),comment=bytes.readUInt16LE(cursor+32),local=bytes.readUInt32LE(cursor+42);
    if(cursor+46+length+extra+comment>end || bytes.readUInt16LE(cursor+34) || (flags&~0x808) || ![0,8].includes(method))throw new Error('Unsupported ZIP entry');
    const raw=bytes.subarray(cursor+46,cursor+46+length),name=new TextDecoder('utf-8',{fatal:true}).decode(raw);safeZipName(name);
    const mode=bytes.readUInt32LE(cursor+38)>>>16,type=mode&0xf000;
    if(bytes.readUInt32LE(cursor+38)&0x400)throw new Error('ZIP reparse points are forbidden');
    if(type && type!==0x8000 && type!==0x4000)throw new Error('ZIP links or special files are forbidden');
    if(type===0x4000 && !name.endsWith('/'))throw new Error('ZIP directory type mismatch');
    const key=name.replace(/\/$/,'').toLowerCase();if(names.has(key))throw new Error('Duplicate ZIP path');names.add(key);
    total+=expanded;if(total>MAX_EXPANDED)throw new Error('ZIP expansion exceeds size limit');
    if(local+30>offset || bytes.readUInt32LE(local)!==0x04034b50 || bytes.readUInt16LE(local+6)!==flags || bytes.readUInt16LE(local+8)!==method)throw new Error('Invalid ZIP local record');
    const localNameLength=bytes.readUInt16LE(local+26),localExtra=bytes.readUInt16LE(local+28),start=local+30+localNameLength+localExtra,finish=start+compressed;
    if(finish>offset || !raw.equals(bytes.subarray(local+30,local+30+localNameLength)))throw new Error('ZIP local path mismatch');
    if(ranges.some(([a,b])=>local<b && finish>a))throw new Error('Overlapping ZIP records');ranges.push([local,finish]);
    let data;
    try{data=method===0?bytes.subarray(start,finish):inflateRawSync(bytes.subarray(start,finish),{maxOutputLength:Math.max(1,expanded)});}catch{throw new Error('Invalid ZIP compression');}
    if(data.length!==expanded || crc32(data)!==crc || (name.endsWith('/') && expanded!==0))throw new Error('ZIP entry integrity mismatch');
    entries.push({name,data});cursor+=46+length+extra+comment;
  }
  if(cursor!==end)throw new Error('ZIP directory size mismatch');
  const roots=new Set(entries.map(entry=>entry.name.split('/')[0]));if(roots.size!==1)throw new Error('Unexpected package roots');
  const root=[...roots][0],files=new Map(entries.filter(entry=>!entry.name.endsWith('/')).map(entry=>[entry.name.slice(root.length+1),entry.data]));
  for(const name of files.keys())for(let dir=path.posix.dirname(name);dir!=='.';dir=path.posix.dirname(dir))if(files.has(dir))throw new Error('ZIP file/directory collision');
  return {entries,root,files};
}
export function validatePackage(zip,version) {
  const json=name=>{try{return JSON.parse(zip.files.get(name).toString('utf8'));}catch{throw new Error('Invalid package metadata: '+name);}};
  if(json('gpt-niang-usage/.codex-plugin/plugin.json').version!==version || json('gpt-niang-usage/package.json').version!==version)throw new Error('Package version mismatch');
  json('.agents/plugins/marketplace.json');
  const required=json('gpt-niang-usage/runtime/install-files.json');
  if(!Array.isArray(required) || required.length>200)throw new Error('Invalid installation file list');
  for(const name of ['Install.ps1','runtime/update.mjs','runtime/update-helper.ps1','runtime/update-agent.ps1','runtime/update-lock.ps1','runtime/install-preflight.ps1','runtime/update-common.ps1',...required]) {
    safeZipName(name.replaceAll('\\','/'));
    if(!zip.files.has('gpt-niang-usage/'+name.replaceAll('\\','/')))throw new Error('Required package file missing: '+name);
  }
  for(const name of zip.files.keys())if(/(^|\/)(installation|settings|update-preferences|update-transaction)\.json$/i.test(name))throw new Error('Local state in release package');
}
export function validateExtractedPackage(archive,candidate,version,hash) {
  const bytes=fs.readFileSync(archive);
  if(createHash('sha256').update(bytes).digest('hex')!==hash.toLowerCase())throw new Error('Downloaded archive changed');
  const zip=inspectZip(bytes);validatePackage(zip,version);
  const found=new Set();
  const walk=directory=>{
    for(const name of fs.readdirSync(directory)) {
      const file=path.join(directory,name),stat=fs.lstatSync(file);
      if(stat.isSymbolicLink())throw new Error('Link in extracted package');
      if(stat.isDirectory())walk(file);
      else {
        const relative=path.relative(candidate,file).split(path.sep).join('/'),expected=zip.files.get(relative);
        if(!stat.isFile() || !expected || stat.size!==expected.length || !fs.readFileSync(file).equals(expected))throw new Error('Extracted package changed: '+relative);
        found.add(relative);
      }
    }
  };
  if(fs.lstatSync(candidate).isSymbolicLink())throw new Error('Linked candidate directory');
  walk(candidate);if(found.size!==zip.files.size)throw new Error('Extracted package files missing');
}

export function acquireUpdateLock(agentDir) {
  fs.mkdirSync(agentDir,{recursive:true});const dir=path.join(agentDir,'update.lock');
  try{fs.mkdirSync(dir);}catch(error){
    if(error.code!=='EEXIST')throw error;
    const owner=read(path.join(dir,'owner.json'));
    // An incomplete owner record is not reclaimed until its creator had time to publish it.
    if(owner ? [owner.pid,owner.helperPid].some(pid=>Number.isSafeInteger(pid)&&pid>0&&alive(pid)) : Date.now()-fs.statSync(dir).mtimeMs<60000)return null;
    if(process.platform!=='win32')throw new Error('Stale update recovery supports Windows only');
    const bridge=spawnSync(path.join(process.env.WINDIR,'System32','WindowsPowerShell','v1.0','powershell.exe'),['-NoProfile','-ExecutionPolicy','Bypass','-File',fileURLToPath(new URL('./update-lock.ps1',import.meta.url)),'-AgentDir',path.resolve(agentDir),'-OwnerPid',String(process.pid)],{windowsHide:true,encoding:'utf8',timeout:15000});
    if(bridge.error)throw new Error('Could not recover the stale update lock');
    if(bridge.status===2)return null;
    if(bridge.status!==0)throw new Error('Could not recover the stale update lock');
    const claimed=JSON.parse(bridge.stdout.trim());
    if(claimed.pid!==process.pid || read(path.join(dir,'owner.json'))?.token!==claimed.token)throw new Error('Update lock claim mismatch');
    return updateLockHandle(dir,claimed);
  }
  const owner={pid:process.pid,token:randomUUID(),at:Date.now()};atomicJson(path.join(dir,'owner.json'),owner);
  return updateLockHandle(dir,owner);
}
const updateLockHandle=(dir,owner)=>({owner,release(){if(read(path.join(dir,'owner.json'))?.token===owner.token)fs.rmSync(dir,{recursive:true});}});
export async function runUpdate(config,{mode='manual',agentDir,cleanup}={}) {
  // Legacy update requests never fetch or install a release.
  if(mode!=='cleanup')return;
  agentDir??=config.updateAgent??path.join(process.env.LOCALAPPDATA??'','GPTNiangUsage','update-agent');
  cleanup??=token=>new Promise((resolve,reject)=>{
    const child=spawn(path.join(process.env.WINDIR,'System32','WindowsPowerShell','v1.0','powershell.exe'),['-NoProfile','-ExecutionPolicy','Bypass','-File',path.join(agentDir,'update-helper.ps1'),'-Cleanup','-Token',token],{windowsHide:true,stdio:'ignore'});
    child.once('error',reject);child.once('exit',code=>code===0?resolve():reject(new Error('更新檔案清理未完成，請關閉佔用舊檔案的程序後重新啟動。')));
  });

  const stateFile=path.join(config.dataDir,'update-status.json');
  let lock;
  try {
    lock=acquireUpdateLock(agentDir);
    if(!lock)return;
    const journalFile=path.join(agentDir,'update-transaction.json');
    const journal=readTransaction(journalFile);
    if(journal && !['committed','rolled-back'].includes(journal.phase))throw new Error('Unfinished update requires recovery from the stable launcher');
    await cleanup(lock.owner.token);
    if(readTransaction(journalFile)?.cleanupPending)throw new Error('Previous update cleanup is still pending');
    if(read(stateFile)?.phase==='cleanup-failed')atomicJson(stateFile,{phase:'manual-only'});
  } catch(error) {
    atomicJson(stateFile,{phase:'cleanup-failed',message:error.message});
  } finally {
    lock?.release();
  }
}

if(process.argv[1] && path.resolve(process.argv[1])===fileURLToPath(import.meta.url)) {
  if(process.platform!=='win32')throw new Error('The updater supports Windows only');
  if(process.argv[2]==='--validate-package'){
    validateExtractedPackage(process.argv[3],process.argv[4],process.argv[5],process.argv[6]);process.exit(0);
  }
  if(process.argv[3]!=='cleanup')process.exit(0);
  const config=read(process.argv[2]);
  if(!config?.appDir || !config.dataDir || !versionParts(config.version) || path.resolve(config.appDir)!==path.dirname(path.resolve(process.argv[2])))throw new Error('Invalid updater configuration');
  const agentDir=config.updateAgent??path.join(process.env.LOCALAPPDATA,'GPTNiangUsage','update-agent'),binding=read(path.join(agentDir,'binding.json'));
  if(!binding || path.resolve(binding.appDir)!==path.resolve(config.appDir) || path.resolve(binding.dataDir)!==path.resolve(config.dataDir))throw new Error('Updater installation binding mismatch');
  await runUpdate(config,{mode:'cleanup',agentDir});
}
