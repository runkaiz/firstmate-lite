import assert from 'node:assert/strict';
import {createAgentSession, DefaultResourceLoader, SettingsManager, SessionManager} from '@earendil-works/pi-coding-agent';
import {resolve} from 'node:path';
import {mkdirSync,writeFileSync,rmSync,readFileSync} from 'node:fs';
import {execFileSync} from 'node:child_process';
const lab=resolve('.stow-validation'), home=resolve(lab,'product-home'), cwd=resolve(lab,'workspace'), agentDir=resolve(lab,'isolated-agent');
for(const p of [home,cwd,agentDir,...['config','data','state','.agents/skills/weave-design-direction'].map(p=>resolve(home,p))]) mkdirSync(p,{recursive:true});
Object.assign(process.env,{FM_HOME:home,FM_ROOT_OVERRIDE:lab,FM_CONFIG_OVERRIDE:'config',FM_DATA_OVERRIDE:'data',PI_CODING_AGENT_DIR:agentDir,PI_OFFLINE:'1'});
for(const key of ['FM_STATE_OVERRIDE','FM_PROJECTS_OVERRIDE']) delete process.env[key];
writeFileSync(resolve(home,'state/.lock'),`${process.pid}\n`);
writeFileSync(resolve(home,'config/startup-memory-budget'),'7500\n');
const owners=['data/learnings.md','data/memory-archive.md','data/backlog.md','data/weave-gpu-grant-ledger.md','.agents/skills/weave-design-direction/SKILL.md'];
for(const owner of owners) writeFileSync(resolve(home,owner),owner==='data/learnings.md'?'K'.repeat(20778):'isolated receipt owner\n');
const base=process.argv.includes('--base');
console.log(`Real Pi 1.7.0 AgentSession; ${base?'BASE':'TARGET'} extension; isolated operational home and separate workspace; no model, provider, credential or Pi API stub.`);
console.log('Shell from home:\n'+execFileSync('bash',[resolve(lab,'bin/fm-startup-memory-budget.sh'),'report'],{cwd:home,encoding:'utf8'}));
try {execFileSync('bash',[resolve(lab,'bin/fm-startup-memory-budget.sh'),'report'],{cwd,encoding:'utf8',stdio:'pipe'}); throw Error('workspace should not resolve relative config');}
catch(e){assert.equal(e.status,2); console.log('Shell from workspace: exit='+e.status+' '+e.stderr.trim());}
let task, completed, failed;
const probe=pi=>{
 pi.on('agent_settled',()=>completed());
 pi.on('before_agent_start',async(event,ctx)=>{
  if(event.messageType!=='custom'||event.message.customType!=='firstmate-stow-request') return;
  try {
   const tools=[]; pi.events.emit('firstmate:native-tools',{register:t=>tools.push(t)});
   const tool=tools.find(t=>t.name==='fm_stow_complete'); assert.ok(tool);
   const episode=event.message.details.episode;
   const submit=async(overrides={})=>tool.execute('real-native-receipt',{episode,complete:true,pending:[],owners,openRecords:'Open records filed in the five authoritative fixture owners.',memoryActions:'Curated fixture learnings; archive and skill owner preserved.',...overrides},undefined,undefined,ctx);
   await task(submit,ctx);
  } catch(e){failed=e;}
  finally {}
 });
};
const settingsManager=SettingsManager.inMemory({compaction:{enabled:false},retry:{enabled:false}});
let session,sessionManager;const errors=[];
async function start(){
const resourceLoader=new DefaultResourceLoader({cwd,agentDir,settingsManager,noExtensions:true,noSkills:true,noPromptTemplates:true,noThemes:true,noContextFiles:true,additionalExtensionPaths:[resolve(lab,base?'baseline/fm-stow.ts':'extensions/fm-stow.ts')],extensionFactories:[probe]});
await resourceLoader.reload();assert.deepEqual(resourceLoader.getExtensions().errors,[]);
sessionManager=SessionManager.create(cwd,resolve(lab,base?'base-sessions':'product-sessions'));
({session}=await createAgentSession({cwd,agentDir,settingsManager,resourceLoader,sessionManager}));
await session.bindExtensions({});session.extensionRunner.onError(e=>errors.push(e));
}
const phase=()=>sessionManager.getBranch().filter(e=>e.customType==='firstmate-stow-state').at(-1)?.data.phase;
const output=(label,result)=>console.log(JSON.stringify({check:label,result,phase:phase()}));
const rejected=(r,...reasons)=>{assert.equal(r.isError,true);for(const reason of reasons)assert.match(r.content[0].text,reason);};
async function scenario(name,args,fn){
 console.log('\nSCENARIO '+name);
 await start();
 const done=new Promise(r=>{completed=r;});task=fn;failed=undefined;
 await session.prompt('/stow'+(args?' '+args:''));await done;
 await session.extensionRunner.createCommandContext().waitForIdle();
 await new Promise(r=>setImmediate(r));
 console.log('Recorded final phase: '+phase());
 writeFileSync(resolve(lab,(base?'base-':'target-')+name.replace(/[^a-z0-9]+/gi,'-')+'.json'),JSON.stringify(sessionManager.getEntries(),null,2));
 session.dispose();
 if(failed)throw failed;
}
try {
 if(base){
  for(const absolute of [false,true]) await scenario(absolute?'valid absolute save-only receipt on base':'valid relative receipt on base',absolute?'save-only':'',async submit=>{const r=await submit({owners:absolute?owners.map(p=>resolve(home,p)):owners});output('base valid receipt',r);rejected(r,/Save incomplete; compaction not requested/);assert.equal(phase(),'incomplete');output('base retry',await submit());});
 }else{
  console.log('\nSCENARIO receipt without an active stow request');
  await start();
  const noRequest=await session.extensionRunner.getToolDefinition('fm_stow_complete').execute('unrequested-receipt',{episode:'unrequested',complete:true,pending:[],owners,openRecords:'filed',memoryActions:'saved'},undefined,undefined,session.extensionRunner.createContext());
  output('no active stow request',noRequest);rejected(noRequest,/no matching stow request on the active session branch/);session.dispose();
  await scenario('normal stow with all five relative owner paths','',async submit=>{const r=await submit();output('valid relative',r);assert.equal(r.isError,false);assert.equal(phase(),'saved');assert.match(r.content[0].text,/Native compaction follows Pi settings/);const dup=await submit();output('duplicate success',dup);rejected(dup,/already saved/);});
  await scenario('save-only with all five absolute owner paths','save-only',async submit=>{const r=await submit({owners:owners.map(p=>resolve(home,p))});output('valid absolute save-only',r);assert.equal(r.isError,false);assert.equal(phase(),'saved');assert.match(r.content[0].text,/Save-only complete/);});
  await scenario('one rejected receipt lists every false or blank field and pending capture','save-only',async submit=>{const r=await submit({complete:false,pending:['unreachable memory tier','unfiled capture'],openRecords:' \n',memoryActions:'',owners:[]});output('invalid fields',r);rejected(r,/complete is false/,/pending captures: "unreachable memory tier", "unfiled capture"/,/openRecords is blank/,/memoryActions is blank/,/owners is empty/);assert.equal(phase(),'incomplete');const retry=await submit();output('retry after rejection',retry);rejected(retry,/already incomplete/);});
  await scenario('missing and blank relative and absolute owners are named','save-only',async submit=>{const r=await submit({owners:[owners[0],'missing-relative','',resolve(home,'missing-absolute')]});output('missing owners',r);rejected(r,/missing or blank owner paths: "missing-relative", "", ".*missing-absolute"/);assert.equal(phase(),'incomplete');});
  await scenario('missing budget configuration names exit code and underlying error','save-only',async submit=>{rmSync(resolve(home,'config/startup-memory-budget'));try{const r=await submit();output('budget command error',r);rejected(r,/budget command exited with code 2/,/file is absent/);assert.equal(phase(),'incomplete');}finally{writeFileSync(resolve(home,'config/startup-memory-budget'),'7500\n');}});
  await scenario('over-budget receipt names the returned budget status','save-only',async submit=>{writeFileSync(resolve(home,'config/startup-memory-budget'),'1\n');try{const r=await submit();output('over-budget',r);rejected(r,/budget_status="over-budget"/);assert.equal(phase(),'incomplete');}finally{writeFileSync(resolve(home,'config/startup-memory-budget'),'7500\n');}});
  await scenario('concurrent receipt is refused while the first real budget process finishes','save-only',async submit=>{const first=submit();const duplicate=await submit();output('concurrent receipt',duplicate);rejected(duplicate,/another receipt is being verified/);const r=await first;output('first receipt',r);assert.equal(r.isError,false);assert.equal(phase(),'saved');});
  await scenario('lock lost during real budget execution names the lost ownership','save-only',async submit=>{const first=submit();writeFileSync(resolve(home,'state/.lock'),'1\n');try{const r=await first;output('lock lost during verification',r);rejected(r,/Firstmate session lock was lost during verification/);assert.equal(phase(),'requested');}finally{writeFileSync(resolve(home,'state/.lock'),`${process.pid}\n`);}const r=await submit();output('ownership restored receipt',r);assert.equal(r.isError,false);assert.equal(phase(),'saved');});
  await scenario('wrong episode and foreign lock refuse without consuming the valid request','save-only',async submit=>{let r=await submit({episode:'wrong-episode'});output('wrong episode',r);rejected(r,/episode id does not match/);assert.equal(phase(),'requested');writeFileSync(resolve(home,'state/.lock'),'1\n');try{r=await submit();output('foreign lock',r);rejected(r,/Firstmate session lock is not owned/);assert.equal(phase(),'requested');}finally{writeFileSync(resolve(home,'state/.lock'),`${process.pid}\n`);}r=await submit();output('valid after refused guards',r);assert.equal(r.isError,false);assert.equal(phase(),'saved');});

 }
 assert.deepEqual(errors,[]);console.log('\nNo extension errors. All receipt assertions passed. Receipt submission used native tool discovery in before_agent_start; no model configured, so the subsequent provider turn ended with Unknown provider before any network request.');
} finally {session.dispose();}
