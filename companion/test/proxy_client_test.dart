// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:async/async.dart';
import 'package:blissid_companion/core/util/proxy_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses proxy URLs', () {
    final http = ProxyConfiguration.parse('http://127.0.0.1:8080')!;
    expect(http.isSocks, isFalse);
    expect(http.host, '127.0.0.1');
    expect(http.port, 8080);
    final socks = ProxyConfiguration.parse(
      'socks5://user:secret@10.0.0.2:1080',
    )!;
    expect(socks.isSocks, isTrue);
    expect(socks.username, 'user');
    expect(socks.password, 'secret');
    expect(socks.port, 1080);
    expect(ProxyConfiguration.parse('socks5://127.0.0.1'), isNotNull);
    expect(ProxyConfiguration.parse('   '), isNull);
  });

  test('an HTTP request tunnels through a SOCKS5 proxy', () async {
    final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    httpServer.listen((request) {
      request.response
        ..write('hello through socks')
        ..close();
    });

    final socks = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final seen = Completer<(String, int)>();
    socks.listen((client) async {
      final queue = StreamQueue<List<int>>(client);
      final buffered = <int>[];
      Future<List<int>> read(int count) async {
        while (buffered.length < count) {
          buffered.addAll((await queue.take(1)).single);
        }
        final out = buffered.sublist(0, count);
        buffered.removeRange(0, count);
        return out;
      }

      final greeting = await read(2);
      expect(greeting[0], 5);
      await read(greeting[1]);
      client.add([5, 0]);
      await client.flush();
      final request = await read(4);
      expect(request[0], 5);
      expect(request[1], 1);
      final String host;
      if (request[3] == 1) {
        host = (await read(4)).join('.');
      } else {
        final length = (await read(1))[0];
        host = utf8.decode(await read(length));
      }
      final portBytes = await read(2);
      final port = (portBytes[0] << 8) | portBytes[1];
      if (!seen.isCompleted) seen.complete((host, port));
      client.add([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
      await client.flush();
      final target = await Socket.connect(host, port);
      if (buffered.isNotEmpty) target.add(buffered);
      queue.rest.listen(target.add, onDone: target.destroy);
      target.listen(client.add, onDone: client.destroy);
    });

    final client = createHttpClient('socks5://127.0.0.1:${socks.port}');
    final response = await client.get(
      Uri.parse('http://127.0.0.1:${httpServer.port}/track'),
    );
    expect(response.statusCode, 200);
    expect(response.body, 'hello through socks');
    expect(await seen.future, ('127.0.0.1', httpServer.port));

    client.close();
    await httpServer.close(force: true);
    await socks.close();
  });
}
