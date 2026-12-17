# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fixed read-only joint pair profile. No legacy DTO/receipt conversion."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import signal
import stat
import sys

def bundled(name):
    spec=importlib.util.spec_from_file_location('asg_joint_pair_'+name,Path(__file__).with_name(name+'.py'))
    value=importlib.util.module_from_spec(spec);sys.modules[spec.name]=value;spec.loader.exec_module(value);return value

base=bundled('imported_linked_commit_edit_comparison')
joint_reader=bundled('imported_joint_commit_copy_recheck')
class Reader:
    # Exactly ten audited attributes; no dynamic module forwarding.
    Observer=joint_reader.Observer
    Refusal=joint_reader.Refusal
    signature=staticmethod(joint_reader.signature)
    timestamp=staticmethod(joint_reader.timestamp)
    unique=staticmethod(joint_reader.unique)
    path=staticmethod(joint_reader.path)
    label=staticmethod(joint_reader.label)
    overlaps=staticmethod(joint_reader.overlaps)
    COMPONENT=joint_reader.COMPONENT
    FACTS=joint_reader.FACTS

LIMIT=32768
PROFILE=base.JOINT_PROFILE
canonical=base.canonical
selection=base.selection
FACTS=base.FACTS
KEYS=base.JOINT_KEYS

def binding(d,digest):
    return base.joint_binding(d,digest)


def response(d,digest,reader,reason=None,facts=None,matching=False):
    return base.joint_response(d,digest,reader,reason,facts,matching)


def request(raw,reader):
    return base.joint_request(raw,reader)


class Comparison(base.observer_class(Reader)):
    def read_facade(self,d):
        # Physical containment state only, never a legacy request or receipt.
        return dict(root=d['root'],metadata_root=d['metadata_root'],common_root=d['common_root'],python=d['python'],
                    destination=d['original_destination'],run_name=d['original_run'],copy_path=d['original_copy'])

    def response(self,reason=None,facts=None,matching=False):
        return response(self.intent,self.digest,Reader,reason=reason,facts=facts,matching=matching)


def observe(raw,candidate):
    return Comparison(request(raw,Reader),candidate).run_comparison()


def main(argv):
    try:
        if len(argv)!=1:raise ValueError()
        fd=os.open(argv[0],os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
        try:
            info=os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink!=1 or info.st_size>LIMIT:raise ValueError()
            raw=os.read(fd,LIMIT+1).decode('utf-8')
            if len(raw.encode('utf-8'))!=info.st_size:raise ValueError()
            current=os.fstat(fd)
            if (current.st_dev,current.st_ino,current.st_size,current.st_mtime_ns,current.st_ctime_ns)!=(info.st_dev,info.st_ino,info.st_size,info.st_mtime_ns,info.st_ctime_ns):raise ValueError()
        finally:os.close(fd)
        reader=Reader;data=request(raw,reader)
        candidate=bundled('prepare_self_candidate');signal.signal(signal.SIGTERM,candidate.request_stop)
        observer=Comparison(data,candidate);value=observer.run_comparison()
        try:observer.check()
        except reader.Refusal as error:value=observer.refusal(error.reason)
        sys.stdout.write(observer.payload)
        return 2 if value['status']=='refused' else 0
    except (OSError,ValueError,TypeError,UnicodeError,RecursionError):
        print('Joint-copy comparison unavailable.',file=sys.stderr);return 2


if __name__=='__main__':raise SystemExit(main(sys.argv[1:]))
