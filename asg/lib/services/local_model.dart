// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/local_model_config.dart';
import '../models/generation_event.dart';
import '../models/model_runtime_metrics.dart';
import '../models/structured_proposal_json.dart';
import 'model_provider.dart';

// Only locally authored guidance may cross the transport error boundary.
class _SafeModelFailure extends StateError {
  _SafeModelFailure(super.message);
}

final class ChatBridgeUpdateRequired extends _SafeModelFailure {
  ChatBridgeUpdateRequired() : super(guidance);
  static const guidance =
      'Restart the managed model from Runtime setup in this version of ASG to enable full-context chat. Your message is saved.';
}

/// A local readiness check blocked the request before any prompt was sent.
final class ModelNotReadyFailure extends _SafeModelFailure {
  ModelNotReadyFailure._()
    : super('Local runtime is not ready. Check runtime setup and retry.');
}

/// HTTP 429 can indicate a busy worker or a request rate limit.
final class ModelBusyFailure extends _SafeModelFailure {
  ModelBusyFailure._() : super(guidance);

  static const guidance =
      'The local model is busy or limiting requests. Wait a moment and retry.';
}

/// The SSE connection closed without its final completion event.
final class ModelStreamInterruptedFailure extends _SafeModelFailure {
  ModelStreamInterruptedFailure._()
    : super(
        'The model stream ended before completion. Your application was not changed.',
      );
}

/// The server ended a reply because its output budget was exhausted.
final class ModelOutputLimitFailure extends _SafeModelFailure {
  ModelOutputLimitFailure()
    : super('Model output was truncated. Try a smaller instruction.');
}

/// The bridge rejected the request because its token budget did not fit.
final class ModelRequestLimitFailure extends _SafeModelFailure {
  ModelRequestLimitFailure({this.inputCeiling = false})
    : super('The request exceeds a model token limit.');

  final bool inputCeiling;
}

/// Pair the readiness poll with the same controller's synchronous dispatch check.
typedef ModelAdmission = ({
  Future<bool> Function(LocalModelConfig) permits,
  bool Function(LocalModelConfig) canDispatch,
});

/// Revalidate a saved request and return a synchronous guard for the send.
typedef ModelDispatchVerifier = Future<void Function()> Function();

/// Token streaming with bounded startup and inactivity. Checkpoint chat can
/// keep generating while text advances. Other requests have a fixed deadline.
class LocalModelProvider
    implements
        StreamingModelProvider,
        ModelMetricsProvider,
        ModelResponseIdentityProvider {
  /// Installed only by the macOS application bootstrap.
  static ModelAdmission? admission;

  LocalModelProvider(
    this.config, {
    http.Client? client,
    this.maxTokens = 256,
    this.checkpointChat = false,
    this.idleTimeout = const Duration(seconds: 30),
    this.totalTimeout = const Duration(minutes: 3),
  }) : _client = client ?? http.Client();

  /// Bounds all response bytes before UTF-8, JSON and SSE line buffering.
  /// This is a transport safety ceiling, not a model token/context budget.
  static const maxResponseBytes = 1024 * 1024;

  final LocalModelConfig config;
  final int maxTokens;
  final bool checkpointChat;

  factory LocalModelProvider.chat(
    LocalModelConfig config, {
    http.Client? client,
  }) => LocalModelProvider(
    config,
    client: client,
    maxTokens: config.chatOutputTokens,
    checkpointChat: config.checkpointChat,
  );
  final Duration idleTimeout, totalTimeout;
  final http.Client _client;
  Completer<void>? _requestAbort;
  final _activeOutputs = <void Function()>{};
  bool _cancelled = false;
  bool _clientClosed = false;
  ModelRuntimeMetrics? _completedMetrics;
  @override
  ModelRuntimeMetrics? get completedMetrics => _completedMetrics;
  String? _pendingResponseModel;
  String? _completedResponseModel;
  @override
  String? get completedResponseModel => _completedResponseModel;
  ModelRuntimeMetrics? _pendingMetrics;
  bool _transportSucceeded = false;
  @override
  Stream<String> generate(
    String prompt, {
    ModelDispatchVerifier? verifyDispatch,
  }) async* {
    await for (final event in generateEvents(
      prompt,
      verifyDispatch: verifyDispatch,
    )) {
      if (event.text.isNotEmpty) yield event.text;
    }
  }

  @override
  Stream<GenerationEvent> generateEvents(
    String prompt, {
    ModelDispatchVerifier? verifyDispatch,
  }) {
    late final StreamController<GenerationEvent> output;
    Timer? deadline;
    var finished = false;

    void finish() {
      if (finished) return;
      finished = true;
      deadline?.cancel();
      _activeOutputs.remove(finish);
      unawaited(output.close());
    }

    void armDeadline() {
      deadline?.cancel();
      deadline = Timer(totalTimeout, () {
        if (finished) return;
        _cancelled = true;
        output.addError(
          TimeoutException(
            checkpointChat
                ? 'Local model timed out waiting for chat text.'
                : 'Local model exceeded the total generation limit.',
          ),
        );
        finish();
        _closeClient();
      });
    }

    void stopListening() {
      if (finished) return;
      _cancelled = true;
      finish();
      _closeClient();
      // Keep the upstream error handler until pending reads unwind after client
      // closure. Cancelling its async generator during an awaited read can leave
      // late transport errors unhandled. Caller completion does not wait for it.
    }

    output = StreamController<GenerationEvent>(
      onListen: () {
        if (_cancelled) {
          output.addError(_SafeModelFailure('Provider has been cancelled.'));
          finish();
          return;
        }
        _completedResponseModel = null;
        _pendingResponseModel = null;
        _completedMetrics = null;
        _pendingMetrics = null;
        _transportSucceeded = false;
        _activeOutputs.add(finish);
        armDeadline();
        _generateEvents(prompt, verifyDispatch).listen(
          (event) {
            if (finished || _cancelled) return;
            // Match the bridge. Pings and phase updates can outlast inference.
            if (checkpointChat && event.text.isNotEmpty) armDeadline();
            output.add(event);
          },
          onError: (Object error, StackTrace stack) {
            // Request abortion can finish before an outer async generator's
            // cancellation reaches this stream. Discard that late transport error.
            if (finished || _cancelled) return;
            _pendingResponseModel = null;
            _pendingMetrics = null;
            _transportSucceeded = false;
            if (error is TimeoutException) _closeClient();
            // Raw errors can include echoed prompts, response bodies or URLs.
            final safe = error is _SafeModelFailure
                ? error
                : error is TimeoutException
                ? TimeoutException(
                    'Local model timed out. Check the runtime and retry.',
                  )
                : StateError(
                    'Local model request failed. Check the local server, model ID and streaming API, then retry.',
                  );
            output.addError(safe);
          },
          onDone: () {
            if (finished) return;
            if (!_cancelled && _transportSucceeded) {
              _completedResponseModel = _pendingResponseModel;
              _completedMetrics = _pendingMetrics;
            }
            finish();
          },
        );
      },
      onCancel: stopListening,
    );
    return output.stream;
  }

  Never _refuseDispatch() {
    _closeClient();
    throw ModelNotReadyFailure._();
  }

  Stream<GenerationEvent> _generateEvents(
    String prompt,
    ModelDispatchVerifier? verifyDispatch,
  ) async* {
    if (_cancelled) throw _SafeModelFailure('Provider has been cancelled.');
    final guard = admission;
    if (guard != null) {
      final allowed = await guard.permits(config);
      if (_cancelled) return;
      if (!allowed) _refuseDispatch();
    }
    final abort = _requestAbort = Completer<void>();
    yield const GenerationEvent.phase(GenerationPhase.thinking);
    // The public stream forwards events asynchronously. On web the generator
    // can resume before the queued Thinking callback has had a chance to Stop.
    await Future<void>.microtask(() {});
    if (_cancelled) return;
    final request =
        http.AbortableRequest(
            'POST',
            config.endpoint.resolve('chat/completions'),
            abortTrigger: abort.future,
          )
          // A redirect must not change the selected connection or send prompts
          // to another destination. BrowserClient also uses fetch redirect:error.
          ..followRedirects = false
          ..headers['Content-Type'] = 'application/json'
          ..body = jsonEncode({
            'model': config.model,
            'messages': [
              {'role': 'user', 'content': prompt},
            ],
            'stream': true,
            if (!checkpointChat) 'max_tokens': maxTokens,
            'temperature': 0.2,
          });
    if (checkpointChat) {
      if (!config.checkpointChat) _refuseDispatch();
      request.headers['X-ASG-Chat-Context'] = 'checkpoint';
    }
    if (verifyDispatch != null) {
      final check = await verifyDispatch();
      if (_cancelled) return;
      check();
    }
    // The thinking listener may have changed the connection or stopped the
    // runtime. Keep this final check synchronous through the call to send.
    if (guard != null && !guard.canDispatch(config)) _refuseDispatch();
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 15));
    if (_cancelled) return;
    if (checkpointChat &&
        response.statusCode == 200 &&
        (response.headers['x-asg-chat-context'] != 'checkpoint' ||
            response.headers['content-type']
                    ?.split(';')
                    .first
                    .trim()
                    .toLowerCase() !=
                'text/event-stream')) {
      _closeClient();
      throw ChatBridgeUpdateRequired();
    }
    if (((!checkpointChat && response.statusCode == 200) ||
            response.statusCode == 400) &&
        (response.contentLength ?? 0) > maxResponseBytes) {
      _responseTooLarge();
    }
    if (response.statusCode != 200) {
      if (response.statusCode >= 300 && response.statusCode < 400) {
        // Do not await an untrusted redirect body before refusing it.
        _closeClient();
        throw _SafeModelFailure(
          'Local model redirects are refused. Check the selected local endpoint and retry.',
        );
      }
      if (response.statusCode == 400) {
        final body = await utf8.decoder
            .bind(_boundedResponse(response.stream).timeout(idleTimeout))
            .join();
        try {
          final data = jsonDecode(body);
          if (data is Map<String, dynamic>) _checkRequestLimit(data);
        } on FormatException {
          // Older endpoints may return a plain-text HTTP error.
        }
      } else {
        // Refusal headers are conclusive. Waiting for an irrelevant error body
        // can stall busy/failure reporting until the total generation deadline.
        _closeClient();
      }
      if (response.statusCode == 429) throw ModelBusyFailure._();
      throw _SafeModelFailure(
        'Local model request failed (HTTP ${response.statusCode}). Check the model ID and streaming runtime.',
      );
    }
    final bodyStream = checkpointChat
        ? _boundedEvents(response.stream)
        : _boundedResponse(response.stream);
    final mediaType = (response.headers['content-type'] ?? '')
        .split(';')
        .first
        .trim()
        .toLowerCase();
    if (mediaType != 'text/event-stream') {
      // Compatibility with older non-streaming providers, without fake tokenization.
      late final String body;
      try {
        body = await utf8.decoder.bind(bodyStream.timeout(idleTimeout)).join();
      } on TimeoutException {
        // Body inactivity must abort the owned request after headers too.
        _closeClient();
        rethrow;
      }
      if (_cancelled) return;
      final data = _decodeResponse(body);
      final choice = _singleChoice(data['choices']);
      _validateFinishReason(choice['finish_reason']);
      final content = (choice['message'] as Map)['content'] as String?;
      if (content == null || content.trim().isEmpty) {
        throw _SafeModelFailure('Local model returned no text.');
      }
      _pendingMetrics = choice['finish_reason'] == 'stop'
          ? ModelRuntimeMetrics.parse(
              data['metrics'],
              outputLimit: checkpointChat ? 0x7fffffff : maxTokens,
            )
          : null;
      yield GenerationEvent.text(content);
      _transportSucceeded = true;
      return;
    }
    var eventName = 'message';
    final dataLines = <String>[];
    var receivedText = false;
    await for (final line
        in bodyStream
            .timeout(idleTimeout)
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      if (_cancelled) return;
      if (line.startsWith('event:')) {
        eventName = line.substring(6).trim();
        continue;
      }
      if (line.startsWith('data:')) {
        dataLines.add(line.substring(5).trimLeft());
        continue;
      }
      if (line.isNotEmpty) continue;
      final name = eventName;
      eventName = 'message';
      if (dataLines.isEmpty) {
        if (name == 'error') _rejectServerError();
        continue;
      }
      final payload = dataLines.join('\n');
      dataLines.clear();
      if (payload == '[DONE]') {
        if (name == 'error') _rejectServerError();
        if (!receivedText) {
          throw _SafeModelFailure('Local model returned no text.');
        }
        _transportSucceeded = true;
        return;
      }
      final data = _decodeResponse(payload, errorEvent: name == 'error');
      final choices = data['choices'];
      // Usage-only events may omit choices or send an empty array.
      final choice =
          !data.containsKey('choices') || (choices is List && choices.isEmpty)
          ? null
          : _singleChoice(choices);
      if (name == 'ping') continue;
      if (name == 'status') {
        if (data['phase'] == 'thinking') {
          yield const GenerationEvent.phase(GenerationPhase.thinking);
        }
        if (data['phase'] == 'writing') {
          yield const GenerationEvent.phase(GenerationPhase.writing);
        }
        continue;
      }
      if (choice == null) continue;
      _validateFinishReason(choice['finish_reason']);
      final content = (choice['delta'] as Map?)?['content'];
      // Only the terminal successful choice can provide telemetry. It remains
      // private until DONE; errors, truncation and EOF never publish it.
      if (choice['finish_reason'] == 'stop') {
        _pendingMetrics = ModelRuntimeMetrics.parse(
          data['metrics'],
          outputLimit: checkpointChat ? 0x7fffffff : maxTokens,
        );
      } else if (content is String && content.isNotEmpty) {
        _pendingMetrics = null;
      }
      if (content is String && content.isNotEmpty) {
        receivedText = true;
        yield GenerationEvent.text(content);
      }
    }
    if (!_cancelled) {
      throw ModelStreamInterruptedFailure._();
    }
  }

  // We request a single answer. Never splice deltas from other choices
  // into that answer, even when each event contains just one delta.
  static Map<String, dynamic> _singleChoice(Object? choices) {
    if (choices is List && choices.length == 1) {
      final choice = choices.single;
      if (choice is Map<String, dynamic>) {
        final index = choice['index'];
        if (!choice.containsKey('index') || (index is int && index == 0)) {
          return choice;
        }
      }
    }
    throw _SafeModelFailure(
      'Expected one local model reply. Check the local server and retry.',
    );
  }

  static void _checkRequestLimit(Map<String, dynamic> data) {
    if (data['code'] == 'request_token_limit') {
      throw ModelRequestLimitFailure(
        inputCeiling: data['reason'] == 'input_ceiling',
      );
    }
  }

  static Never _rejectServerError() {
    throw _SafeModelFailure(
      'Local generation failed. Check the runtime and retry.',
    );
  }

  // Older servers omit this field and intermediate deltas may send null.
  // A subsequent [DONE] cannot turn an explicit refusal into a completion.
  static void _validateFinishReason(Object? reason) {
    if (reason == null || reason == 'stop') return;
    if (reason == 'length') throw ModelOutputLimitFailure();
    throw _SafeModelFailure(
      'The local model did not complete its reply. Check the server and retry.',
    );
  }

  Map<String, dynamic> _decodeResponse(String raw, {bool errorEvent = false}) {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    // The scanner requires validated JSON and decodes escaped member names.
    // Refuse ambiguity before accepting response identity, text or metrics.
    rejectDuplicateJsonMembers(raw);
    // A null error field is compatible with success. Explicit refusals still
    // take precedence over plausible choices in both JSON and SSE replies.
    _checkRequestLimit(data);
    if (errorEvent || data['error'] != null) _rejectServerError();
    _validateResponseModel(data);
    return data;
  }

  // Bound a single SSE event, not the cumulative size of a healthy stream.
  Stream<List<int>> _boundedEvents(Stream<List<int>> source) async* {
    var bytes = 0;
    var emptyLine = true;
    await for (final chunk in source) {
      for (final byte in chunk) {
        if (++bytes > maxResponseBytes) _responseTooLarge();
        if (byte == 10) {
          if (emptyLine) bytes = 0;
          emptyLine = true;
        } else if (byte != 13) {
          emptyLine = false;
        }
      }
      yield chunk;
    }
  }

  Stream<List<int>> _boundedResponse(Stream<List<int>> source) {
    var bytes = 0;
    return source.transform(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleData: (chunk, sink) {
          if (chunk.isEmpty) return;
          if (chunk.length > maxResponseBytes - bytes) {
            try {
              _responseTooLarge();
            } catch (error, stack) {
              sink.addError(error, stack);
              sink.close();
            }
            return;
          }
          bytes += chunk.length;
          sink.add(chunk);
        },
      ),
    );
  }

  void _closeClient() {
    // BrowserClient.close only tracks sends until headers arrive. The request's
    // abort trigger retains ownership through response streaming as well.
    final abort = _requestAbort;
    if (abort != null && !abort.isCompleted) abort.complete();
    // In some clients an error immediately cancels the subscription too.
    if (_clientClosed) return;
    _clientClosed = true;
    try {
      _client.close();
    } catch (_) {
      // Cleanup must not suppress a deadline, cancellation or private refusal.
      // The owned request abort was already delivered; physical cleanup is unknown.
    }
  }

  Never _responseTooLarge() {
    _closeClient();
    throw _SafeModelFailure(
      'Local model response exceeded the 1 MiB transport limit. '
      'Try a smaller output budget or check the local server; no completion was accepted.',
    );
  }

  // A reported identity is a server assertion, not proof of loaded weights.
  // Older compatible servers omit it; omission must not manufacture evidence.
  void _validateResponseModel(Map<String, dynamic> data) {
    if (data.containsKey('model') &&
        (data['model'] is! String ||
            (data['model'] as String).isEmpty ||
            data['model'] != config.model)) {
      throw _SafeModelFailure(
        'Local server reported a different or invalid model ID. Check the selected model and local runtime, then retry.',
      );
    }
    if (data.containsKey('model')) {
      _pendingResponseModel = data['model'] as String;
    }
  }

  @override
  Future<void> cancel() async {
    _cancelled = true;
    _completedResponseModel = null;
    _pendingResponseModel = null;
    _completedMetrics = null;
    _pendingMetrics = null;
    // Admission and network reads can outlive the abort. Settle callers now
    // and keep listening upstream to absorb any late transport failures.
    for (final finish in _activeOutputs.toList()) {
      finish();
    }
    _closeClient();
  }
}
