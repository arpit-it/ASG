# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fixed PID-quota experiment; never a candidate execution API."""
import argparse
import json
import shutil
import subprocess

import html_container_worker_probe as worker

# Finite authored children only, even if quota metadata is misleading.
SCRIPT = r"""const fs=require('node:fs'),{spawn}=require('node:child_process');
setTimeout(()=>process.exit(2),15000);
const refused=()=>console.log(JSON.stringify({kind:'ASG_PID_QUOTA_REFUSED'}));
function counter() {
 const text=fs.readFileSync('/sys/fs/cgroup/pids.events','utf8');
 if(text.length>4096)throw Error('counter-bound');
 const matches=[...text.matchAll(/^max ([0-9]+)$/gm)];
 if(matches.length!==1)throw Error('counter-format');
 const count=Number(matches[0][1]);
 if(!Number.isSafeInteger(count))throw Error('counter-range');
 return count;
}
try {
 if(fs.readFileSync('/sys/fs/cgroup/pids.max','utf8').trim()!=='32')throw Error('quota');
 const before=counter();
 function attempt(i) {
  if(i>=40){refused();return;}
  const child=spawn('/bin/sleep',['15'],{env:{PATH:'/usr/bin:/bin'},stdio:'ignore'});
  child.once('spawn',()=>attempt(i+1));
  child.once('error',e=>{
   try {const valid=e.code==='EAGAIN'&&counter()>before;
    console.log(JSON.stringify(valid?{kind:'ASG_PID_QUOTA_READY',child:process.pid}:
     {kind:'ASG_PID_QUOTA_REFUSED'}));
   } catch(e) {refused();}
  });
 }
 attempt(0);
} catch(e) {refused();}
setInterval(()=>{},1000);
"""
LIMITATIONS = ('Fixed authored PID refusal and kernel counter observation only; not memory, '
               'aggregate disk, arbitrary candidate containment or renderer cleanup. '
               'The trusted worker timer is not an untrusted-code deadline boundary.')


class PidProbe(worker.Probe):
    script = SCRIPT
    ready_kind = 'ASG_PID_QUOTA_READY'

    def preflight(self):
        result = super().preflight()
        result['limitations'] = LIMITATIONS
        return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--execute', action='store_true', help='Run finite fixed children; never pull.')
    args = parser.parse_args(argv)
    try:
        docker = shutil.which('docker')
        worker.require(docker is not None, 'docker-unavailable')
        probe = PidProbe(docker)
        result = probe.execute() if args.execute else dict(probe.preflight(), executed=False)
    except (worker.Refused, OSError, ValueError, subprocess.SubprocessError):
        result = {'eligible': False, 'executed': False, 'passed': False,
                  'failure': 'preflight-refused', 'limitations': LIMITATIONS}
    print(json.dumps(result, sort_keys=True))
    return 0 if result.get('passed', result.get('eligible', False)) else 1


if __name__ == '__main__':
    raise SystemExit(main())
