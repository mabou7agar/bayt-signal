import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

class PairingLink {
  final Uri controller;
  final String certificate;
  final String code;

  const PairingLink._(this.controller, this.certificate, this.code);

  factory PairingLink.parse(String text) {
    if (text.length > 2048) throw const FormatException('Invalid setup QR');
    final uri = Uri.tryParse(text.trim());
    if (uri == null ||
        uri.scheme != 'fatherhome' ||
        uri.authority != 'pair' ||
        uri.path.isNotEmpty ||
        uri.hasFragment ||
        uri.queryParametersAll.length != 5 ||
        uri.queryParametersAll.values.any((entries) => entries.length != 1)) {
      throw const FormatException('Invalid setup QR');
    }
    final values = uri.queryParameters;
    final host = values['host'] ?? '';
    final port = int.tryParse(values['port'] ?? '');
    final certificate = values['cert'] ?? '';
    final code = values['code'] ?? '';
    if (values['v'] != '1' ||
        !isLocalHost(host) ||
        port == null ||
        port < 1024 ||
        port > 65535 ||
        !RegExp(r'^[A-Za-z0-9_-]{32}$').hasMatch(code) ||
        !RegExp(r'^[A-Za-z0-9_-]{100,1600}$').hasMatch(certificate)) {
      throw const FormatException('Invalid setup QR');
    }
    base64Url.decode(base64Url.normalize(certificate));
    return PairingLink._(
      Uri(scheme: 'https', host: host, port: port),
      certificate,
      code,
    );
  }

  static bool isLocalHost(String host) {
    final address = InternetAddress.tryParse(host);
    if (address == null ||
        address.type != InternetAddressType.IPv4 ||
        address.address != host) {
      return false;
    }
    final bytes = address.rawAddress;
    return bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168) ||
        (kDebugMode && host == '127.0.0.1');
  }
}
