# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fixed browser startup experiment; never grants project HTML execution."""
import argparse
import json
import re
import shutil
import subprocess

import html_container_worker_probe as worker

# No automation library can silently add sandbox-disabling launch arguments.
# The directory is from the exact cached image, never a host/project path.
SCRIPT = r"""const fs=require('node:fs'),{spawn}=require('node:child_process');
let layout=[];
const refused=reason=>console.log(JSON.stringify({kind:'ASG_BROWSER_REFUSED',reason,layout}));
setTimeout(()=>process.exit(2),15000);
try {
 layout=fs.readdirSync('/ms-playwright').filter(x=>/^[a-zA-Z0-9_.-]{1,80}$/.test(x)).slice(0,16);
 const roots=layout.filter(x=>/^chromium-[0-9]+$/.test(x));
 if(roots.length!==1){refused('browser-layout-unavailable');throw Error('refused');}
 const candidates=['chrome-linux-arm64/chrome']
 .map(x=>'/ms-playwright/'+roots[0]+'/'+x).filter(x=>fs.existsSync(x));
 layout=layout.concat(fs.readdirSync('/ms-playwright/'+roots[0]).filter(x=>/^[a-zA-Z0-9_.-]{1,80}$/.test(x)).slice(0,16).map(x=>roots[0]+'/'+x));
 if(candidates.length!==1){refused('browser-layout-unavailable');throw Error('refused');}
 const executable=candidates[0];
 const browser=spawn(executable,['--headless','--disable-dev-shm-usage',
 '--no-first-run','--no-default-browser-check','--user-data-dir=/tmp/asg-browser',
 '--dump-dom','data:text/html,<html><body>ASG_FIXED_BROWSER_STARTUP</body></html>'],
 {env:{HOME:'/tmp',TMPDIR:'/tmp',PATH:'/usr/bin:/bin'},stdio:['ignore','pipe','pipe']});
 let output='',errors='',overflow=false;
 browser.stderr.on('data',b=>{if(errors.length+b.length>32768)overflow=true;
 else errors+=b.toString('utf8');});
 browser.stdout.on('data',b=>{if(output.length+b.length>32768)overflow=true;
 else output+=b.toString('utf8');});
 browser.on('error',()=>refused('browser-launch-failed'));
 browser.on('close',code=>{
 if(code===0&&!overflow&&output.includes('<body>ASG_FIXED_BROWSER_STARTUP</body>'))
 console.log(JSON.stringify({kind:'ASG_BROWSER_STARTUP_READY',child:browser.pid}));
 else refused(/sandbox|namespace|Operation not permitted/i.test(errors)?
 'sandbox-startup-refused':'browser-startup-refused');
 });
} catch(e) {if(e.message!=='refused')refused('browser-launch-failed');}
setInterval(()=>{},1000);
"""
LIMITATIONS = ('Fixed synthetic startup only. Browser has exited before readiness; '
               'subsequent Stop proves only wrapper container cleanup, not renderer Stop. '
               'No project input, interactive execution, adversarial containment, '
               'remote authentication or unavailable-platform acceptance.')


class BrowserProbe(worker.Probe):
    script = SCRIPT
    ready_kind = 'ASG_BROWSER_STARTUP_READY'

    def call(self, *args):
        raw = super().call(*args)
        if args[0] == 'logs' and raw:
            value = worker.decoded(raw)
            reasons = {'browser-layout-unavailable', 'browser-launch-failed',
                       'sandbox-startup-refused', 'browser-startup-refused'}
            if isinstance(value, dict) and value.get('kind') == 'ASG_BROWSER_REFUSED' and \
                    isinstance(value.get('reason'), str) and value['reason'] in reasons:
                self.refusal = value['reason']
                layout = value.get('layout')
                if isinstance(layout, list) and len(layout) <= 32 and all(
                        isinstance(x, str) and re.fullmatch(r'[a-zA-Z0-9_.-]{1,80}(?:/[a-zA-Z0-9_.-]{1,80})?', x)
                        for x in layout):
                    self.layout = layout
        return raw

    def execute(self):
        result = super().execute()
        if hasattr(self, 'refusal'):
            result['startup_refusal'] = self.refusal
        if hasattr(self, 'layout'):
            result['cached_browser_layout'] = self.layout
        return result

    def preflight(self):
        result = super().preflight()
        result['limitations'] = LIMITATIONS
        return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--execute', action='store_true', help='Run one fixed synthetic startup; never pull.')
    args = parser.parse_args(argv)
    try:
        docker = shutil.which('docker')
        worker.require(docker is not None, 'docker-unavailable')
        probe = BrowserProbe(docker)
        result = probe.execute() if args.execute else dict(probe.preflight(), executed=False)
    except (worker.Refused, OSError, ValueError, subprocess.SubprocessError):
        result = {'eligible': False, 'executed': False, 'passed': False,
                  'failure': 'preflight-refused', 'limitations': LIMITATIONS}
    print(json.dumps(result, sort_keys=True))
    return 0 if result.get('passed', result.get('eligible', False)) else 1


if __name__ == '__main__':
    raise SystemExit(main())
