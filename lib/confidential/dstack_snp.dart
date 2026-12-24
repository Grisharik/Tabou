/// dstack's own attestation container, used on AMD SEV-SNP hosts instead of a
/// bare quote. Two encodings are in use: SCALE (V0) and MessagePack (V1).
library;

import 'dart:convert';
import 'dart:typed_data';

import '../l10n/l10n.dart';
import 'checks.dart';
import 'crypto.dart';
import 'session.dart';
import 'sev.dart';
import 'x509.dart';

const _maxHex = 2 * 1024 * 1024;
String get _title => tr('dstack attestation on AMD SEV-SNP');

class DstackSnpEvidence {
  const DstackSnpEvidence({
    required this.report,
    required this.certificates,
    required this.mrConfig,
    required this.reportData,
  });

  final Uint8List report;

  /// Nothing, a certificate table of the Linux SNP driver, or ASK and VCEK.
  final List<Uint8List> certificates;

  /// The launch document whose hash the hardware keeps in HOST_DATA.
  final String mrConfig;
  final Uint8List reportData;
}

DstackSnpEvidence decodeDstackSnp(String encoded) {
  final text = encoded.startsWith('0x') ? encoded.substring(2) : encoded;
  if (text.isEmpty || text.length > _maxHex) {
    throw const FormatException('attestation size');
  }
  final bytes = unhex(text);
  return switch (bytes.first) {
    0x00 => _scale(bytes),
    >= 0x80 && <= 0x8f || 0xde || 0xdf => _messagePack(bytes),
    _ => throw const FormatException('unknown dstack attestation'),
  };
}

class _Reader {
  _Reader(this.bytes);
  final Uint8List bytes;
  var offset = 0;

  int get left => bytes.length - offset;

  Uint8List take(int n) {
    if (n < 0 || n > left) throw const FormatException('truncated');
    return Uint8List.sublistView(bytes, offset, offset += n);
  }

  int byte() => take(1).first;
  int big(int n) => readBe(take(n), 0, n);

  void end() {
    if (left != 0) throw const FormatException('trailing data');
  }
}

DstackSnpEvidence _scale(Uint8List bytes) {
  final r = _Reader(bytes);
  int length() {
    final first = r.byte();
    int more(int n) {
      final rest = r.take(n);
      var v = 0;
      for (var i = n - 1; i >= 0; i--) {
        v = (v << 8) | rest[i];
      }
      return v;
    }

    return switch (first & 3) {
      0 => first >> 2,
      1 => (first | more(1) << 8) >> 2,
      2 => (first | more(3) << 8) >> 2,
      _ => first == 3 ? more(4) : throw const FormatException('length'),
    };
  }

  int count(int max) {
    final n = length();
    if (n > max) throw const FormatException('count');
    return n;
  }

  Uint8List blob() => r.take(length());

  r.byte(); // version 0, seen by the caller
  if (r.byte() != 3) throw const FormatException('not SEV-SNP');
  final report = blob();
  final certificates = [for (var i = count(16); i > 0; i--) blob()];
  final mrConfig = utf8.decode(blob());
  for (var i = count(10000); i > 0; i--) {
    blob(); // event name
    blob(); // event payload
  }
  final reportData = r.take(64);
  blob(); // configuration
  r.end();
  return DstackSnpEvidence(
    report: report,
    certificates: certificates,
    mrConfig: mrConfig,
    reportData: reportData,
  );
}

DstackSnpEvidence _messagePack(Uint8List bytes) {
  final r = _Reader(bytes);

  Object? value(int depth) {
    if (depth > 16) throw const FormatException('nesting');
    List<Object?> array(int n) {
      if (n > r.left) throw const FormatException('truncated');
      return [for (var i = 0; i < n; i++) value(depth + 1)];
    }

    Map<String, Object?> map(int n) {
      if (2 * n > r.left) throw const FormatException('truncated');
      final out = <String, Object?>{};
      for (var i = 0; i < n; i++) {
        final key = value(depth + 1) as String;
        if (out.containsKey(key)) throw const FormatException('duplicate key');
        out[key] = value(depth + 1);
      }
      return out;
    }

    String string(int n) => utf8.decode(r.take(n));

    final b = r.byte();
    return switch (b) {
      <= 0x7f => b,
      <= 0x8f => map(b & 0x0f),
      <= 0x9f => array(b & 0x0f),
      <= 0xbf => string(b & 0x1f),
      0xc0 => null,
      0xc2 => false,
      0xc3 => true,
      0xc4 => r.take(r.big(1)),
      0xc5 => r.take(r.big(2)),
      0xc6 => r.take(r.big(4)),
      0xcc => r.big(1),
      0xcd => r.big(2),
      0xce => r.big(4),
      // Wider and signed numbers are never read below.
      0xcf || 0xd3 => r.take(8),
      0xd0 => r.take(1),
      0xd1 => r.take(2),
      0xd2 => r.take(4),
      0xd9 => string(r.big(1)),
      0xda => string(r.big(2)),
      0xdb => string(r.big(4)),
      0xdc => array(r.big(2)),
      0xdd => array(r.big(4)),
      0xde => map(r.big(2)),
      0xdf => map(r.big(4)),
      >= 0xe0 => b - 256,
      _ => throw const FormatException('unknown type'),
    };
  }

  Uint8List blob(Object? v) => v is Uint8List
      ? v
      : Uint8List.fromList([
          for (final b in (v as List).cast<int>())
            b >= 0 && b <= 255 ? b : throw const FormatException('byte'),
        ]);

  final root = value(0) as Map<String, Object?>;
  r.end();
  final stack = root['stack'] as Map<String, Object?>;
  final platform = root['platform'] as Map<String, Object?>;
  if (root['version'] != 1 || stack['kind'] != 'dstack') {
    throw const FormatException('unknown version');
  }
  if (platform['kind'] != 'sev-snp') throw const FormatException('not SEV-SNP');
  final data = platform['data'] as Map<String, Object?>;
  return DstackSnpEvidence(
    report: blob(data['report']),
    certificates: [
      for (final c in (data['cert_chain'] as List?) ?? const []) blob(c),
    ],
    mrConfig: data['mr_config'] as String,
    reportData: blob((stack['data'] as Map<String, Object?>)['report_data']),
  );
}

const _guidAsk = '4ab7b379bbac4fe4a02f05aef327c782';
const _guidVcek = '63da758de6644564adc5f4b93be8accd';

/// ASK and VCEK that came with the report, or null.
({Uint8List ask, Uint8List vcek})? _guestCertificates(List<Uint8List> list) {
  Uint8List der(Uint8List raw) {
    final text = latin1.decode(raw);
    return text.contains('-----BEGIN') ? pemCertificates(text).single : raw;
  }

  switch (list) {
    case []:
      return null;
    case [final ask, final vcek]:
      return (ask: der(ask), vcek: der(vcek));
    case [final table]:
      final entries = <String, Uint8List>{};
      for (var i = 0; ; i += 24) {
        final entry = table.sublist(i, i + 24);
        if (entry.every((b) => b == 0)) break;
        final view = ByteData.sublistView(entry);
        final start = view.getUint32(16, Endian.little);
        final id = hex(entry.sublist(0, 16));
        if (entries.containsKey(id)) throw const FormatException('duplicate');
        entries[id] = table.sublist(
          start,
          start + view.getUint32(20, Endian.little),
        );
      }
      return (ask: der(entries[_guidAsk]!), vcek: der(entries[_guidVcek]!));
    default:
      throw const FormatException('certificates');
  }
}

/// Verifies the hardware report and the launch document. Returns the signed
/// report_data and the hash of the application manifest.
///
/// [requireKms]: only dstack's key service checks an image before giving it
/// keys, so a machine started without it is refused.
Future<({Uint8List reportData, Uint8List composeHash})> verifyDstackSnp(
  Env env,
  Checks checks,
  String encoded, {
  bool requireKms = true,
}) async {
  final (evidence, certificates) = checks.guard(_title, () {
    final evidence = decodeDstackSnp(encoded);
    return (evidence, _guestCertificates(evidence.certificates));
  });
  final report = await verifySnpWithAmd(
    env,
    checks,
    evidence.report,
    ask: certificates?.ask,
    vcek: certificates?.vcek,
  );
  checks.require(
    report.measurement.any((b) => b != 0) &&
        bytesEqual(report.reportData, evidence.reportData),
    tr('The dstack data matches the processor report'),
    tr('The provider attached a report of something else.'),
  );

  final config = tr('The launch description is bound to the report '
      '(HOST_DATA)');
  checks.require(
    bytesEqual(
      report.hostData,
      sha256(utf8.encode('dstack-mr-config-v3:\u0000${evidence.mrConfig}')),
    ),
    config,
    tr('This is not the description the virtual machine was started with.'),
  );
  final (version, provider, composeHash) = checks.guard(config, () {
    final json = jsonDecode(evidence.mrConfig) as Map<String, dynamic>;
    return (
      json['version'],
      json['key_provider'],
      unhex(json['compose_hash'] as String),
    );
  });
  checks.require(
    version == 3 &&
        composeHash.length == 32 &&
        (!requireKms || provider == 'kms'),
    tr('The machine gets its keys from the dstack key service'),
    tr('The machine was started without the service that checks the image '
        'before giving out keys.'),
  );
  return (reportData: report.reportData, composeHash: composeHash);
}
