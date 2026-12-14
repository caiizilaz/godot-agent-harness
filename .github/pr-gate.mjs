// Local pre-PR evidence. Only run a reviewed copy. No network, push or PR commands here.
import {createHash, randomUUID} from 'node:crypto';
import {execFileSync, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {pathToFileURL} from 'node:url';

const CHECKS = [["python3","-m","unittest","discover","-s","tools/tests"],["bash","tools/test.sh"],["bash","tools/lint.sh"]];
const hash = data => createHash('sha256').update(data).digest('hex');
const digest = data => hash(JSON.stringify(data));
const required = (condition, message) => { if (!condition) throw Error(message); };
const text = value => typeof value === 'string' && value.trim().length > 0;
const sha = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
const read = file => JSON.parse(fs.readFileSync(file, 'utf8'));
const isTest = file => /(?:^|\/)(?:tests?|__tests__)\//.test(file) ||
  /(?:^|\/)test_[^/]+\.(gd|py)$|_test\.go$|\.(test|spec)\.[cm]?[jt]sx?$/.test(file);
const isDoc = file => /^(?:docs\/.*|[^/]+)\.(md|rst)$/i.test(file);

function snapshot(cwd, ref, clean) {
  const git = (...args) => execFileSync('git', ['--no-optional-locks', ...args], {
    cwd, encoding:'utf8', timeout:15000, maxBuffer:16*1024*1024, stdio:['ignore','pipe','pipe']
  }).trimEnd();
  required(git('rev-parse','--show-prefix') === '', 'Run at repository root');
  required(text(ref) && !ref.startsWith('-'), 'Specify the target branch');
  const base = git('rev-parse','--verify','--end-of-options',ref+'^{commit}');
  const head = git('rev-parse','HEAD');
  const branch = git('symbolic-ref','--short','HEAD');
  const dir = git('rev-parse','--absolute-git-dir');
  const receipt = path.join(dir,'pr-quality-v1.json');
  git('merge-base','--is-ancestor',base,head);
  if (clean) {
    required(!git('status','--porcelain=v1','-z','-uall','--ignore-submodules=none'), 'Commit or isolate outstanding changes');
    git('diff','--check',base,head,'--');
  }
  const files = [...new Set([
    ...git('diff','--no-renames','--name-only','-z',base,'--').split('\0'),
    ...git('ls-files','--others','--exclude-standard','-z').split('\0')
  ].filter(Boolean))].sort();
  required(files.length, 'Empty change');
  const tests = files.filter(isTest);
  const source = files.filter(file => !isDoc(file) && !isTest(file));
  const entries = files.map(file => {
    const p = path.join(cwd,file);
    const stat = fs.lstatSync(p,{throwIfNoEntry:false});
    if (!stat) return [file,'deleted'];
    if (stat.isSymbolicLink()) return [file,'link',fs.readlinkSync(p)];
    if (!stat.isFile()) return [file,'other'];
    return [file,stat.mode & 0o111,hash(fs.readFileSync(p))];
  });
  const testEntries = entries.filter(([file])=>isTest(file));
  const testHash = digest(testEntries);
  const script = path.join(cwd,'.github/pr-gate.mjs');
  required(fs.lstatSync(script).isFile() && fs.realpathSync(script)===path.join(fs.realpathSync(cwd),'.github/pr-gate.mjs'),
    'Gate must be a regular local file');
  const code = fs.readFileSync(script,'utf8');
  const policy = hash(code);
  // Compare declared argv as data. Never eval, import or run branch code in the verifier.
  const declared = JSON.parse(code.match(/^const CHECKS = (.+);$/m)?.[1] ?? 'null');
  required(Array.isArray(declared) && declared.length && declared.every(a=>Array.isArray(a) && a.length &&
    a.every(text)), 'Expected a complete suite list');
  const plan = digest(declared);
  return {receipt, base, head, branch, policy, plan, testHash, tree:digest(entries),
    hasTest:testEntries.some(e=>e.length===3 && sha(e[2])),
    kind:source.length?'code':tests.length?'tests':'docs'};
}

function validateReview(state, r) {
  required(r && r.base===state.base && r.head===state.head && r.run===state.run, 'Stale review');
  required(text(r.author) && text(r.reviewer) && r.author.trim().toLowerCase()!==r.reviewer.trim().toLowerCase(),
    'Separate reviewer required');
  required(r.verdict==='pass' && [r.scope,r.risk,r.rollback].every(text), 'Review incomplete');
  required(Array.isArray(r.findings) && r.findings.every(f=>f?.status==='fixed' &&
    [f.issue,f.fix,f.retest].every(text)), 'Resolve and retest every finding');
}

function validateTests(s, state) {
  required(state?.base===s.base && state.branch===s.branch && state.policy===s.policy &&
    state.head===s.head && state.tree===s.tree && state.kind===s.kind, 'Stale evidence');
  required(text(state.run) && Array.isArray(state.checks) && state.checks.length>0 &&
    digest(state.checks.map(c=>c?.argv))===s.plan &&
    state.checks.every(c=>c?.exit===0 && sha(c.log) && Array.isArray(c.argv) && c.argv.length),
    'Full checks required');
  if (s.kind==='code') {
    required(s.hasTest && state.red?.testHash===s.testHash && state.red.exit===1 &&
      text(state.red.expected) && sha(state.red.log) && state.green?.exit===0 &&
      sha(state.green.log) && state.green.testHash===s.testHash &&
      digest(state.red.argv)===digest(state.green.argv) &&
      state.checks.some(c=>digest(c.argv)===digest(state.green.argv)), 'RED and GREEN required');
  }
}

// Use a trusted copy of this verifier. Never import a module from the proposed branch.
export function verifyQuality(cwd, base, head) {
  const s=snapshot(cwd,base,true);
  required(s.head===head && s.base===base, 'Changed revisions');
  required(!fs.existsSync(s.receipt+'.lock'), 'New checks in progress');
  const state=read(s.receipt);
  validateTests(s,state);
  validateReview(state,state.review);
  required(!fs.existsSync(s.receipt+'.lock') && digest(read(s.receipt))===digest(state),'Evidence changed');
  return digest(state);
}

function run(cwd,argv,expected) {
  const result=spawnSync(argv[0],argv.slice(1),{cwd,encoding:'utf8',shell:false,
    timeout:3600000,maxBuffer:64*1024*1024,stdio:['ignore','pipe','pipe']});
  const output=(result.stdout||'')+(result.stderr||'');
  process.stderr.write(output);
  required(!result.error && !result.signal && output.trim(), 'No usable test output');
  if (expected !== undefined) {
    required(result.status===1 && output.includes(expected) &&
      !/MODULE_NOT_FOUND|command not found|no tests found|SyntaxError|Parse Error|ENOENT/i.test(output),
      'Expected assertion failure required');
  } else {
    required(result.status===0 && !/(?:^|\n)(?:ℹ\s*)?tests\s+0\s*(?:\n|$)|\b0\/0 passed|no tests found/i.test(output),
      'Checks failed or no tests ran');
  }
  return {argv,exit:result.status,log:hash(output),at:new Date().toISOString()};
}

function save(file,state) {
  const tmp=file+'.'+randomUUID();
  fs.writeFileSync(tmp,JSON.stringify(state,null,2)+'\n',{flag:'wx',mode:0o600});
  fs.renameSync(tmp,file);
}

function main([action,ref,...args]) {
  const cwd=process.cwd();
  required(['red','green','verify','review','check','status'].includes(action),'Use red, green, verify, review, check or status');
  const clean=!['red','green'].includes(action);
  const s=snapshot(cwd,ref,clean);
  if(action==='check') return console.log('PR quality PASS '+verifyQuality(cwd,s.base,s.head));
  if(action==='status') return console.log(JSON.stringify(read(s.receipt),null,2));
  required(digest(CHECKS)===s.plan,'Run the gate from the current checkout');
  const lock=s.receipt+'.lock';
  fs.mkdirSync(lock);
  try {
    const old=fs.existsSync(s.receipt)?read(s.receipt):{};
    const same=old.branch===s.branch && old.base===s.base && old.policy===s.policy;
    const state={base:s.base,head:s.head,branch:s.branch,tree:s.tree,kind:s.kind,policy:s.policy};
    if(action==='review') {
      const pending={...old,review:null};
      save(s.receipt,pending);
      validateTests(s,pending);
      const report=read(args[0]);
      validateReview(pending,report);
      pending.review=report;
      required(digest(snapshot(cwd,ref,true))===digest(s),'Worktree changed during review');
      save(s.receipt,pending);
      return console.log('Review recorded. Run check immediately before PR.');
    }
    if(action!=='red' && same && old.red?.testHash===s.testHash) state.red=old.red;
    if(action==='verify' && state.red && old.green?.testHash===s.testHash) state.green=old.green;
    save(s.receipt,state); // Revoke previous approval before any rerun.
    if(action==='red') {
      const [number,expected]=args;
      const argv=CHECKS[Number(number)-1];
      required(s.kind==='tests' && s.hasTest,'RED requires tests before implementation');
      required(argv && text(expected) && expected.trim().length>=5,'Provide suite number and expected failing assertion');
      state.red={...run(cwd,argv,expected),expected,testHash:s.testHash};
    } else if(action==='green') {
      required(state.red && s.kind==='code','Missing matching RED or implementation');
      const argv=CHECKS.find(a=>digest(a)===digest(state.red.argv));
      required(argv,'Suite changed');
      state.green={...run(cwd,argv),testHash:s.testHash};
    } else {
      required(s.kind!=='code'||(state.red && state.green),'Code needs red then green');
      state.checks=CHECKS.map(argv=>run(cwd,argv));
      state.run=randomUUID();
      validateTests(s,state);
    }
    required(digest(snapshot(cwd,ref,clean))===digest(s),'Worktree changed during checks');
    save(s.receipt,state);
    console.log(JSON.stringify(state,null,2));
  } finally {fs.rmdirSync(lock)}
}
if (process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href) {
  try {main(process.argv.slice(2))}
  catch(e) {console.error('PR blocked:',e.message);process.exitCode=1}
}
