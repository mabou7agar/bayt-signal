import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../models/pairing_link.dart';

HttpClient trustedControllerClient(Uri uri, String certificate) {
  if (uri.scheme != 'https' ||
      !PairingLink.isLocalHost(uri.host) ||
      uri.userInfo.isNotEmpty ||
      uri.path.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw ArgumentError('A paired connection requires a local HTTPS origin');
  }
  final der = base64Url.decode(base64Url.normalize(certificate));
  final trust = SecurityContext(withTrustedRoots: false)
    ..setTrustedCertificatesBytes(_pemCertificate(der));
  return HttpClient(context: trust)..findProxy = (_) => 'DIRECT';
}

HttpClient remoteControllerClient(Uri origin, {SecurityContext? trust}) {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  client.connectionFactory = (uri, proxyHost, proxyPort) {
    if (uri.origin != origin.origin || proxyHost != null) {
      throw const SocketException(
        'Remote pairing requires the configured origin',
      );
    }
    return SecureSocket.startConnect(uri.host, uri.port, context: trust);
  };
  return client;
}

List<int> _pemCertificate(List<int> der) {
  final lines = RegExp(
    r'.{1,64}',
  ).allMatches(base64Encode(der)).map((line) => line.group(0)).join('\n');
  return ascii.encode(
    '-----BEGIN CERTIFICATE-----\n$lines\n-----END CERTIFICATE-----\n',
  );
}

class PairedHttpClient extends IOClient {
  PairedHttpClient(super.client);

  @override
  Future<IOStreamedResponse> send(http.BaseRequest request) {
    request.followRedirects = false;
    return super.send(request);
  }
}
