# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha

"""Local Qwen inference bridge: MLX (preferred) or legacy Torch, with SSE."""
import argparse
import glob
import hashlib
import json
import math
import os
import queue
import re
import stat
import subprocess
import sys
import time
from contextlib import contextmanager, nullcontext
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock, Thread

sys.path.insert(0, str(Path(__file__).parent / '.runtime-deps'))
os.environ['HF_HUB_OFFLINE'] = '1'
os.environ['TRANSFORMERS_OFFLINE'] = '1'

import qwen_backends
from qwen_backends import (GenerationCancelled, RequestTokenLimitError, discover_capabilities,
                           load_backend, select_backend, validate_model_config)



def optional_runtime_metrics(metrics):
    """Keep malformed optional telemetry from invalidating generated text."""
    result = dict(metrics)
    for field in ('tokens_per_second', 'peak_memory_gb'):
        if field not in result:
            continue
        value = result[field]
        # Match the app's optional telemetry range. Check bounds before isfinite
        # so an unexpected huge integer cannot fail float conversion.
        if (type(value) not in (int, float) or not 0 <= value <= 1000000000
                or not math.isfinite(value)):
            result[field] = None
    return result


CHAT_CONTEXT_HEADER = 'X-ASG-Chat-Context'


class DuplicateRequestField(ValueError):
    pass


# Android Emulator forwards this fixed address to the host loopback.
LOCAL_HTTP_HOST = re.compile(
    r'(?:localhost|127\.0\.0\.1|\[::1\]|10\.0\.2\.2)(?::([0-9]{1,5}))?',
    re.ASCII | re.IGNORECASE,
)

LOCAL_HTTP_ORIGIN = re.compile(
    r'http://(?:localhost|127\.0\.0\.1|\[::1\])(?::([0-9]{1,5}))?',
    re.ASCII | re.IGNORECASE,
)


def unique_request_fields(pairs):
    fields = {}
    for name, value in pairs:
        if name in fields:
            raise DuplicateRequestField
        fields[name] = value
    return fields


def bridge_source_hashes():
    max_source_bytes = 1024 * 1024
    files = {
        'qwen_server.py': __file__,
        'qwen_backends.py': qwen_backends.__file__,
    }
    hashes = {}
    try:
        for name, source in files.items():
            if source is None:
                return None
            with Path(source).open('rb') as handle:
                data = handle.read(max_source_bytes + 1)
            if len(data) > max_source_bytes:
                return None
            hashes[name] = hashlib.sha256(data).hexdigest()
    except OSError:
        return None
    return hashes


def create_handler(backend, executor, model_id, model_path):
    source_hashes = bridge_source_hashes()
    lock = Lock()
    phase = {'value': 'idle'}
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def parse_request(self):
            if not super().parse_request():
                return False
            # A loopback listener can still receive a foreign HTTP authority.
            hosts = self.headers.get_all('Host', [])
            match = LOCAL_HTTP_HOST.fullmatch(hosts[0].strip(' \t')) if len(hosts) == 1 else None
            if match is None or (match[1] is not None and not 1 <= int(match[1]) <= 65535):
                self.send_error(403, 'Local Host required')
                return False
            return True

        def local_origin(self):
            origins = self.headers.get_all('Origin', [])
            if not origins:
                return True
            # Origin must be one serialized loopback origin, with no URL
            # credentials, path, or other fields a general URL parser accepts.
            match = LOCAL_HTTP_ORIGIN.fullmatch(origins[0].strip(' \t')) if len(origins) == 1 else None
            return match is not None and (match[1] is None or 1 <= int(match[1]) <= 65535)

        def send_headers(self, code, content_type, length=None):
            self.send_response(code)
            origin = self.headers.get('Origin')
            if origin and self.local_origin():
                self.send_header('Access-Control-Allow-Origin', origin.strip(' \t'))
                self.send_header('Vary', 'Origin')
                self.send_header('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
                self.send_header('Access-Control-Allow-Headers', f'Content-Type, {CHAT_CONTEXT_HEADER}')
                self.send_header('Access-Control-Expose-Headers', CHAT_CONTEXT_HEADER)
            if code == 200 and content_type.startswith('text/event-stream') and self.headers.get(CHAT_CONTEXT_HEADER) == 'checkpoint':
                self.send_header(CHAT_CONTEXT_HEADER, 'checkpoint')
            self.send_header('Content-Type', content_type)
            self.send_header('Cache-Control', 'no-cache')
            if length is not None:
                self.send_header('Content-Length', str(length))
            self.end_headers()

        def respond(self, code, data):
            body = json.dumps(data, allow_nan=False).encode()
            self.send_headers(code, 'application/json', len(body))
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

        def sse(self, event, data):
            # Every current JSON event identifies this configured server, even
            # before content arrives. Keep the literal DONE sentinel unchanged.
            body = data if isinstance(data, str) else json.dumps({**data, 'model': model_id}, allow_nan=False)
            self.wfile.write(f'event: {event}\ndata: {body}\n\n'.encode())
            self.wfile.flush()

        def do_OPTIONS(self):
            self.respond(200 if self.local_origin() else 403, {})

        def do_GET(self):
            if self.path == '/health':
                health = {
                    'status': 'ready', 'phase': phase['value'], 'model': model_id,
                    'model_path': str(model_path), 'device': getattr(backend, 'device', 'unknown'),
                    'backend': backend.kind, 'streaming': True,
                }
                if source_hashes is not None:
                    health['bridge_source_sha256'] = source_hashes
                self.respond(200, health)
            elif self.path == '/v1/models':
                entry = {'id': model_id, 'object': 'model'}
                if backend.kind in ('mlx', 'torch'):
                    # These are bridge policies and checkpoint declarations,
                    # never measured usable capacity or model provenance.
                    entry['asg_request_limits'] = {
                        'schema_version': 1,
                        'max_input_tokens': qwen_backends.MAX_INPUT_TOKENS,
                        'max_output_tokens': 4096,
                        'checkpoint_context_tokens': getattr(backend, 'declared_context_tokens', None),
                    }
                self.respond(200, {'data': [entry]})
            else:
                self.respond(404, {'error': 'Unknown route'})

        def do_POST(self):
            if not self.local_origin() or self.headers.get('Content-Type', '').split(';')[0].strip() != 'application/json':
                self.respond(403, {'error': 'Local JSON requests only'})
                return
            if self.path != '/v1/chat/completions':
                self.respond(404, {'error': 'Unknown route'})
                return
            # This endpoint reads fixed-length JSON only. Do not interpret one
            # of multiple lengths or ignore a different transfer framing.
            if len(self.headers.get_all('Content-Length', [])) > 1 or 'Transfer-Encoding' in self.headers:
                self.respond(400, {'error': 'Unsupported request framing; send one Content-Length and no Transfer-Encoding'})
                return
            modes = self.headers.get_all(CHAT_CONTEXT_HEADER, [])
            checkpoint_chat = bool(modes)
            body_limit = 32768
            if checkpoint_chat:
                context = getattr(backend, 'declared_context_tokens', None)
                if (modes != ['checkpoint'] or backend.kind != 'mlx'
                        or type(context) is not int or context < 2):
                    self.respond(400, {'error': 'Checkpoint chat requires MLX with a declared text context'})
                    return
                # Bound untrusted JSON before reading it. Token admission still
                # uses the exact rendered prompt, including chat-template text.
                body_limit = min(16 * 1024 * 1024, body_limit + 64 * context)
            try:
                self.connection.settimeout(15)
                size = int(self.headers.get('Content-Length', '0'))
                if not 0 < size <= body_limit:
                    self.respond(413, {'error': 'Request size limit'})
                    return
                body = self.rfile.read(size)
                if len(body) != size:
                    self.respond(400, {'error': 'Incomplete request body; send the complete JSON request and retry'})
                    return
                request = json.loads(body, object_pairs_hook=unique_request_fields)
                if request.get('model') != model_id:
                    raise ValueError('Use the configured model ID')
                messages = request.get('messages')
                if (not isinstance(messages, list) or not 1 <= len(messages) <= 32
                        or any(not isinstance(message, dict) for message in messages)):
                    raise ValueError('Invalid text messages')
                # These fields change the meaning of a completion. Never return
                # plain text as if a tool call or output constraint was honored.
                if (request.get('tools') not in (None, [])
                        or request.get('functions') not in (None, [])
                        or request.get('tool_choice') not in (None, 'none')
                        or request.get('function_call') not in (None, 'none')
                        or (request.get('parallel_tool_calls') is not None
                            and request['parallel_tool_calls'] is not False)
                        or any(message.get('role') in ('tool', 'function')
                               or message.get('tool_calls') not in (None, [])
                               or message.get('function_call') is not None
                               or message.get('tool_call_id') is not None
                               for message in messages)):
                    self.respond(400, {'error': 'Tool calls are not supported by this local bridge; send text messages without tools.'})
                    return
                if request.get('response_format') not in (None, {'type': 'text'}):
                    self.respond(400, {'error': 'Constrained JSON formats are not supported by this local bridge; omit response_format or select text.'})
                    return
                if any(message.get('role') not in ('user', 'assistant', 'system')
                       or not isinstance(message.get('content'), str)
                       for message in messages):
                    raise ValueError('Invalid text messages')
                # Only an explicit streaming chat can delegate the budget to MLX.
                # Fixed-budget callers retain their exact limits and default.
                if checkpoint_chat and (request.get('stream') is not True
                                        or 'max_tokens' in request
                                        or 'max_completion_tokens' in request):
                    self.respond(400, {'error': 'Checkpoint chat requires stream=true and no explicit token budget'})
                    return
                budget_field = 'max_tokens'
                if 'max_completion_tokens' in request:
                    if 'max_tokens' in request:
                        self.respond(400, {'error': 'Send only one of max_tokens or max_completion_tokens; no generation started'})
                        return
                    budget_field = 'max_completion_tokens'
                tokens = request.get(budget_field, 256)
                # Preserve the caller's exact budget. bool is an int subclass
                # in Python; coercion/clamping would change request provenance.
                if type(tokens) is not int or not 1 <= tokens <= 4096:
                    self.respond(400, {'error': f'{budget_field} must be an integer from 1 to 4096; no budget was changed or generation started'})
                    return
                if checkpoint_chat:
                    tokens = None
                logprobs = request.get('logprobs')
                top_logprobs = request.get('top_logprobs', 0)
                if ((logprobs is not None and logprobs is not False)
                        or (top_logprobs is not None
                            and (type(top_logprobs) is not int or top_logprobs != 0))):
                    self.respond(400, {'error': 'Token probabilities are not supported by this local bridge'})
                    return
                if request.get('stop') not in (None, []):
                    self.respond(400, {'error': 'Custom stop sequences are not supported by this local bridge'})
                    return
                count = request.get('n', 1)
                if type(count) is not int or count != 1:
                    self.respond(400, {'error': 'n must be 1; this local bridge returns one completion'})
                    return
                streaming = request.get('stream', False)
                if not isinstance(streaming, bool):
                    self.respond(400, {'error': 'stream must be a boolean'})
                    return
            except DuplicateRequestField:
                self.respond(400, {'error': 'Duplicate JSON fields are not supported; send each field once.'})
                return
            except TimeoutError:
                self.respond(408, {'error': 'Request body timed out; send the complete JSON request and retry'})
                return
            # A byte-bounded JSON body can still exhaust decoder recursion.
            # Reject it before acquiring the model lock or invoking a backend.
            except (ValueError, TypeError, AttributeError, OverflowError, RecursionError):
                self.respond(400, {'error': 'Invalid request or model ID'})
                return
            if not lock.acquire(blocking=False):
                self.respond(429, {'error': 'Model busy; cancel or wait for the current request'})
                return
            cancelled = Event()
            dispatched = Event()
            abandoned = Event()
            events = queue.Queue(maxsize=64)
            deadline = time.monotonic() + 180
            phase['value'] = 'thinking'
            def time_remaining():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError('Generation exceeded 180 seconds')
                return remaining

            def active_remaining():
                if cancelled.is_set():
                    raise GenerationCancelled()
                return time_remaining()

            def publish(kind, value):
                while True:
                    remaining = active_remaining()
                    try:
                        events.put((kind, value), timeout=min(0.25, remaining))
                    except queue.Full:
                        continue
                    # A queue wait can consume the remaining request budget.
                    active_remaining()
                    if kind == 'token':
                        phase['value'] = 'writing'
                    return
            def generate():
                # ThreadPoolExecutor can enqueue work before failing to start a
                # thread. A later submit may run that abandoned work: it must
                # neither infer nor release a lock now owned by another request.
                dispatched.wait()
                if abandoned.is_set():
                    return
                try:
                    active_remaining()
                    # The HTTP consumer cancels stalled checkpoint streams.
                    metrics = backend.generate(messages, tokens, publish, cancelled,
                                               None if checkpoint_chat else deadline)
                    publish('finish', metrics)
                except GenerationCancelled:
                    pass
                except Exception as error:
                    try:
                        if isinstance(error, RequestTokenLimitError):
                            publish('request_error', {
                                'error': str(error),
                                'code': 'request_token_limit',
                                'reason': error.reason,
                            })
                            return
                        if getattr(backend, 'device', None) == 'cpu':
                            # Optional CPU tokenizer/model exceptions can contain
                            # prompts, paths or dynamically named types. Keep the
                            # public HTTP boundary fixed, including SSE failures.
                            if isinstance(error, MemoryError):
                                message = 'CPU generation ran out of memory; choose smaller compatible weights or free memory.'
                            elif isinstance(error, TimeoutError):
                                message = 'CPU generation timed out; reduce input or requested output and retry.'
                            else:
                                message = 'CPU generation failed; check input length, compatible local weights, tokenizer and installed loader APIs, then retry.'
                        else:
                            message = str(error) if isinstance(error, (ValueError, TimeoutError)) else f'Local generation failed ({type(error).__name__})'
                        publish('error', message)
                    except (GenerationCancelled, TimeoutError):
                        # The HTTP consumer owns deadline refusal; a late error
                        # must not bypass worker cleanup or release its lock twice.
                        pass
                finally:
                    phase['value'] = 'idle'
                    lock.release()
            try:
                executor.submit(generate)
            except Exception:
                # No worker owns this request. Restore health before releasing
                # the lock, and reject before sending any SSE success headers.
                abandoned.set()
                cancelled.set()
                phase['value'] = 'idle'
                lock.release()
                dispatched.set()
                self.respond(503, {'error': 'Generation worker unavailable; retry the request or restart the local runtime'})
                return
            dispatched.set()
            def emit(name, data):
                time_remaining()
                self.sse(name, data)

            def respond_active(code, data):
                time_remaining()
                self.respond(code, data)

            try:
                if streaming:
                    time_remaining()
                    self.send_headers(200, 'text/event-stream; charset=utf-8')
                    emit('status', {'phase': 'thinking'})
                fragments = []
                writing = False
                while True:
                    remaining = time_remaining()
                    try:
                        kind, value = events.get(timeout=min(1, remaining))
                    except queue.Empty:
                        time_remaining()
                        if streaming:
                            emit('ping', {'phase': phase['value']})
                        continue
                    time_remaining()
                    if kind == 'token':
                        if checkpoint_chat and value:
                            # Renew only on model output, never on keepalive pings.
                            deadline = time.monotonic() + 180
                        if not streaming:
                            fragments.append(value)
                        if not writing:
                            writing = True
                            if streaming:
                                emit('status', {'phase': 'writing'})
                        if streaming:
                            emit('message', {'choices': [{'delta': {'content': value}}]})
                    elif kind == 'finish':
                        value = optional_runtime_metrics(value)
                        reason = value['finish_reason']
                        if streaming:
                            emit('message', {
                                'model': model_id,
                                'choices': [{'delta': {}, 'finish_reason': reason}],
                                'metrics': value,
                            })
                            emit('message', '[DONE]')
                        else:
                            respond_active(200, {'model': model_id, 'choices': [{'message': {'role': 'assistant', 'content': ''.join(fragments)}, 'finish_reason': reason}], 'metrics': value})
                        break
                    else:
                        payload = value if kind == 'request_error' else {'error': value}
                        if streaming:
                            emit('error', payload)
                        else:
                            respond_active(400 if kind == 'request_error' else 500, payload)
                        break
            except (ValueError, TypeError):
                # Serialization happens before response bytes/headers are sent.
                # Never expose unexpected metadata values or fabricate facts.
                payload = {'error': 'Generation response unavailable'}
                if streaming:
                    try:
                        self.sse('error', payload)
                    except OSError:
                        pass
                else:
                    self.respond(500, payload)
            except (BrokenPipeError, ConnectionResetError, TimeoutError, OSError) as error:
                if streaming:
                    try:
                        self.sse('error', {'error': 'Generation interrupted or timed out'})
                    except OSError:
                        pass
                else:
                    self.respond(504, {'error': 'Generation interrupted or timed out'})
            finally:
                cancelled.set()
    return Handler


class CPUStartupError(RuntimeError):
    """Bounded CPU loader failure safe for the CLI boundary."""


class CheckpointError(ValueError):
    """Fixed preflight diagnostic without filenames or checkpoint contents."""


class CPUCheckpointError(CheckpointError):
    """Sanitized checkpoint failure safe for the explicit CPU CLI boundary."""


def _has_nonblank_text(value):
    # Dart also treats U+FEFF as whitespace. Preserve the exact nonblank name.
    return re.search(r'[^\s\ufeff]', value) is not None


def _is_valid_model_id(value):
    # Match LocalModelConfig.isValidModelId without changing the wire identity.
    # Dart counts UTF-16 units, including two per astral scalar.
    return (len(value) <= 4096 and _has_nonblank_text(value)
            and not re.search(r'[\x00-\x1f\x7f\ud800-\udfff]', value)
            and len(value.encode('utf-16-le')) <= 2 * 4096)


def _cpu_checkpoint_details(folder, max_weight_bytes=None):
    """Check local checkpoint structure without reading tensor contents.

    This is preflight only: the trusted loader still validates actual tensors.
    Files may change after inspection; this is not a filesystem sandbox.
    """
    if max_weight_bytes is not None and (type(max_weight_bytes) is not int or max_weight_bytes <= 0):
        raise CPUCheckpointError('CPU weight byte ceiling must be a positive integer')
    try:
        folder = folder.resolve(strict=True)
    except (OSError, RuntimeError):
        raise CPUCheckpointError('CPU checkpoint folder is unavailable; no model was loaded') from None

    try:
        config, weight_bytes, file_count, _ = _checkpoint_details(folder)
    except CheckpointError:
        raise CPUCheckpointError('Invalid CPU checkpoint: require contained config (up to 1 MiB), index (up to 8 MiB) and nonempty safetensors weights') from None
    if max_weight_bytes is not None and weight_bytes > max_weight_bytes:
        raise CPUCheckpointError('CPU checkpoint exceeds configured weight byte ceiling; no model was loaded')
    return config, weight_bytes, file_count


def _checkpoint_file(folder, name):
    path = (folder / name).resolve(strict=True)
    if not path.is_relative_to(folder) or not path.is_file() or path.stat().st_size == 0:
        raise ValueError()
    return path


def _weight_size(path, metadata_stats):
    shard = path.stat()
    # A hard link can disguise metadata even after resolving symlinks.
    if any(os.path.samestat(shard, info) for info in metadata_stats):
        raise ValueError()
    return shard.st_size


def _checkpoint_details(folder):
    """Check required files and retain metadata identities for the selected loader."""

    metadata_stats = []

    def metadata(name, limit):
        # Bound actual reads too: stat alone does not constrain a growing file.
        with _checkpoint_file(folder, name).open('rb') as source:
            metadata_stats.append(os.fstat(source.fileno()))
            content = source.read(limit + 1)
        if len(content) > limit:
            raise ValueError()

        def unique_metadata_fields(pairs):
            result = {}
            for key, value in pairs:
                if key in result:
                    raise ValueError()
                result[key] = value
            return result

        def reject_constant(_):
            # Python accepts bare NaN and infinities outside the JSON grammar.
            raise ValueError()

        return json.loads(content.decode('utf-8'), object_pairs_hook=unique_metadata_fields,
                          parse_constant=reject_constant)

    try:
        config = metadata('config.json', 1024 * 1024)
        if not isinstance(config, dict):
            raise ValueError()
        index = folder / 'model.safetensors.index.json'
        if index.exists() or index.is_symlink():
            manifest = metadata(index.name, 8 * 1024 * 1024)
            weights = manifest.get('weight_map') if isinstance(manifest, dict) else None
            if not isinstance(weights, dict) or not weights or any(
                    not isinstance(key, str) or not _has_nonblank_text(key) or
                    not isinstance(value, str) or not value or Path(value).is_absolute() or
                    '..' in Path(value).parts or not value.endswith('.safetensors')
                    for key, value in weights.items()):
                raise ValueError()
            shards = set(weights.values())
        else:
            shards = set()
        # The loader receives the directory and can see the standalone
        # candidate even when the index only names other shards.
        standalone = folder / 'model.safetensors'
        if not shards or standalone.is_symlink() or standalone.exists():
            shards.add(standalone.name)
        # Tokenizers are optional here. Only compare their file identities,
        # without reading their contents or counting them as weights.
        for name in ('tokenizer.json', 'tokenizer_config.json'):
            try:
                tokenizer = (folder / name).resolve(strict=True)
            except FileNotFoundError:
                continue
            if tokenizer.is_relative_to(folder):
                metadata_stats.append(tokenizer.stat())
        # Count canonical paths once; never open tensor files. This observed
        # disk footprint is not a loader allocation or post-inspection quota.
        paths = {_checkpoint_file(folder, shard) for shard in shards}
        weight_bytes = sum(_weight_size(path, metadata_stats) for path in paths)
        return config, weight_bytes, len(paths), metadata_stats
    except (OSError, ValueError, RuntimeError, OverflowError):
        raise CheckpointError('Invalid checkpoint. Check the local config, weight index and Safetensors files.') from None


def _validate_mlx_weights(folder, metadata_stats):
    """Mirror the native scanner for every top-level file MLX will try to load."""
    # mlx-lm passes the full path to glob without escaping the directory.
    if glob.escape(str(folder)) != str(folder):
        raise CheckpointError('Choose an MLX checkpoint path without wildcard characters or brackets.')
    try:
        found = False
        with os.scandir(folder) as entries:
            for count, entry in enumerate(entries, 1):
                if count > 2000:
                    raise CheckpointError('Choose an MLX checkpoint folder with at most 2000 entries.')
                if entry.name.startswith('model') and entry.name.endswith('.safetensors'):
                    path = _checkpoint_file(folder, entry.name)
                    if _weight_size(path, metadata_stats) < 512:
                        raise ValueError()
                    found = True
        if not found:
            raise ValueError()
    except CheckpointError:
        raise
    except (OSError, ValueError, RuntimeError, OverflowError):
        raise CheckpointError('Invalid MLX weights. Check all top-level model*.safetensors files '
                              'and download complete weights before retrying.') from None


def validate_cpu_checkpoint(folder, max_weight_bytes=None):
    """Preserve the startup contract: return only validated config metadata."""
    return _cpu_checkpoint_details(folder, max_weight_bytes)[0]


def inspect_cpu_checkpoint(folder, max_weight_bytes=None):
    """Private structural report, without optional imports or runtime startup.

    No checkpoint paths, tensor names or arbitrary metadata enter the report.
    Dependencies, tokenizer/tensor validity, RAM fit and inference stay unknown.
    """
    try:
        config, weight_bytes, file_count = _cpu_checkpoint_details(folder, max_weight_bytes)
        validate_model_config('cpu', config)
    except OSError:
        raise ValueError('CPU checkpoint folder is unavailable; no model was loaded') from None
    return {'schema_version': 1, 'backend': 'torch', 'device': 'cpu',
            'experimental': True, 'readiness': 'unverified',
            'checkpoint_structure': 'validated', 'weight_bytes': weight_bytes,
            'weight_file_count': file_count, 'model_compatible': None,
            'memory_adequate': None, 'inference_verified': False,
            'scope': 'Local structure and observed disk bytes only; no dependency, tokenizer, tensor, RAM or inference validation.'}


# The independent interpreter must remain responsive even if a native loader
# holds this interpreter's GIL. EOF on its private pipe disarms it and also
# cleans it up if this runtime exits unexpectedly. No model/path enters argv.
_CPU_LOAD_WATCHDOG = r"""
import os, signal, sys, threading
parent, seconds = int(sys.argv[1]), float(sys.argv[2])
finished = threading.Event()
def watch_pipe():
    sys.stdin.buffer.read(1)
    finished.set()
threading.Thread(target=watch_pipe, daemon=True).start()
os.write(1, b'armed\n')
os.close(1)
if not finished.wait(seconds) and os.getppid() == parent:
    try:
        os.set_blocking(2, False)
        os.write(2, b'CPU model loading deadline exceeded; runtime process stopped. No fallback was started.\n')
    except OSError:
        pass
    finally:
        try:
            os.kill(parent, getattr(signal, 'SIGKILL', signal.SIGTERM))
        except ProcessLookupError:
            pass
# Avoid interpreter finalization waiting on the daemon pipe reader or logging
# to a full stderr pipe after the parent has been terminated.
os._exit(0)
"""


@contextmanager
def cpu_load_deadline(seconds):
    """Guard this dedicated runtime process, including a GIL-holding loader.

    Expiration terminates this process with a platform kill signal, rather than
    pretending to cancel a Future. It does not bound RAM or library descendants.
    """
    try:
        watcher = subprocess.Popen(
            [sys.executable, '-I', '-S', '-c', _CPU_LOAD_WATCHDOG,
             str(os.getpid()), str(seconds)],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    except OSError:
        raise RuntimeError('CPU load watchdog could not start; no model was loaded') from None
    acknowledgement = []
    def read_acknowledgement():
        try:
            acknowledgement.append(watcher.stdout.read(6))
        except OSError:
            pass
    reader = Thread(target=read_acknowledgement, daemon=True)
    try:
        reader.start()
        reader.join(timeout=5)
        if reader.is_alive() or acknowledgement != [b'armed\n'] or watcher.poll() is not None:
            raise RuntimeError('CPU load watchdog did not arm; no model was loaded')
        yield
    finally:
        # Close the disarm pipe even on failed startup. A helper that never
        # acknowledges must be terminated/reaped before returning the failure.
        try:
            watcher.stdin.close()
        except OSError:
            pass
        if reader.is_alive():
            watcher.kill()
        try:
            watcher.wait(timeout=5)
        except subprocess.TimeoutExpired:
            watcher.kill()
            watcher.wait()
        reader.join(timeout=1)
        watcher.stdout.close()


class _ManagedAppLifetime:
    """Any authenticated window's three-second status poll keeps MLX alive."""

    _grace_seconds = 30

    def __init__(self, root=None):
        self._lock = Lock()
        self._events = self._open_events(root) if root is not None else None
        self._last_status_ms = None
        self._expires = time.monotonic() + self._grace_seconds

    def _open_events(self, root):
        # Best-effort observations only. A launch without a complete second
        # line has no known exit reason. Never use these files for control.
        current = root / 'lifetime.jsonl'
        try:
            try:
                if not stat.S_ISREG(current.lstat().st_mode):
                    return None
                os.replace(current, root / 'lifetime-previous.jsonl')
            except FileNotFoundError:
                pass
            # Keep this descriptor through shutdown. A replacement can bind
            # and rotate the file before our Stop reply reaches the client.
            events = open(current, 'xb', buffering=0,
                          opener=lambda path, flags: os.open(path, flags, 0o600))
        except OSError:
            return None
        try:
            start = {'pid': os.getpid(), 'started_ms': time.time_ns() // 1_000_000,
                     'grace_seconds': self._grace_seconds}
            line = (json.dumps(start) + '\n').encode()
            if events.write(line) == len(line):
                return events
        except OSError:
            pass
        try:
            events.close()
        except OSError:
            pass
        return None

    def record_exit(self, reason):
        if self._events is None:
            return
        try:
            with self._events as events:
                end = {'reason': reason, 'ended_ms': time.time_ns() // 1_000_000,
                       'last_status_ms': self._last_status_ms}
                events.write((json.dumps(end) + '\n').encode())
        except OSError:
            pass

    def contact(self, *, stopping):
        with self._lock:
            if self._expires is None:
                return False
            # Explicit Stop owns shutdown and its signed acknowledgement.
            if stopping:
                self._expires = None
                return True
            now = time.monotonic()
            if now >= self._expires:
                # Leave the expired deadline for the watcher to consume once.
                return False
            self._last_status_ms = time.time_ns() // 1_000_000
            self._expires = now + self._grace_seconds
            return True

    def watch(self, expire):
        while True:
            with self._lock:
                if self._expires is None:
                    return
                remaining = self._expires - time.monotonic()
                if remaining <= 0:
                    self._expires = None
                    break
            # Contact only extends the deadline. Recheck it after waking,
            # including on suspend/resume and reconnects during loading.
            time.sleep(remaining)
        expire()


def _managed_control(server, key, port, *, expire_when_disconnected=False):
    """Private app control independent of HTTP requests and model loading."""
    import atexit
    import hmac
    import secrets
    import socket
    import tempfile

    if not re.fullmatch('[a-f0-9]{64}', key):
        raise ValueError('Invalid managed session')
    root = Path(__file__).resolve().parent / f'managed-{port}'
    root.mkdir(mode=0o700, exist_ok=True)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise PermissionError('Private runtime directory required')

    # Keep the Unix path below the macOS sockaddr_un bound, even with a
    # long Application Support path. Do not put credentials in the filename.
    session = secrets.token_hex(16)
    directory = Path('/tmp') / f'asg-{session}'
    directory.mkdir(mode=0o700)
    path = directory / 'control'
    control = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)

    def cleanup():
        control.close()
        try:
            path.unlink(missing_ok=True)
            directory.rmdir()
        except OSError:
            pass

    atexit.register(cleanup)
    control.bind(str(path))
    control.listen(4)
    ready = Event()
    lifetime = _ManagedAppLifetime(root) if expire_when_disconnected else None

    def finish(reason):
        try:
            if lifetime is not None:
                lifetime.record_exit(reason)
        finally:
            os._exit(0)

    def expire():
        # No Stop acknowledgement: the next app may start its trusted worker.
        # Close only this instance's sockets, never signal a PID or remove a
        # service receipt that another launch may already have replaced.
        try:
            server.server_close()
            cleanup()
        finally:
            finish('grace_expired')

    def sign(message):
        return hmac.digest(bytes.fromhex(key), message, 'sha256').hex().encode()

    def handle(client):
        client.settimeout(1)
        nonce = secrets.token_hex(32).encode()
        client.sendall(nonce + b'\n')
        with client.makefile('rb') as stream:
            line = stream.readline(160)
        if not line.endswith(b'\n'):
            return
        command, client_nonce, proof = line[:-1].split(b' ')
        if not re.fullmatch(b'[a-f0-9]{32}', client_nonce):
            return
        nonce += b' ' + client_nonce + b' ' + str(port).encode()
        if command not in (b'status', b'stop') or not hmac.compare_digest(
                proof, sign(nonce + b' ' + command)):
            return
        if lifetime is not None and not lifetime.contact(stopping=command == b'stop'):
            return
        state = b'stopping' if command == b'stop' else (
            b'ready' if ready.is_set() else b'loading')
        reply = state + b' ' + sign(nonce + b' ' + state) + b'\n'
        if command == b'stop':
            # Close the listener before acknowledging Stop so immediate
            # restarts can bind. No external process is signalled by PID.
            reason = 'stop_requested'
            try:
                server.server_close()
                cleanup()
                client.sendall(reply)
                reason = 'stop_reply_sent'
            finally:
                finish(reason)
        client.sendall(reply)

    def run():
        while True:
            try:
                client, _ = control.accept()
            except OSError:
                return
            with client:
                try:
                    handle(client)
                except (OSError, ValueError):
                    pass

    Thread(target=run, daemon=True).start()
    # Atomic, owner-only publication after binding. A stale receipt alone
    # never grants ownership and a losing launch cannot replace this file.
    with tempfile.NamedTemporaryFile(dir=root, mode='w', delete=False) as receipt:
        json.dump({'session': session, 'key': key}, receipt)
    os.replace(receipt.name, root / 'service.json')
    if lifetime is not None:
        Thread(target=lifetime.watch, args=(expire,), daemon=True).start()
    return ready


def main(*, private_cli=False):
    parser = argparse.ArgumentParser()
    parser.add_argument('--model', type=Path)
    parser.add_argument('--inspect-cpu-checkpoint', action='store_true', help='Report experimental CPU checkpoint structure and disk bytes without loading or starting a runtime')
    parser.add_argument('--capabilities', action='store_true', help='Report dependencies without loading weights or probing devices')
    parser.add_argument('--probe-devices', action='store_true', help='With --capabilities, query device APIs without loading weights')
    parser.add_argument('--port', type=int, default=8765)
    parser.add_argument('--model-id', help='Exact server model ID. Defaults to the resolved checkpoint folder name.')
    parser.add_argument('--backend', choices=['auto', 'mlx', 'torch', 'cpu'], default='auto')
    parser.add_argument('--experimental-cpu', action='store_true', help='Opt in to unverified CPU implementation for controlled testing; not a supported backend')
    parser.add_argument('--cpu-threads', type=int, default=None, help='Experimental CPU intra-op thread limit, 1..32 (default 2)')
    parser.add_argument('--cpu-max-weight-bytes', type=int, help='Optional experimental CPU checkpoint disk-byte ceiling; not a RAM limit')
    parser.add_argument('--cpu-load-timeout-seconds', type=float, help='Experimental CPU load deadline, >0 and <=3600 seconds (default 180); expiration ends this runtime process')
    parser.add_argument('--parent-pid', type=int)
    args = parser.parse_args()
    if args.backend == 'cpu' and not args.experimental_cpu:
        parser.error('--backend cpu requires --experimental-cpu; real-host inference remains unverified')
    if args.experimental_cpu and args.backend != 'cpu':
        parser.error('--experimental-cpu requires --backend cpu; no automatic fallback')
    if args.cpu_threads is not None and (args.backend != 'cpu' or not 1 <= args.cpu_threads <= 32):
        parser.error('--cpu-threads requires --backend cpu and a value between 1 and 32')
    if args.cpu_max_weight_bytes is not None and (args.backend != 'cpu' or args.cpu_max_weight_bytes <= 0):
        parser.error('--cpu-max-weight-bytes requires --backend cpu and a positive integer')
    if args.cpu_load_timeout_seconds is not None and (args.backend != 'cpu' or not math.isfinite(args.cpu_load_timeout_seconds) or not 0 < args.cpu_load_timeout_seconds <= 3600):
        parser.error('--cpu-load-timeout-seconds requires --backend cpu and a finite value >0 and <=3600')
    if args.cpu_load_timeout_seconds is not None and args.capabilities:
        parser.error('--cpu-load-timeout-seconds cannot combine with capabilities')
    if args.inspect_cpu_checkpoint:
        if args.backend != 'cpu' or args.model is None:
            parser.error('--inspect-cpu-checkpoint requires --backend cpu --experimental-cpu --model')
        if args.capabilities or args.probe_devices or args.parent_pid is not None or args.cpu_threads is not None or args.cpu_load_timeout_seconds is not None:
            parser.error('--inspect-cpu-checkpoint cannot combine with capabilities, device probes, parent monitoring, thread configuration or load deadlines')
        try:
            report = inspect_cpu_checkpoint(args.model, args.cpu_max_weight_bytes)
        except (ValueError, RuntimeError):
            parser.error('CPU checkpoint inspection failed: require an accessible compatible unquantized Qwen3.5 checkpoint with contained bounded metadata and nonempty safetensors within the configured byte ceiling; no model was loaded')
        print(json.dumps(report, sort_keys=True))
        return
    if args.capabilities:
        print(json.dumps(discover_capabilities(probe_devices=args.probe_devices, experimental_cpu=args.experimental_cpu), sort_keys=True))
        return
    if args.probe_devices:
        parser.error('--probe-devices requires --capabilities')
    if args.model is None:
        parser.error('--model is required unless --capabilities is used')
    try:
        folder = args.model.resolve(strict=True)
    except (OSError, RuntimeError):
        if args.backend == 'cpu':
            raise CPUCheckpointError('CPU checkpoint folder is unavailable; no model was loaded') from None
        # Keep filesystem exceptions for direct callers, never print paths in the CLI.
        if private_cli:
            raise CheckpointError('Checkpoint folder is unavailable. Check its location and permissions.') from None
        raise
    model_id = args.model_id if args.model_id is not None else folder.name
    if not _is_valid_model_id(model_id):
        if args.backend == 'cpu':
            raise CPUCheckpointError('Invalid CPU model ID. No model was loaded.')
        parser.error('Invalid model ID. No model was loaded.')
    if args.backend == 'cpu':
        config = validate_cpu_checkpoint(folder, max_weight_bytes=args.cpu_max_weight_bytes)
        try:
            validate_model_config('cpu', config)
        except ValueError as error:
            raise CPUCheckpointError(str(error)) from None
    else:
        config, _, _, metadata_stats = _checkpoint_details(folder)
        if config.get('architectures') != ['Qwen3_5ForConditionalGeneration']:
            raise CheckpointError('Invalid checkpoint. Unsupported model architecture.')
    kind = select_backend(args.backend, config, experimental_cpu=args.experimental_cpu)
    if kind == 'mlx':
        _validate_mlx_weights(folder, metadata_stats)
    if args.parent_pid:
        def watch_parent():
            while True:
                try:
                    os.kill(args.parent_pid, 0)
                except ProcessLookupError:
                    os._exit(0)
                time.sleep(2)
        Thread(target=watch_parent, daemon=True).start()
    key = os.environ.pop('ASG_MANAGED_RUNTIME_KEY', None)
    server = None
    if key is not None:
        if args.parent_pid or kind == 'cpu':
            raise ValueError('Invalid managed runtime mode')
        # Reserve the endpoint before allocating any model memory. The
        # accept loop starts only when the real handler has been installed.
        server = ThreadingHTTPServer(('127.0.0.1', args.port), None)
        ready = _managed_control(server, key, args.port,
                                 expire_when_disconnected=kind == 'mlx')
    executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix='qwen-inference')
    print(f'Loading {model_id} using {kind}. Local weights only.', flush=True)
    deadline = cpu_load_deadline(args.cpu_load_timeout_seconds if args.cpu_load_timeout_seconds is not None else 180) if kind == 'cpu' else nullcontext()
    try:
        with deadline:
            backend = executor.submit(load_backend, folder, kind, model_config=config, experimental_cpu=args.experimental_cpu, cpu_threads=args.cpu_threads if args.cpu_threads is not None else 2).result()
    except BaseException as error:
        executor.shutdown(wait=False, cancel_futures=True)
        if kind != 'cpu' or not isinstance(error, Exception):
            raise
        # Optional loaders may include private paths or metadata in exceptions.
        # Do not copy their text or traceback across the CLI boundary.
        if isinstance(error, MemoryError):
            message = 'CPU loading ran out of memory; choose smaller compatible weights or free memory'
        elif isinstance(error, ImportError):
            message = 'CPU loader dependency failed; inspect the configured Python environment'
        else:
            message = 'CPU loading failed; check compatible local weights, tokenizer and installed loader APIs'
        raise CPUStartupError(message + '; no runtime was started and no fallback was attempted') from None
    handler = create_handler(backend, executor, model_id, folder)
    if server is None:
        server = ThreadingHTTPServer(('127.0.0.1', args.port), handler)
    else:
        server.RequestHandlerClass = handler
        ready.set()
    server.daemon_threads = True
    print(f'Ready at http://127.0.0.1:{args.port}/v1 ({kind}, streaming)', flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        executor.shutdown(wait=False, cancel_futures=True)


if __name__ == '__main__':
    try:
        main(private_cli=True)
    except CPUCheckpointError as error:
        # Only allowlisted checkpoint messages cross this CLI boundary. Preserve
        # legacy failures and direct API ValueError behavior; omit tracebacks.
        sys.stderr.write(f'CPU checkpoint preflight failed: {error}\n')
        sys.exit(2)
    except CheckpointError as error:
        sys.stderr.write(f'{error}\n')
        sys.exit(2)
    except CPUStartupError as error:
        sys.stderr.write(f'CPU startup failed: {error}\n')
        sys.exit(2)
