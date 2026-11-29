import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'chatgpt_connection.dart';
import 'chatgpt_oauth.dart';

class ChatGptResponses {
  ChatGptResponses(this.connection, {required this.isForeground})
    : _revision = connection.revision;

  static const _origin = 'https://api.openai.com';
  static const _timeout = Duration(seconds: 30);
  static const _responseLimit = 512 * 1024;
  static final _slug = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,99}$');

  final ChatGptConnection connection;
  final bool Function() isForeground;
  final int _revision;
  Completer<void>? _active;
  bool _cancelled = false;

  void cancelPending() {
    _cancelled = true;
    final active = _active;
    if (active != null && !active.isCompleted) active.complete();
  }

  void _check() {
    if (_cancelled ||
        !connection.consent ||
        !isForeground() ||
        connection.revision != _revision) {
      throw ChatGptFailure.cancelled;
    }
  }

  Future<String> generate(String prompt) async {
    final abort = _active = Completer<void>();
    final client = http.Client();
    void stopIfChanged() {
      if ((!connection.consent || connection.revision != _revision) &&
          !abort.isCompleted) {
        abort.complete();
      }
    }

    connection.addListener(stopIfChanged);
    try {
      return await _generate(client, prompt, abort.future).timeout(_timeout);
    } on ChatGptFailure {
      rethrow;
    } on http.RequestAbortedException {
      throw ChatGptFailure.cancelled;
    } on FormatException {
      throw ChatGptFailure.response;
    } catch (_) {
      throw ChatGptFailure.network;
    } finally {
      connection.removeListener(stopIfChanged);
      if (!abort.isCompleted) abort.complete();
      client.close();
      if (identical(_active, abort)) _active = null;
    }
  }

  Future<String> _generate(
    http.Client client,
    String prompt,
    Future<void> abort,
  ) async {
    _check();
    final token = await connection.accessToken(_revision);
    final model = await _model(client, token, abort);
    final response = await _request(client, '/v1/responses', token, abort, {
      'model': model,
      'input': [
        {
          'role': 'user',
          'content': [
            {'type': 'input_text', 'text': prompt},
          ],
        },
      ],
      'store': false,
      'stream': true,
    });
    if (response.headers['content-type']?.split(';').first.trim() !=
        'text/event-stream') {
      throw ChatGptFailure.response;
    }

    final output = StringBuffer();
    final data = <String>[];
    var received = 0;
    await for (final line
        in response.stream
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      _check();
      received += line.length + 1;
      if (received > _responseLimit) throw ChatGptFailure.response;
      if (line.startsWith('data:')) {
        data.add(line.substring(5).trimLeft());
      } else if (line.isEmpty && data.isNotEmpty) {
        final event = jsonDecode(data.join('\n'));
        data.clear();
        if (event is! Map<String, dynamic>) throw ChatGptFailure.response;
        switch (event['type']) {
          case 'response.output_text.delta':
            if (event['delta'] case final String text) output.write(text);
          case 'response.completed':
            _check();
            if (output.isEmpty) throw ChatGptFailure.response;
            return output.toString();
          case 'response.failed':
          case 'response.incomplete':
          case 'error':
            final details = event['response'];
            final error = details is Map ? details['error'] : event;
            final code = error is Map ? error['code'] : null;
            if (code == 'subscription_sharing_usage_limit_exceeded') {
              throw ChatGptFailure.quota;
            }
            throw ChatGptFailure.response;
        }
      }
    }
    throw ChatGptFailure.response;
  }

  Future<String> _model(
    http.Client client,
    String token,
    Future<void> abort,
  ) async {
    final response = await _request(client, '/v1/models', token, abort);
    final body = await http.Response.fromStream(response);
    if (body.bodyBytes.length > _responseLimit) throw ChatGptFailure.response;
    final decoded = jsonDecode(utf8.decode(body.bodyBytes));
    final models = decoded is Map ? decoded['models'] : null;
    if (models is List) {
      for (final model in models.whereType<Map>()) {
        final slug = model['slug'];
        if (model['visibility'] == 'list' &&
            slug is String &&
            _slug.hasMatch(slug)) {
          return slug;
        }
      }
    }
    throw ChatGptFailure.noPlan;
  }

  Future<http.StreamedResponse> _request(
    http.Client client,
    String path,
    String token,
    Future<void> abort, [
    Map<String, Object?>? body,
  ]) async {
    final request =
        http.AbortableRequest(
            body == null ? 'GET' : 'POST',
            Uri.parse('$_origin$path'),
            abortTrigger: abort,
          )
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.headers['Accept'] = 'text/event-stream';
      request.body = jsonEncode(body);
    }
    _check();
    final response = await client.send(request);
    _check();
    switch (response.statusCode) {
      case 200:
        return response;
      case 401:
        await connection.requireReauthorization(_revision);
        throw ChatGptFailure.reauthorize;
      case 403:
        throw ChatGptFailure.noPlan;
      case 429:
        throw ChatGptFailure.quota;
      case >= 500:
        throw ChatGptFailure.network;
      default:
        throw ChatGptFailure.response;
    }
  }
}
