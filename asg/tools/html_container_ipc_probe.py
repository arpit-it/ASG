# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fixed zero-allowance IPC experiment; never a candidate execution API."""
import argparse
import errno
import json
import shutil
import subprocess

import html_container_worker_probe as worker

# Linux/ARM64 ABI in the exact cached image. No arbitrary names or attributes.
CHILD = r'''import ctypes,errno,json,os,resource
report={'limits':None,'nofile':None,'open_fds':None,'attempts':0,'errno':None,'created':False,'cleared':True}
try:
 resource.setrlimit(resource.RLIMIT_MSGQUEUE,(0,0))
 report['limits']=list(resource.getrlimit(resource.RLIMIT_MSGQUEUE))
 report['nofile']=list(resource.getrlimit(resource.RLIMIT_NOFILE))
 report['open_fds']=len(os.listdir('/proc/self/fd'))
 if report['limits']!=[0,0] or report['nofile']!=[64,64] or not 0<report['open_fds']<=8:raise ValueError('limits')
 class Attr(ctypes.Structure):
  _fields_=[('flags',ctypes.c_long),('maxmsg',ctypes.c_long),('msgsize',ctypes.c_long),('curmsgs',ctypes.c_long),('reserved',ctypes.c_long*4)]
 library=ctypes.CDLL(None,use_errno=True)
 library.mq_open.argtypes=[ctypes.c_char_p,ctypes.c_int,ctypes.c_uint,ctypes.POINTER(Attr)]
 library.mq_open.restype=ctypes.c_int
 library.mq_close.argtypes=[ctypes.c_int];library.mq_close.restype=ctypes.c_int
 library.mq_unlink.argtypes=[ctypes.c_char_p];library.mq_unlink.restype=ctypes.c_int
 name=('/asg-fixed-ipc-'+str(os.getpid())).encode('ascii')
 attrs=Attr();attrs.maxmsg=1;attrs.msgsize=1
 report['attempts']=1
 descriptor=library.mq_open(name,os.O_RDWR|os.O_CREAT|os.O_EXCL|os.O_NONBLOCK,0o600,ctypes.byref(attrs))
 report['errno']=ctypes.get_errno() if descriptor<0 else 0
 if descriptor>=0:
  report['created']=True;report['cleared']=False
  try:closed=library.mq_close(descriptor)==0
  finally:unlinked=library.mq_unlink(name)==0
  report['cleared']=closed and unlinked
except Exception:
 pass
print(json.dumps(report,separators=(',',':')))
'''
SCRIPT = r"""const {spawn}=require('node:child_process');setTimeout(()=>process.exit(2),15000);
const refused=()=>console.log(JSON.stringify({kind:'ASG_IPC_REFUSED'}));
const child=spawn('/usr/bin/python3',['-I','-S','-B','-c',""" + json.dumps(CHILD) + r"""],
 {env:{PATH:'/usr/bin:/bin'},stdio:['ignore','pipe','ignore']});
let output='',overflow=false;
child.stdout.on('data',b=>{if(output.length+b.length>4096)overflow=true;else output+=b.toString('utf8');});
child.once('error',refused);
child.once('close',code=>{try {
 if(code!==0||overflow)throw Error('child');
 console.log(JSON.stringify({kind:'ASG_IPC_RESULT',child:process.pid,proof:JSON.parse(output)}));
} catch(e) {refused();}});
setInterval(()=>{},1000);
"""
LIMITATIONS = ('Fixed child zero-allowance refusal only; not an exclusive per-container '
               'message-queue budget, aggregate storage or arbitrary candidate containment. '
               'Owner/default limits are unchanged; trusted timers are not an untrusted-code deadline.')


def observed(value):
    if not isinstance(value, dict) or set(value) != {'kind', 'child', 'proof'} or \
            value['kind'] != 'ASG_IPC_RESULT' or type(value['child']) is not int or value['child'] <= 0:
        return False
    proof = value['proof']
    if not isinstance(proof, dict) or set(proof) != {'limits', 'nofile', 'open_fds', 'attempts', 'errno', 'created', 'cleared'}:
        return False
    for key, expected in [('limits', [0, 0]), ('nofile', [64, 64])]:
        if proof[key] != expected or not isinstance(proof[key], list) or any(type(x) is not int for x in proof[key]):
            return False
    return (type(proof['open_fds']) is int and 0 < proof['open_fds'] <= 8 and
            type(proof['attempts']) is int and proof['attempts'] == 1 and
            type(proof['errno']) is int and proof['errno'] == errno.EMFILE and
            proof['created'] is False and proof['cleared'] is True)


class IpcProbe(worker.Probe):
    script = SCRIPT
    ready_kind = 'ASG_IPC_ZERO_READY'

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
            result['ipc_observation'] = self.observation
        return result

    def preflight(self):
        result = super().preflight()
        result['limitations'] = LIMITATIONS
        return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--execute', action='store_true', help='Run one fixed zero-limit child; never pull.')
    args = parser.parse_args(argv)
    try:
        docker = shutil.which('docker')
        worker.require(docker is not None, 'docker-unavailable')
        probe = IpcProbe(docker)
        result = probe.execute() if args.execute else dict(probe.preflight(), executed=False)
    except (worker.Refused, OSError, ValueError, subprocess.SubprocessError):
        result = {'eligible': False, 'executed': False, 'passed': False,
                  'failure': 'preflight-refused', 'limitations': LIMITATIONS}
    print(json.dumps(result, sort_keys=True))
    return 0 if result.get('passed', result.get('eligible', False)) else 1


if __name__ == '__main__':
    raise SystemExit(main())
