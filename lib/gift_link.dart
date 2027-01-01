import 'dart:io';

Uri? giftUri(String input) {
  var value = input.trim();
  if (value.isEmpty ||
      value.length > 4000 ||
      RegExp(r'[\s\\\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(value))
    return null;
  if (!value.contains('://')) value = 'https://$value';
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !{'https', 'http'}.contains(uri.scheme) ||
      uri.userInfo.isNotEmpty ||
      uri.authority.contains('@') ||
      uri.hasPort ||
      !uri.host.contains('.') ||
      uri.host.endsWith('.local') ||
      !RegExp(r'^[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}$').hasMatch(uri.host))
    return null;
  return uri;
}

// Keep the shared note human-readable for older clients and encrypted backups.
class GiftNote {
  const GiftNote(this.details, this.url);
  final String details;
  final Uri? url;

  factory GiftNote.read(String note) {
    final last = note.lastIndexOf('\n') + 1;
    final line = note.substring(last).trim();
    final explicit = line.startsWith('Link: ');
    if (explicit ||
        RegExp(r'^https?://', caseSensitive: false).hasMatch(line)) {
      final uri = giftUri(explicit ? line.substring(6) : line);
      if (uri != null)
        return GiftNote(note.substring(0, last).trimRight(), uri);
    }
    return GiftNote(note, null);
  }
  String encode() => [
    if (details.isNotEmpty) details,
    if (url != null) 'Link: $url',
  ].join('\n');
}

// Resolve once and connect to the checked address. Recheck every redirect
// and thumbnail, including those on a different host.
bool publicGiftAddress(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final b = address.rawAddress;
  final a = b[0], c = b[1];
  return a != 0 &&
      a != 10 &&
      a != 127 &&
      a < 224 &&
      !(a == 100 && c >= 64 && c <= 127) &&
      !(a == 169 && c == 254) &&
      !(a == 172 && c >= 16 && c <= 31) &&
      !(a == 192 && {0, 88, 168}.contains(c)) &&
      !(a == 198 && {18, 19, 51}.contains(c)) &&
      !(a == 203 && c == 0 && b[2] == 113);
}
