# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fixed temporary-filesystem quota experiment; never a candidate execution API."""
import argparse
import json
import shutil
import subprocess

import html_container_worker_probe as worker

# Fixed upper bound even if the expected quota is absent. No host paths/mounts.
SCRIPT = r"""const fs=require('node:fs');
setTimeout(()=>process.exit(2),15000);
let fd,total=0,denied=false,valid=false;
try {
 fd=fs.openSync('/tmp/asg-fixed-resource','wx',0o600);
 const block=Buffer.alloc(1048576,0x61);
 for(let i=0;i<17;i++) {
  try {const written=fs.writeSync(fd,block);if(written<=0)break;total+=written;}
  catch(e) {if(e.code==='ENOSPC')denied=true;break;}
 }
 const size=fs.fstatSync(fd).size;
 valid=denied&&total>0&&total<=16777216&&size===total;
} catch(e) {} finally {if(fd!==undefined)fs.closeSync(fd);}
console.log(JSON.stringify(valid?{kind:'ASG_TMPFS_QUOTA_READY',child:process.pid}:
 {kind:'ASG_TMPFS_QUOTA_REFUSED'}));
setInterval(()=>{},1000);
"""
LIMITATIONS = ('Fixed authored tmpfs write refusal only; not aggregate disk, memory, '
               'arbitrary candidate containment, renderer cleanup or platform acceptance. '
               'The trusted worker timer is not an untrusted-code deadline boundary.')


class TmpfsProbe(worker.Probe):
    script = SCRIPT
    ready_kind = 'ASG_TMPFS_QUOTA_READY'

    def preflight(self):
        result = super().preflight()
        result['limitations'] = LIMITATIONS
        return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--execute', action='store_true', help='Run fixed bounded writes; never pull.')
    args = parser.parse_args(argv)
    try:
        docker = shutil.which('docker')
        worker.require(docker is not None, 'docker-unavailable')
        probe = TmpfsProbe(docker)
        result = probe.execute() if args.execute else dict(probe.preflight(), executed=False)
    except (worker.Refused, OSError, ValueError, subprocess.SubprocessError):
        result = {'eligible': False, 'executed': False, 'passed': False,
                  'failure': 'preflight-refused', 'limitations': LIMITATIONS}
    print(json.dumps(result, sort_keys=True))
    return 0 if result.get('passed', result.get('eligible', False)) else 1


if __name__ == '__main__':
    raise SystemExit(main())
