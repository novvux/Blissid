// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';

import '../util/http_client.dart';
import 'lrclib_result.dart';

/// LRCLIB client. No API key is required; a descriptive User-Agent is polite.
class LrclibClient {
  LrclibClient(this.http, {this.userAgent = 'BlissidCompanion/1.0'});

  static const _base = 'https://lrclib.net/api';

  final ResilientHttpClient http;
  final String userAgent;

  Map<String, String> get _headers => {'User-Agent': userAgent};

  Future<LrclibResult?> get({
    required String artist,
    required String track,
    String? album,
    int? durationSec,
  }) async {
    final uri = Uri.parse('$_base/get').replace(
      queryParameters: {
        'artist_name': artist,
        'track_name': track,
        if (album != null && album.isNotEmpty) 'album_name': album,
        if (durationSec != null && durationSec > 0) 'duration': '$durationSec',
      },
    );
    try {
      final json = await http.getJson(uri, headers: _headers, attempts: 2);
      return LrclibResult.fromJson(json);
    } on NetworkException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }

  Future<List<LrclibResult>> search({
    required String artist,
    required String track,
    String? album,
  }) async {
    final uri = Uri.parse('$_base/search').replace(
      queryParameters: {
        'track_name': track,
        'artist_name': artist,
        if (album != null && album.isNotEmpty) 'album_name': album,
      },
    );
    final response = await http.get(uri, headers: _headers, attempts: 2);
    if (response.body.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (item is Map<String, dynamic>) ?LrclibResult.fromJson(item),
      ];
    } on FormatException {
      return const [];
    }
  }
}
