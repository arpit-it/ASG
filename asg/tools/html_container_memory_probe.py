# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fixed container memory-limit experiment; never a candidate execution API."""
import argparse
import json
import shutil
import subprocess

import html_container_worker_probe as worker

CHILD = ('const held=[];for(let i=0;i<40;i++)held.push(Buffer.alloc(8388608,0x61));'
         'setTimeout(()=>process.exit(3),1000);')
SCRIPT = r"""const fs=require('node:fs'),{spawn}=require('node:child_process');
setTimeout(()=>process.exit(2),15000);
const refused=()=>console.log(JSON.stringify({kind:'ASG_MEMORY_QUOTA_REFUSED'}));
function read(name) {
 const text=fs.readFileSync('/sys/fs/cgroup/'+name,'utf8');
 if(text.length>4096)throw Error('metadata-bound');
 return text.trim();
}
function counters() {
 const text=read('memory.events'),result={};
 for(const key of ['max','oom','oom_kill']) {
  const matches=[...text.matchAll(new RegExp('^'+key+' ([0-9]+)$','gm'))];
  if(matches.length!==1)throw Error('counter-format');
  const count=Number(matches[0][1]);
  if(!Number.isSafeInteger(count))throw Error('counter-range');
  result[key]=count;
 }
 return result;
}
try {
 if(read('memory.max')!=='268435456'||read('memory.swap.max')!=='0'||
    read('memory.oom.group')!=='0')throw Error('limits');
 const before=counters();
 const child=spawn('/usr/bin/node',['--max-old-space-size=32','-e',
""" + json.dumps(CHILD) + r"""],{env:{PATH:'/usr/bin:/bin'},stdio:'ignore'});
 child.once('error',refused);
 child.once('close',(code,signal)=>{
  try {
   if(!Number.isSafeInteger(child.pid)||child.pid<=0||child.pid>2147483647)throw Error('child-identity');
   console.log(JSON.stringify({kind:'ASG_MEMORY_RESULT',child:child.pid,
   signal,limits:{memory:268435456,swap:0,group:0},before,after:counters()}));}
  catch(e) {refused();}
 });
} catch(e) {refused();}
setInterval(()=>{},1000);
"""
LIMITATIONS = ('Fixed authored child termination and memory-counter correlation only; '
               'not a hard no-overshoot bound, aggregate disk, arbitrary candidate '
               'containment or renderer cleanup. Trusted timers are not an untrusted-code deadline.')
COUNTERS = {'max', 'oom', 'oom_kill'}


def observed(value):
    if not isinstance(value, dict) or set(value) != {'kind', 'child', 'signal', 'limits', 'before', 'after'}:
        return False
    if value['kind'] != 'ASG_MEMORY_RESULT' or value['signal'] != 'SIGKILL' or \
            type(value['child']) is not int or value['child'] <= 0:
        return False
    limits = value['limits']
    if not isinstance(limits, dict) or limits != {'memory': worker.MEMORY, 'swap': 0, 'group': 0} or \
            any(type(x) is not int for x in limits.values()):
        return False
    for key in ('before', 'after'):
        counters = value[key]
        if not isinstance(counters, dict) or set(counters) != COUNTERS or any(
                type(x) is not int or not 0 <= x <= 9007199254740991 for x in counters.values()):
            return False
    return all(value['after'][key] > value['before'][key] for key in COUNTERS)


class MemoryProbe(worker.Probe):
    script = SCRIPT
    ready_kind = 'ASG_MEMORY_QUOTA_READY'

    def call(self, *args):
        raw = super().call(*args)
        if args[0] == 'logs' and raw:
            value = worker.decoded(raw)
            if observed(value):
                self.observation = value
                return json.dumps({'kind': self.ready_kind, 'child': value['child']})
        return raw

    def execute(self):
        result = super().execute()
        if hasattr(self, 'observation'):
            result['memory_observation'] = self.observation
        return result

    def preflight(self):
        result = super().preflight()
        result['limitations'] = LIMITATIONS
        return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--execute', action='store_true', help='Run one finite allocation child; never pull.')
    args = parser.parse_args(argv)
    try:
        docker = shutil.which('docker')
        worker.require(docker is not None, 'docker-unavailable')
        probe = MemoryProbe(docker)
        result = probe.execute() if args.execute else dict(probe.preflight(), executed=False)
    except (worker.Refused, OSError, ValueError, subprocess.SubprocessError):
        result = {'eligible': False, 'executed': False, 'passed': False,
                  'failure': 'preflight-refused', 'limitations': LIMITATIONS}
    print(json.dumps(result, sort_keys=True))
    return 0 if result.get('passed', result.get('eligible', False)) else 1


if __name__ == '__main__':
    raise SystemExit(main())
