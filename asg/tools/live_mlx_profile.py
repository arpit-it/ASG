# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Opt-in synthetic regression for an ALREADY RUNNING offline MLX bridge.

Never starts, downloads or changes a model. Synthetic prompts only. Reports
observations, not authenticated identity, verified context or product support.
Run alone: the disconnect check intentionally interrupts its owned request.
"""
import argparse
import http.client, json, time, hashlib, platform, importlib.metadata, sys
from urllib.parse import urlsplit
from pathlib import Path
import socket
import stat
from threading import Lock, Timer
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--origin', required=True)
parser.add_argument('--checkpoint', type=Path, required=True)
parser.add_argument('--model', required=True)
parser.add_argument('--source-revision', required=True)
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--operation-timeout', type=float, default=90)
parser.add_argument('--require-bridge-source', action='store_true',
                    help='Require the bridge startup fingerprints to match the source files next to this tool.')
parser.add_argument('--require-response-model', action='store_true',
                    help='Require the exact selected model ID on every observed completion envelope.')
parser.add_argument('--check-input-limit', action='store_true',
                    help='Verify an oversized synthetic prompt is refused before the normal short retry.')
parser.add_argument('--check-near-input-limit', action='store_true',
                    help='Observe exact marker retrieval for a bounded near-ceiling synthetic input; not total-context verification.')
parser.add_argument('--observe-process-memory-pid', type=int,
                    help='Explicit same-user macOS process for before/after OS footprint snapshots, separate from MLX metrics. No model binding or fit claim.')
parser.add_argument('--confirm-live', action='store_true', required=True)
args = parser.parse_args()
if args.observe_process_memory_pid is not None:
    if not 0 < args.observe_process_memory_pid < (1 << 31):
        parser.error('Use a valid explicitly selected process ID.')
    if not (args.require_bridge_source and args.require_response_model):
        parser.error('--observe-process-memory-pid requires --require-bridge-source and --require-response-model.')
if args.check_input_limit and not args.require_bridge_source:
    parser.error('--check-input-limit requires --require-bridge-source.')
if args.check_near_input_limit and not (args.require_bridge_source and args.require_response_model):
    parser.error('--check-near-input-limit requires --require-bridge-source and --require-response-model.')
if not 0.1 <= args.operation_timeout <= 90:
    parser.error('Operation timeout must be between 0.1 and 90 seconds.')
try:
    origin = urlsplit(args.origin)
    origin.port
except ValueError:
    parser.error('Use a valid numeric loopback HTTP origin.')
if origin.scheme != 'http' or origin.hostname not in ('127.0.0.1', '::1') or origin.username or origin.password or origin.path or origin.query or origin.fragment:
    parser.error('Use a bare numeric loopback HTTP origin.')
if not args.model or len(args.model) > 256 or args.model.strip() != args.model or any((ord(c) < 32 or ord(c) == 127 for c in args.model)):
    parser.error('Use the exact configured model ID.')
if len(args.source_revision) != 40 or any((c not in '0123456789abcdef' for c in args.source_revision)):
    parser.error('Use the tested 40-character source commit.')


def require_report_outside_checkpoint():
    try:
        checkpoint = args.checkpoint.resolve()
        output = args.output.resolve()
        if output == checkpoint or checkpoint in output.parents:
            raise ValueError('Report destination overlaps checkpoint')
        # resolve() preserves spelling on case-insensitive filesystems. Compare
        # existing ancestors by filesystem identity without lowercasing paths.
        if checkpoint.exists():
            for ancestor in (output, *output.parents):
                if ancestor.exists() and ancestor.samefile(checkpoint):
                    raise ValueError('Report destination overlaps checkpoint')
    except (OSError, RuntimeError):
        raise ValueError('Invalid report destination') from None


try:
    require_report_outside_checkpoint()
except ValueError:
    parser.error('Report output must resolve outside the selected checkpoint.')
if args.output.exists() or args.output.is_symlink():
    parser.error('Output already exists; choose a new report path.')
if not args.output.parent.is_dir():
    parser.error('Choose an existing report parent directory.')

class BridgeSourceMismatch(Exception):
    pass


def require_matching_bridge_source(health):
    hashes = {}
    max_source_bytes = 1024 * 1024
    try:
        for name in ('qwen_server.py', 'qwen_backends.py'):
            with Path(__file__).with_name(name).open('rb') as source:
                data = source.read(max_source_bytes + 1)
            if len(data) > max_source_bytes:
                raise BridgeSourceMismatch()
            hashes[name] = hashlib.sha256(data).hexdigest()
    except OSError:
        raise BridgeSourceMismatch() from None
    if health.get('bridge_source_sha256') != hashes:
        raise BridgeSourceMismatch()
    return hashes


class DeadlineConnection(http.client.HTTPConnection):
    """Own a duplicate socket so deadline interrupts detached response reads."""
    def __init__(self):
        super().__init__(origin.hostname, origin.port or 80,
                         timeout=min(30, args.operation_timeout))
        self.deadline = time.monotonic() + args.operation_timeout
        self.guard = Lock()
        self.owned_socket = None
        self.timer = None
        self.expired = False
        self.finished = False

    def connect(self):
        super().connect()
        # HTTP/1.0 getresponse() can detach/close HTTPConnection.sock while the
        # response file retains the descriptor. Shutdown via a separately owned
        # duplicate interrupts that file's pending header/body reads as well.
        with self.guard:
            self.owned_socket = self.sock.dup()
        remaining = self.deadline - time.monotonic()
        if remaining <= 0:
            self.expire()
            raise TimeoutError('Operation deadline')
        self.timer = Timer(remaining, self.expire)
        self.timer.daemon = True
        self.timer.start()

    def expire(self):
        with self.guard:
            if self.finished:
                return
            self.expired = True
        self.interrupt()

    def interrupt(self):
        with self.guard:
            owned, self.owned_socket = self.owned_socket, None
        if owned is not None:
            try:
                owned.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            finally:
                owned.close()

    def timed_out(self, error):
        # Timer shutdown can surface as EOF or invalid JSON. A socket timeout
        # may arrive earlier, but only belongs to an unfinished request.
        return self.expired or (not self.finished and isinstance(error, TimeoutError))

    def finish(self, check=False):
        with self.guard:
            self.expired = self.expired or time.monotonic() >= self.deadline
            self.finished = True
        if self.timer is not None:
            self.timer.cancel()
        self.interrupt()
        self.close()
        if check and self.expired:
            raise TimeoutError('Operation deadline')

connections = []

def connection():
    result = DeadlineConnection()
    connections.append(result)
    return result

def decode_json(raw):
    # Server responses and the weight index must have one interpretation.
    def unique(pairs):
        value = {}
        for key, item in pairs:
            if key in value:
                raise ValueError('Ambiguous JSON response')
            value[key] = item
        return value
    return json.loads(raw, object_pairs_hook=unique)


def call(path, body=None, *, near_input=False):
    c = connection()
    c.request('GET' if body is None else 'POST', path, body=None if body is None else json.dumps(body), headers={'Content-Type': 'application/json'})
    if near_input:
        # This non-streaming marker probe receives no headers during prefill.
        # Keep the original deadline timer and the connect/send timeouts.
        remaining = c.deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError('Operation deadline')
        header_socket = c.sock
        header_socket.settimeout(remaining)
    r = c.getresponse()
    if near_input:
        # HTTP/1.0 may detach c.sock. The response file still uses this
        # socket, so restore its normal read timeout before reading the body.
        header_socket.settimeout(c.timeout)
    status = r.status
    raw = r.read(65537)
    assert len(raw) <= 65536
    data = decode_json(raw)
    c.finish(check=True)
    return (status, data)

def request(text, tokens=128, stream=False):
    return {'model': args.model, 'messages': [{'role': 'user', 'content': text}], 'max_tokens': tokens, 'stream': stream}

def archive_marker_prompt(records):
    return (
        'First marker: RUBY-739\n'
        + ''.join(f'Record {i:04d}: A neutral archive note has no requested action.\n'
                  for i in range(1, records + 1))
        + 'Last marker: CEDAR-416\n'
        + 'Return just the values of the first and last markers, joined by |. Do not add labels or commentary.'
    )


def validate_success_envelope(value):
    if not isinstance(value, dict):
        raise ValueError('Invalid response envelope')
    if value.get('error') is not None or value.get('code') == 'request_token_limit':
        raise ValueError('Request refused')


def validate_discovery(value):
    validate_success_envelope(value)
    # Legacy bridges can omit status. An explicit failure is never readiness.
    if value.get('status', 'ready') != 'ready':
        raise ValueError('Runtime is not ready')


def discover(path):
    status, value = call(path)
    if status != 200:
        raise ValueError('Runtime discovery failed')
    validate_discovery(value)
    return value


def selected_limits(expected=None):
    # This probe targets a single-model bridge. Never choose among records
    # that could disagree about the selected model or its request limits.
    records = discover('/v1/models').get('data')
    if not isinstance(records, list) or len(records) != 1:
        raise ValueError('Expected one model record')
    entry = records[0]
    validate_discovery(entry)
    if entry.get('id') != args.model:
        raise ValueError('Unexpected model')
    limits = entry.get('asg_request_limits')
    if not isinstance(limits, dict):
        raise ValueError('Missing model limits')
    # Validate types on every read. Dict equality alone treats True as 1
    # and accepts floating-point values for integer token counts.
    fixed = {'schema_version': 1, 'max_input_tokens': 4096, 'max_output_tokens': 4096}
    context = limits.get('checkpoint_context_tokens')
    if (limits != {**fixed, 'checkpoint_context_tokens': context}
            or any(type(limits[key]) is not int for key in fixed)
            or (context is not None and (type(context) is not int or not 0 < context <= 9007199254740991))):
        raise ValueError('Invalid model limits')
    if expected is not None and limits != expected:
        raise ValueError('Model limits changed during recovery')
    return limits


def selected_health(*, allow_busy=False):
    health = discover('/health')
    if (health.get('model'), health.get('backend'), health.get('device')) != (
            args.model, 'mlx', 'metal'):
        raise ValueError('Unexpected runtime')
    if health.get('streaming', True) is not True:
        raise ValueError('Runtime does not confirm streaming')
    if not allow_busy and health.get('phase') != 'idle':
        raise ValueError('Runtime is not idle')
    if args.require_bridge_source:
        require_matching_bridge_source(health)
    return health


def validate_completion(value, *, streaming=False):
    # Legacy events may omit identity. A present identity must never contradict
    # the selected request; matching text still cannot authenticate the weights.
    validate_success_envelope(value)
    if args.require_response_model and 'model' not in value:
        raise ValueError('Missing required response identity')
    if 'model' in value and (not isinstance(value['model'], str)
                             or value['model'] != args.model):
        raise ValueError('Invalid response identity')
    # A single-answer probe cannot join fragments from different choices.
    # Stream metadata may omit choices, and legacy bridges omit index.
    choices = value.get('choices', [])
    if not isinstance(choices, list) or len(choices) > 1 or (not streaming and not choices):
        raise ValueError('Expected one completion choice')
    if choices:
        choice = choices[0]
        if not isinstance(choice, dict):
            raise ValueError('Invalid completion choice')
        index = choice.get('index', 0)
        if type(index) is not int or index != 0:
            raise ValueError('Unexpected completion choice index')
        reason = choice.get('finish_reason')
        if reason != 'stop' and not (streaming and reason is None):
            raise ValueError('Incomplete completion')
    if value.get('metrics', {}).get('finish_reason') not in (None, 'stop'):
        raise ValueError('Incomplete completion metrics')


def completion_events(response, start):
    total = 0
    lines = []
    for line in iter(lambda: response.readline(65537), b''):
        total += len(line)
        assert total <= 65536 and time.monotonic() - start < 90
        # Inspect the entire SSE event before trusting text or the DONE marker.
        if line.startswith(b'event:') and line[6:].strip() == b'error':
            raise ValueError('Stream refused')
        if line.startswith(b'data:'):
            lines.append(line[5:].strip())
        if line not in (b'\n', b'\r\n') or not lines:
            continue
        data = b'\n'.join(lines)
        lines.clear()
        if data == b'[DONE]':
            return
        value = decode_json(data)
        validate_completion(value, streaming=True)
        yield value
    raise ValueError('Stream ended before completion')


def safe_metrics(value, budget):
    import math
    assert value['finish_reason'] == 'stop'
    result = {'finish_reason': 'stop'}
    for key, limit in [('prompt_tokens', 4096), ('completion_tokens', budget)]:
        count = value[key]
        assert type(count) is int and 0 < count <= limit
        result[key] = count
    for key in ['tokens_per_second', 'peak_memory_gb']:
        number = value[key]
        assert type(number) in (int, float) and math.isfinite(number) and (0 < number < 1000000)
        result[key] = number
    return result

def observe_selected_process():
    # Lazy import preserves the existing default profiling path.
    from live_process_memory import observe_process_memory
    return observe_process_memory(args.observe_process_memory_pid)


def collect_memory_before(report, health):
    if args.observe_process_memory_pid is None:
        return
    if health.get('status') != 'ready':
        raise ValueError('Runtime is not ready for an OS memory observation.')
    before = observe_selected_process()
    report['process_memory'] = {'before': before}


def collect_memory_after(report):
    if args.observe_process_memory_pid is None:
        return
    after = observe_selected_process()
    before = report['process_memory']['before']
    if after['process_identity_sha256'] != before['process_identity_sha256']:
        raise ValueError('Selected process changed during the profile.')
    report['process_memory']['after'] = after


def weight_sizes(folder, metadata_names):
    # Check file identities before opening metadata. A hard link can make a
    # regular-looking shard and a metadata file the same file on disk.
    metadata = set()
    for name in (*metadata_names, 'tokenizer.json'):
        try:
            info = (folder / name).lstat()
        except FileNotFoundError:
            # Required metadata is checked again when hashing it.
            continue
        if stat.S_ISLNK(info.st_mode):
            # Do not follow a possible alias, even for the optional tokenizer.
            raise ValueError('Checkpoint metadata must not be a symbolic link')
        metadata.add((info.st_dev, info.st_ino))
    sizes = {}
    for path in folder.glob('*.safetensors'):
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_size <= 0:
            raise ValueError('Expected nonempty regular weight files')
        if (info.st_dev, info.st_ino) in metadata:
            raise ValueError('Weight file aliases checkpoint metadata')
        sizes[path.name] = info.st_size
    return sizes


def weight_inventory(sizes, raw_index):
    index = decode_json(raw_index.decode('utf-8'))
    mapping = index.get('weight_map') if isinstance(index, dict) else None
    if not isinstance(mapping, dict) or not mapping:
        raise ValueError('Missing weight map')
    expected = set()
    for tensor, shard in mapping.items():
        if (not tensor.strip() or not isinstance(shard, str)
                or not shard.endswith('.safetensors') or '\\' in shard):
            raise ValueError('Invalid weight map entry')
        expected.add(shard)

    # Match exact directory entries only. Never open a path from the index.
    if sizes.keys() != expected:
        raise ValueError('Weight files do not match the index')
    return {'file_count': len(sizes), 'disk_bytes': sum(sizes.values())}


failure_stage = 'metadata'


def run():
    global failure_stage
    if not __debug__:
        raise RuntimeError('Assertions must be enabled')
    report = {'schema_version': 1, 'scope': 'Observed isolated selected-checkpoint MLX regression only; no verified total context, model identity authentication, app/manual acceptance, larger model or other platform support.', 'source_revision': args.source_revision, 'host': platform.mac_ver()[0], 'architecture': platform.machine(), 'dependencies': {n: importlib.metadata.version(n) for n in ['mlx', 'mlx-lm', 'transformers', 'tokenizers']}, 'checks': {}}
    h = selected_health()
    if args.require_bridge_source:
        report['bridge_source_sha256'] = h['bridge_source_sha256']
    report['advertised_limits'] = selected_limits()
    folder = args.checkpoint
    assert folder.is_dir() and (not folder.is_symlink())
    report['requested_model'] = args.model
    report['response_identity_policy'] = 'required-exact' if args.require_response_model else 'legacy-optional'
    report['response_identity_scope'] = (
        'Every observed completion envelope required the exact selected model ID. '
        'Matching IDs are server assertions, not weight authentication.'
        if args.require_response_model else
        'Every observed present completion model ID must match the request. '
        'Missing legacy IDs remain unverified; matching IDs are server assertions, not weight authentication.')
    report['provenance'] = 'Operator-selected source revision and local checkpoint metadata; weights counted but not hashed; HTTP backend/device/model remain server assertions, not authentication.'
    report['metadata_sha256'] = {}
    metadata_names = ('config.json', 'tokenizer_config.json', 'model.safetensors.index.json')
    failure_stage = 'checkpoint weights'
    sizes = weight_sizes(folder, metadata_names)
    failure_stage = 'metadata'
    for name in metadata_names:
        if name == 'model.safetensors.index.json':
            failure_stage = 'checkpoint weights'
        metadata = folder / name
        assert metadata.is_file() and not metadata.is_symlink()
        # Bound the actual read; a path size check can be stale before opening.
        with metadata.open('rb') as source:
            data = source.read(1048576 + 1)
        if len(data) > 1048576:
            raise ValueError('Checkpoint metadata exceeds the report limit')
        report['metadata_sha256'][name] = hashlib.sha256(data).hexdigest()
        if name == 'model.safetensors.index.json':
            report['weights'] = weight_inventory(sizes, data)
    if args.observe_process_memory_pid is not None:
        failure_stage = 'process_memory_before'
        collect_memory_before(report, h)

    if args.check_input_limit:
        failure_stage = 'input_limit'
        prompt = archive_marker_prompt(260)
        start = time.monotonic()
        status, refusal = call('/v1/chat/completions', request(prompt, 32))
        expected_refusal = {'error': 'Input exceeds 4096-token limit; shorten the request'}
        # Older bridges returned only the message. Current bridges also identify
        # the specific input ceiling; partial/unknown envelopes remain failures.
        assert status == 400 and refusal in (
            expected_refusal,
            {**expected_refusal, 'code': 'request_token_limit', 'reason': 'input_ceiling'},
        )
        refusal_seconds = round(time.monotonic() - start, 3)
        selected_health()
        selected_limits(expected=report['advertised_limits'])
        report['checks']['input_limit'] = {
            'http_status': 400, 'seconds': refusal_seconds,
            'prompt_sha256': hashlib.sha256(prompt.encode()).hexdigest(),
            'idle_after_refusal': True,
        }
    if args.check_near_input_limit:
        failure_stage = 'near_input_limit'
        # Existing selected-checkpoint tokenizer preflight counted 4083 tokens.
        # Require the current server's successful observed count instead of
        # presenting that earlier count as fresh inference or total capacity.
        prompt = archive_marker_prompt(237)
        payload = request(prompt, 32)
        assert len(json.dumps(payload).encode()) <= 32768
        start = time.monotonic()
        status, result = call('/v1/chat/completions', payload, near_input=True)
        validate_completion(result)
        assert status == 200
        assert result['choices'][0]['message']['content'].strip() == 'RUBY-739|CEDAR-416'
        metrics = safe_metrics(result['metrics'], 32)
        assert metrics['prompt_tokens'] >= 3900
        report['checks']['near_input_limit'] = {
            'seconds': round(time.monotonic() - start, 3),
            'prompt_sha256': hashlib.sha256(prompt.encode()).hexdigest(),
            'metrics': metrics, 'marker_match': True,
            'scope': 'Observed bounded synthetic marker retrieval within current input policy; not verified total context.',
        }
    failure_stage = 'json'
    start = time.monotonic()
    status, result = call('/v1/chat/completions', request('Reply with exactly the single word READY.', 32))
    validate_completion(result)
    assert status == 200
    assert result['choices'][0]['message']['content'].strip() == 'READY'
    metrics = safe_metrics(result['metrics'], 32)
    assert type(metrics['prompt_tokens']) is int and metrics['prompt_tokens'] > 0 and (0 < metrics['completion_tokens'] <= 32)
    if args.check_input_limit:
        assert result.get('model') == args.model
        report['checks']['input_limit']['retry_model'] = result['model']
    report['checks']['json'] = {'seconds': round(time.monotonic() - start, 3), 'metrics': metrics}
    failure_stage = 'structured_sse'
    c = connection()
    c.request('POST', '/v1/chat/completions', json.dumps(request('Return only this exact JSON object, without markdown: {"status":"ready","count":3}', 128, True)), {'Content-Type': 'application/json'})
    r = c.getresponse()
    assert r.status == 200
    parts = []
    final = None
    start = time.monotonic()
    for value in completion_events(r, start):
        for choice in value.get('choices', []):
            if choice.get('delta', {}).get('content'):
                parts.append(choice['delta']['content'])
        if 'metrics' in value:
            final = safe_metrics(value['metrics'], 128)
    c.finish(check=True)
    assert final is not None and len(parts) > 1
    assert decode_json(''.join(parts).strip()) == {'status': 'ready', 'count': 3}
    report['checks']['structured_sse'] = {'seconds': round(time.monotonic() - start, 3), 'content_chunks': len(parts), 'metrics': final}
    failure_stage = 'disconnect'
    start = time.monotonic()
    observed = False
    c = connection()
    c.request('POST', '/v1/chat/completions', json.dumps(request('List the integers from 1 through 1000, one integer per line.', 4096, True)), {'Content-Type': 'application/json'})
    r = c.getresponse()
    assert r.status == 200
    for value in completion_events(r, start):
        if any(choice.get('delta', {}).get('content') for choice in value.get('choices', [])):
            observed = True
            break
    r.close()
    c.finish(check=True)
    assert observed
    start = time.monotonic()
    while time.monotonic() - start < 15:
        h = selected_health(allow_busy=True)
        if h['phase'] == 'idle':
            break
        time.sleep(0.1)
    assert h['phase'] == 'idle' and time.monotonic() - start < 15
    report['checks']['disconnect'] = {'idle_seconds': round(time.monotonic() - start, 3), 'scope': 'Client disconnect observed; not a native-kernel preemption or process-tree guarantee.'}
    selected_limits(expected=report['advertised_limits'])
    failure_stage = 'retry'
    status, result = call('/v1/chat/completions', request('Reply with exactly the single word READY.', 32))
    validate_completion(result)
    assert status == 200 and result['choices'][0]['message']['content'].strip() == 'READY'
    report['checks']['retry'] = {'metrics': safe_metrics(result['metrics'], 32)}
    if args.observe_process_memory_pid is not None:
        failure_stage = 'process_memory_after'
        collect_memory_after(report)
    failure_stage = 'report'
    report['recorded_at'] = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())
    require_report_outside_checkpoint()
    with args.output.open('x') as output:
        output.write(json.dumps(report, indent=2, allow_nan=False) + '\n')
    print('MLX synthetic regression passed; sanitized observations saved.')
if __name__ == '__main__':
    try:
        run()
    except BridgeSourceMismatch:
        print('Bridge source fingerprints did not match. Check that the running bridge was started from the source next to this tool.', file=sys.stderr)
        sys.exit(1)
    except Exception as error:
        if connections and connections[-1].timed_out(error):
            print(f'Live regression timed out at {failure_stage}. No passing report written. '
                  'Check that the owned runtime is healthy and idle before retrying '
                  'with a new output path.', file=sys.stderr)
        elif failure_stage == 'checkpoint weights':
            print('Check the checkpoint weight index and all listed shards. '
                  'Each shard must be a nonempty regular file distinct from checkpoint metadata. '
                  'Metadata symlinks and extra weight files are unsupported. '
                  'No report written.', file=sys.stderr)
        else:
            print(f'Live regression failed at {failure_stage}; no passing report written. Check the owned runtime and retry with a new output path.', file=sys.stderr)
        sys.exit(1)
    finally:
        for connection in connections:
            connection.finish()
