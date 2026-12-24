// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

class ProxyConfiguration {
  const ProxyConfiguration({
    required this.scheme,
    required this.host,
    required this.port,
    this.username,
    this.password,
  });

  final String scheme;
  final String host;
  final int port;
  final String? username;
  final String? password;

  bool get isSocks =>
      scheme == 'socks5' || scheme == 'socks5h' || scheme == 'socks';

  static ProxyConfiguration? parse(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(
      trimmed.contains('://') ? trimmed : 'http://$trimmed',
    );
    if (uri == null || uri.host.isEmpty) return null;
    final scheme = uri.scheme.toLowerCase();
    String? username;
    String? password;
    if (uri.userInfo.isNotEmpty) {
      final parts = uri.userInfo.split(':');
      username = Uri.decodeComponent(parts.first);
      if (parts.length > 1) {
        password = Uri.decodeComponent(parts.sublist(1).join(':'));
      }
    }
    return ProxyConfiguration(
      scheme: scheme,
      host: uri.host,
      port: uri.port == 0 ? (scheme.startsWith('socks') ? 1080 : 8080) : uri.port,
      username: username,
      password: password,
    );
  }
}

/// Builds an HTTP client that honours the configured proxy. HTTP proxies use
/// `HttpClient.findProxy`; SOCKS5 is tunnelled by hand because dart:io has no
/// SOCKS support.
http.Client createHttpClient(String proxy) {
  final config = ProxyConfiguration.parse(proxy);
  if (config == null) return http.Client();
  final inner = HttpClient();
  if (config.isSocks) {
    inner.findProxy = (target) => 'DIRECT';
    inner.connectionFactory = (target, proxyHost, proxyPort) =>
        Socks5Tunnel.connect(
          target: target,
          proxyHost: config.host,
          proxyPort: config.port,
          username: config.username,
          password: config.password,
        );
  } else {
    inner.findProxy = (target) => 'PROXY ${config.host}:${config.port}';
  }
  return IOClient(inner);
}

/// Performs a SOCKS5 (RFC 1928/1929) handshake and hands the connected socket
/// to dart:io's HTTP client.
class Socks5Tunnel {
  const Socks5Tunnel._();

  static Future<ConnectionTask<Socket>> connect({
    required Uri target,
    required String proxyHost,
    required int proxyPort,
    String? username,
    String? password,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final socket = await Socket.connect(
      proxyHost,
      proxyPort,
      timeout: timeout,
    );
    final reader = _SocksReader(socket);
    try {
      final methods = username == null ? [0x00] : [0x00, 0x02];
      socket.add([0x05, methods.length, ...methods]);
      await socket.flush();
      final greeting = await reader.read(2);
      if (greeting[0] != 0x05) {
        throw const SocketException('Not a SOCKS5 proxy');
      }
      if (greeting[1] == 0xFF) {
        throw const SocketException('SOCKS5 proxy rejected all auth methods');
      }
      if (greeting[1] == 0x02) {
        if (username == null) {
          throw const SocketException('SOCKS5 proxy requires authentication');
        }
        final user = utf8.encode(username);
        final pass = utf8.encode(password ?? '');
        if (user.length > 255 || pass.length > 255) {
          throw const SocketException('SOCKS5 credentials are too long');
        }
        socket.add([
          0x01,
          user.length,
          ...user,
          pass.length,
          ...pass,
        ]);
        await socket.flush();
        final auth = await reader.read(2);
        if (auth[1] != 0x00) {
          throw const SocketException('SOCKS5 authentication failed');
        }
      }
      final host = utf8.encode(target.host);
      if (host.length > 255) {
        throw const SocketException('Target host name is too long');
      }
      final port = target.port == 0 ? 443 : target.port;
      socket.add([
        0x05,
        0x01,
        0x00,
        0x03,
        host.length,
        ...host,
        (port >> 8) & 0xFF,
        port & 0xFF,
      ]);
      await socket.flush();
      final reply = await reader.read(4);
      if (reply[0] != 0x05 || reply[1] != 0x00) {
        throw SocketException(
          'SOCKS5 connect failed (${_replyMessage(reply[1])})',
        );
      }
      switch (reply[3]) {
        case 0x01:
          await reader.read(4);
        case 0x03:
          final length = (await reader.read(1))[0];
          await reader.read(length);
        case 0x04:
          await reader.read(16);
        default:
          throw const SocketException('SOCKS5 proxy sent an invalid address');
      }
      await reader.read(2);
      final tunnel = _SocksSocket(socket, reader);
      return ConnectionTask.fromSocket(Future<Socket>.value(tunnel), () {
        tunnel.destroy();
      });
    } on Object {
      reader.close();
      socket.destroy();
      rethrow;
    }
  }

  static String _replyMessage(int code) => switch (code) {
    0x01 => 'general failure',
    0x02 => 'connection not allowed',
    0x03 => 'network unreachable',
    0x04 => 'host unreachable',
    0x05 => 'connection refused',
    0x06 => 'TTL expired',
    0x07 => 'command not supported',
    0x08 => 'address type not supported',
    _ => 'error $code',
  };
}

class _ReadRequest {
  _ReadRequest(this.count, this.completer);

  final int count;
  final Completer<Uint8List> completer;
}

/// Owns the socket's single subscription during the handshake, then forwards
/// the remaining bytes to the HTTP client's listener.
class _SocksReader {
  _SocksReader(this._socket) {
    _subscription = _socket.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
    );
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _subscription;
  final ListQueue<int> _buffer = ListQueue<int>();
  final ListQueue<_ReadRequest> _reads = ListQueue<_ReadRequest>();
  StreamController<Uint8List>? _forward;
  bool _done = false;
  Object? _error;

  Future<Uint8List> read(int count) {
    final completer = Completer<Uint8List>();
    _reads.add(_ReadRequest(count, completer));
    _drain();
    return completer.future;
  }

  void forwardTo(StreamController<Uint8List> controller) {
    if (_forward != null) return;
    _forward = controller;
    if (_buffer.isNotEmpty) {
      controller.add(Uint8List.fromList(_buffer.toList()));
      _buffer.clear();
    }
    if (_error != null) controller.addError(_error!);
    if (_done) controller.close();
  }

  void _onData(Uint8List data) {
    final forward = _forward;
    if (forward != null) {
      forward.add(data);
      return;
    }
    _buffer.addAll(data);
    _drain();
  }

  void _onError(Object error, StackTrace stack) {
    _error = error;
    while (_reads.isNotEmpty) {
      _reads.removeFirst().completer.completeError(error, stack);
    }
    _forward?.addError(error, stack);
  }

  void _onDone() {
    _done = true;
    while (_reads.isNotEmpty) {
      _reads
          .removeFirst()
          .completer
          .completeError(const SocketException('SOCKS5 proxy closed the connection'));
    }
    _forward?.close();
  }

  void _drain() {
    while (_reads.isNotEmpty && _buffer.length >= _reads.first.count) {
      final request = _reads.removeFirst();
      final bytes = Uint8List(request.count);
      for (var i = 0; i < request.count; i++) {
        bytes[i] = _buffer.removeFirst();
      }
      request.completer.complete(bytes);
    }
  }

  void close() {
    _subscription.cancel();
  }
}

/// A [Socket] facade whose read side is fed by [_SocksReader]. Writes go
/// straight to the real socket.
class _SocksSocket extends Stream<Uint8List> implements Socket {
  _SocksSocket(this._socket, this._reader);

  final Socket _socket;
  final _SocksReader _reader;
  StreamController<Uint8List>? _controller;

  Stream<Uint8List> _stream() {
    final controller = _controller ??= StreamController<Uint8List>();
    _reader.forwardTo(controller);
    return controller.stream;
  }

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _stream().listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  void add(List<int> data) => _socket.add(data);
  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _socket.addError(error, stackTrace);
  @override
  Future<void> addStream(Stream<List<int>> stream) => _socket.addStream(stream);
  @override
  Future<void> close() => _socket.close();
  @override
  Future<void> get done => _socket.done;
  @override
  Encoding get encoding => _socket.encoding;
  @override
  set encoding(Encoding value) => _socket.encoding = value;
  @override
  Future<void> flush() => _socket.flush();
  @override
  void write(Object? object) => _socket.write(object);
  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) =>
      _socket.writeAll(objects, separator);
  @override
  void writeCharCode(int charCode) => _socket.writeCharCode(charCode);
  @override
  void writeln([Object? object = '']) => _socket.writeln(object);
  void writelnAll(Iterable<dynamic> objects, [String separator = '']) {
    for (final object in objects) {
      _socket.writeln(object);
    }
  }
  @override
  InternetAddress get address => _socket.address;
  @override
  int get port => _socket.port;
  @override
  InternetAddress get remoteAddress => _socket.remoteAddress;
  @override
  int get remotePort => _socket.remotePort;
  @override
  void destroy() {
    _socket.destroy();
    _reader.close();
  }

  @override
  bool setOption(SocketOption option, bool enabled) =>
      _socket.setOption(option, enabled);
  @override
  Uint8List getRawOption(RawSocketOption option) =>
      _socket.getRawOption(option);
  @override
  void setRawOption(RawSocketOption option) => _socket.setRawOption(option);
  @override
  bool get isBroadcast => false;
}
