import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:html/parser.dart' as html;

import 'gift_link.dart';

typedef GiftPreview = ({String title, Uint8List? image});

({String title, Uri? image}) giftMetadata(String source, Uri page) {
  final doc = html.parse(source);
  final tags = <String, String>{};
  for (final node in doc.querySelectorAll('meta')) {
    final key = node.attributes['property'] ?? node.attributes['name'];
    final value = node.attributes['content']?.trim();
    if (key != null && value != null && value.isNotEmpty)
      tags.putIfAbsent(key.toLowerCase(), () => value);
  }
  final title =
      (tags['og:title'] ??
              tags['twitter:title'] ??
              doc.querySelector('title')?.text ??
              '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
  final src =
      tags['og:image:secure_url'] ??
      tags['og:image'] ??
      tags['twitter:image'] ??
      doc.querySelector('link[rel="image_src"]')?.attributes['href'];
  final path = src == null ? null : Uri.tryParse(src);
  return (
    title: String.fromCharCodes(title.runes.take(240)),
    image: path == null ? null : giftUri(page.resolveUri(path).toString()),
  );
}

Future<ConnectionTask<Socket>> _connect(
  Uri uri,
  String? proxy,
  int? port,
) async {
  final addresses = await InternetAddress.lookup(
    uri.host,
    type: InternetAddressType.IPv4,
  );
  final ip = addresses.firstWhere(publicGiftAddress);
  final task = await Socket.startConnect(ip, 443);
  return ConnectionTask.fromSocket<Socket>(
    task.socket.then((socket) => SecureSocket.secure(socket, host: uri.host)),
    task.cancel,
  );
}

Future<({Uri page, Uint8List data})?> _read(
  Uri url, {
  required bool image,
}) async {
  final limit = image ? 1500000 : 256000;
  for (var hop = 0; hop <= 4; hop++) {
    if (url.scheme != 'https' || giftUri(url.toString()) == null) return null;
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionFactory = _connect
      ..connectionTimeout = const Duration(seconds: 4);
    try {
      final request = await client.getUrl(url.removeFragment());
      request.followRedirects = false;
      final response = await request.close();
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (response.isRedirect && location != null) {
        url = url.resolve(location);
        continue;
      }
      if (response.statusCode != 200) return null;
      final type = response.headers.contentType?.mimeType;
      if (image
          ? !{'image/jpeg', 'image/png', 'image/webp'}.contains(type)
          : !{'text/html', 'application/xhtml+xml'}.contains(type))
        return null;
      final out = BytesBuilder(copy: false);
      await for (final bytes in response) {
        if (out.length + bytes.length > limit) {
          if (image) return null;
          out.add(bytes.sublist(0, limit - out.length));
          break;
        }
        out.add(bytes);
      }
      return (page: url, data: out.takeBytes());
    } finally {
      client.close(force: true);
    }
  }
  return null;
}

Future<GiftPreview?> loadGiftPreview(Uri url) async {
  if (!Platform.isAndroid) return null;
  try {
    final page = await _read(
      url.replace(scheme: 'https'),
      image: false,
    ).timeout(const Duration(seconds: 7));
    if (page == null) return null;
    final meta = await Isolate.run(
      () =>
          giftMetadata(utf8.decode(page.data, allowMalformed: true), page.page),
    );
    Uint8List? bytes;
    if (meta.image case final image?) {
      try {
        bytes = (await _read(
          image,
          image: true,
        ).timeout(const Duration(seconds: 5)))?.data;
      } catch (_) {
        /* The page title is still useful. */
      }
    }
    return (title: meta.title, image: bytes);
  } catch (_) {
    return null;
  }
}
