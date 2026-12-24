// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

/// A network failure that the UI can turn into actionable text.
class NetworkException implements Exception {
  NetworkException(this.message, {this.offline = false, this.statusCode});

  final String message;
  final bool offline;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Small HTTP wrapper with timeout, bounded retry with jitter and offline
/// detection. Every network call in the companion goes through this.
class ResilientHttpClient {
  ResilientHttpClient(
    this._client, {
    this.timeout = const Duration(seconds: 20),
    this.maxAttempts = 3,
    Random? random,
    Future<void> Function(Duration)? delay,
  }) : _random = random ?? Random(),
       _delay = delay ?? Future<void>.delayed;

  final http.Client _client;
  final Duration timeout;
  final int maxAttempts;
  final Random _random;
  final Future<void> Function(Duration) _delay;

  Future<http.Response> get(
    Uri uri, {
    Map<String, String> headers = const {},
    int? attempts,
    bool allowNotFound = false,
  }) async {
    final limit = attempts ?? maxAttempts;
    Object? lastError;
    for (var attempt = 0; attempt < limit; attempt++) {
      try {
        final response = await _client
            .get(uri, headers: headers)
            .timeout(timeout);
        if (allowNotFound && response.statusCode == 404) return response;
        if (response.statusCode == 429 || response.statusCode >= 500) {
          lastError = NetworkException(
            'Server returned ${response.statusCode}',
            statusCode: response.statusCode,
          );
        } else if (response.statusCode >= 400) {
          throw NetworkException(
            'Request failed with ${response.statusCode}',
            statusCode: response.statusCode,
          );
        } else {
          return response;
        }
      } on TimeoutException {
        lastError = NetworkException('Request timed out after ${timeout.inSeconds}s');
      } on SocketException catch (error) {
        final offline =
            error.osError?.message.toLowerCase().contains('network') ?? false;
        lastError = NetworkException(
          offline
              ? 'No network connection'
              : 'Network error: ${error.message}',
          offline: offline,
        );
      } on http.ClientException catch (error) {
        lastError = NetworkException('Network error: ${error.message}');
      }
      if (attempt + 1 < limit) {
        final backoff = 400 * (1 << attempt) + _random.nextInt(250);
        await _delay(Duration(milliseconds: backoff));
      }
    }
    throw lastError is NetworkException
        ? lastError
        : NetworkException('$lastError');
  }

  Future<Map<String, dynamic>> getJson(
    Uri uri, {
    Map<String, String> headers = const {},
    int? attempts,
  }) async {
    final response = await get(uri, headers: headers, attempts: attempts);
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) return decoded;
      throw NetworkException('Expected a JSON object from $uri');
    } on FormatException {
      throw NetworkException('Invalid JSON from $uri');
    }
  }

  Future<List<int>?> getBytes(
    Uri uri, {
    Map<String, String> headers = const {},
    int? attempts,
    bool allowNotFound = true,
  }) async {
    final response = await get(
      uri,
      headers: headers,
      attempts: attempts,
      allowNotFound: allowNotFound,
    );
    if (response.statusCode == 404) return null;
    return response.bodyBytes;
  }

  void close() => _client.close();
}
