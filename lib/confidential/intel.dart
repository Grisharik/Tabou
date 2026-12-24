/// What only Intel can tell about a TDX platform: whether its firmware is up
/// to date and whether its certificates were revoked.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../core/models.dart';
import '../l10n/l10n.dart';
import 'anchors.dart';
import 'checks.dart';
import 'crypto.dart';
import 'session.dart';
import 'tdx.dart';
import 'x509.dart';

const _service = 'https://api.trustedservices.intel.com';
final _rootCrl = Uri.parse(
  'https://certificates.trustedservices.intel.com/IntelSGXRootCA.der',
);
const _keep = Duration(hours: 6);
const _oidSgx = '1.2.840.113741.1.13.1';

String get _tcbTitle => tr('Intel platform firmware (TCB)');
String get _qeTitle => tr('Quoting Enclave version (QE Identity)');
String get _crlTitle => tr('Intel certificate revocation (CRL)');

/// A document signed by Intel, as text: the signature covers its exact bytes.
typedef SignedDocument = ({String text, String signature, String chain});

/// The values of the PCK certificate that Intel's TCB levels refer to.
class PckPlatform {
  PckPlatform._(this.fmspc, this.pceId, this.svn, this.pceSvn);

  factory PckPlatform.of(Certificate pck) {
    final fields = <String, Der>{
      for (final field in Der.parse(pck.extensions[_oidSgx]!).children)
        field.children.first.oid: field.children.last,
    };
    final tcb = <String, Der>{
      for (final field in fields['$_oidSgx.2']!.children)
        field.children.first.oid: field.children.last,
    };
    int number(int i) => tcb['$_oidSgx.2.$i']!.integer.toInt();
    return PckPlatform._(
      hex(fields['$_oidSgx.4']!.value),
      hex(fields['$_oidSgx.3']!.value),
      [for (var i = 1; i <= 16; i++) number(i)],
      number(17),
    );
  }

  final String fmspc, pceId;
  final List<int> svn;
  final int pceSvn;
}

Future<void> checkIntelPlatform(Env env, Checks checks, TdxQuote quote) async {
  if (env.turnedOff(CheckSource.intel) case final reason?) {
    checks
      ..skip(_tcbTitle, reason)
      ..skip(_qeTitle, reason)
      ..skip(_crlTitle, reason);
    return;
  }
  Future<SourceReply> ask(String path) => env.ask(
    CheckSource.intel,
    Uri.parse('$_service$path'),
    keep: _keep,
  );

  try {
    final PckPlatform platform;
    try {
      platform = PckPlatform.of(quote.pck);
    } catch (_) {
      throw SourceUnavailable(tr('The certificate has no data about '
          'the platform.'));
    }
    final [tcb, qe] = await Future.wait([
      ask('/tdx/certification/v4/tcb?fmspc=${platform.fmspc}'),
      ask('/tdx/certification/v4/qe/identity'),
    ]);
    checkTcbInfo(
      checks,
      env.anchors,
      quote,
      _document(tcb, 'tcbInfo', 'tcb-info-issuer-chain'),
    );
    checkQeIdentity(
      checks,
      env.anchors,
      quote,
      _document(qe, 'enclaveIdentity', 'sgx-enclave-identity-issuer-chain'),
    );
  } on SourceUnavailable catch (e) {
    checks
      ..unmet(_tcbTitle, e.message)
      ..unmet(_qeTitle, e.message);
  }

  try {
    final ca = quote.pckCa.commonName == 'Intel SGX PCK Platform CA'
        ? 'platform'
        : 'processor';
    final [pck, root] = await Future.wait([
      ask('/sgx/certification/v4/pckcrl?ca=$ca&encoding=der'),
      env.ask(CheckSource.intel, _rootCrl, keep: _keep),
    ]);
    checkIntelRevocation(checks, quote, pck.bytes, root.bytes);
  } on SourceUnavailable catch (e) {
    checks.unmet(_crlTitle, e.message);
  }
}

SignedDocument _document(SourceReply reply, String field, String chainHeader) {
  try {
    final body = utf8.decode(reply.bytes).trim();
    final head = '{"$field":';
    final end = body.lastIndexOf(',"signature":"');
    if (!body.startsWith(head) || end < 0) throw const FormatException('body');
    return (
      text: body.substring(head.length, end),
      signature: (jsonDecode(body) as Map)['signature'] as String,
      chain: Uri.decodeComponent(reply.headers[chainHeader]!),
    );
  } catch (_) {
    throw SourceUnavailable(tr('Intel sent an answer in an unknown format.'));
  }
}

/// Null, with the step listed, when the document proves nothing: a forged one
/// is worth the same as none.
Map<String, dynamic>? _open(
  Checks checks,
  TrustAnchors anchors,
  String title,
  SignedDocument document,
) {
  ({Map<String, dynamic> value, bool fresh})? json;
  try {
    final [signer, root] = pemCertificates(
      document.chain,
    ).map(Certificate.parse).toList();
    final rootKey = root.publicKey;
    final key = signer.publicKey;
    final ok =
        rootKey is EcKeyInfo &&
        bytesEqual(rootKey.point, anchors.intelRootKey) &&
        root.isCa &&
        signer.issuedBy(root) &&
        !signer.isCa &&
        signer.commonName == 'Intel SGX TCB Signing' &&
        key is EcKeyInfo &&
        verifyEcdsa(
          Curve.p256,
          key.point,
          utf8.encode(document.text),
          unhex(document.signature),
        );
    if (ok) {
      final value = jsonDecode(document.text) as Map<String, dynamic>;
      DateTime time(String field) => DateTime.parse(value[field] as String);
      json = (
        value: value,
        fresh:
            signer.validAt(checks.now) &&
            root.validAt(checks.now) &&
            !checks.now.isBefore(time('issueDate')) &&
            !checks.now.isAfter(time('nextUpdate')),
      );
    }
  } catch (_) {
    json = null;
  }
  if (json == null) {
    checks.unmet(title, tr('Intel’s signature under the data is not valid.'));
    return null;
  }
  if (json.fresh) return json.value;
  checks.unmet(title, tr('Intel’s data is out of date, or the phone’s '
      'clock is wrong.'));
  return null;
}

/// From best to worst; the first two are good enough for Intel's own services.
const _statuses = [
  'UpToDate',
  'SWHardeningNeeded',
  'ConfigurationNeeded',
  'ConfigurationAndSWHardeningNeeded',
  'OutOfDate',
  'OutOfDateConfigurationNeeded',
  'Revoked',
];

void _verdict(
  Checks checks,
  String title,
  String? status,
  Set<String> advisories,
) {
  final notes = advisories.isEmpty
      ? ''
      : tr(' Advisories: {0}.', [advisories.join(', ')]);
  switch (status) {
    case 'UpToDate':
      checks.pass(title, tr('Up to date according to Intel.'));
    case 'SWHardeningNeeded':
      checks.pass(
        title,
        tr('The firmware is up to date, part of the protection depends on '
            'software.{0}', [notes]),
      );
    case 'Revoked':
      checks.fail(title, tr('Intel has revoked this firmware level.{0}',
          [notes]));
    case null:
      checks.unmet(title, tr('Intel does not know this version.'));
    default:
      checks.unmet(title, tr('According to Intel: {0}.{1}', [status, notes]));
  }
}

bool _masked(List<int> value, String expected, String mask) {
  final e = unhex(expected);
  final m = unhex(mask);
  if (e.length != value.length || m.length != value.length) return false;
  for (var i = 0; i < value.length; i++) {
    if (value[i] & m[i] != e[i] & m[i]) return false;
  }
  return true;
}

void checkTcbInfo(
  Checks checks,
  TrustAnchors anchors,
  TdxQuote quote,
  SignedDocument document,
) {
  final info = _open(checks, anchors, _tcbTitle, document);
  if (info == null) return;
  final (status, advisories) = checks.guard(_tcbTitle, () {
    final platform = PckPlatform.of(quote.pck);
    if (info['id'] != 'TDX' ||
        info['version'] != 3 ||
        '${info['fmspc']}'.toLowerCase() != platform.fmspc ||
        '${info['pceId']}'.toLowerCase() != platform.pceId) {
      throw const FormatException('TCB info of another platform');
    }
    final svn = quote.teeTcbSvn;
    final advisories = <String>{};
    String? take(Map<String, dynamic>? level) {
      advisories.addAll(
        ((level?['advisoryIDs'] as List?) ?? const []).cast<String>(),
      );
      return level?['tcbStatus'] as String?;
    }

    // Since TDX module 1.5 the module has levels of its own.
    final moduleVersion = svn[1];
    var module = info['tdxModule'] as Map<String, dynamic>?;
    String? moduleStatus = 'UpToDate';
    if (moduleVersion > 0) {
      final id = 'TDX_${hex([moduleVersion]).toUpperCase()}';
      module = (info['tdxModuleIdentities'] as List)
          .cast<Map<String, dynamic>>()
          .where((m) => m['id'] == id)
          .firstOrNull;
      if (module == null) return (null, advisories);
      moduleStatus = take(
        (module['tcbLevels'] as List).cast<Map<String, dynamic>>().where((l) {
          return svn[0] >= ((l['tcb'] as Map)['isvsvn'] as int);
        }).firstOrNull,
      );
    }
    if (!bytesEqual(quote.mrSignerSeam, unhex(module!['mrsigner'] as String)) ||
        !_masked(
          quote.seamAttributes,
          module['attributes'] as String,
          module['attributesMask'] as String,
        )) {
      throw const FormatException('unknown TDX module');
    }

    bool reached(Map<String, dynamic> level) {
      final tcb = level['tcb'] as Map<String, dynamic>;
      int at(String field, int i) =>
          ((tcb[field] as List)[i] as Map)['svn'] as int;
      if (platform.pceSvn < (tcb['pcesvn'] as int)) return false;
      for (var i = 0; i < 16; i++) {
        if (platform.svn[i] < at('sgxtcbcomponents', i)) return false;
        if (moduleVersion > 0 && i < 2) continue;
        if (svn[i] < at('tdxtcbcomponents', i)) return false;
      }
      return true;
    }

    final platformStatus = take(
      (info['tcbLevels'] as List)
          .cast<Map<String, dynamic>>()
          .where(reached)
          .firstOrNull,
    );
    if (moduleStatus == null || platformStatus == null) {
      return (null, advisories);
    }
    final ranks = [
      _statuses.indexOf(moduleStatus),
      _statuses.indexOf(platformStatus),
    ];
    if (ranks.contains(-1)) throw const FormatException('unknown status');
    ranks.sort();
    return (_statuses[ranks.last], advisories);
  });
  _verdict(checks, _tcbTitle, status, advisories);
}

void checkQeIdentity(
  Checks checks,
  TrustAnchors anchors,
  TdxQuote quote,
  SignedDocument document,
) {
  final info = _open(checks, anchors, _qeTitle, document);
  if (info == null) return;
  final status = checks.guard(_qeTitle, () {
    final qe = quote.qeReport;
    int le16(int offset) => qe[offset] | qe[offset + 1] << 8;
    // The document keeps both masks in the byte order of the report.
    if (info['id'] != 'TD_QE' ||
        !_masked(
          qe.sublist(48, 64),
          info['attributes'] as String,
          info['attributesMask'] as String,
        ) ||
        !_masked(
          qe.sublist(16, 20),
          info['miscselect'] as String,
          info['miscselectMask'] as String,
        ) ||
        !bytesEqual(qe.sublist(128, 160), unhex(info['mrsigner'] as String)) ||
        le16(256) != info['isvprodid']) {
      throw const FormatException('unexpected quoting enclave');
    }
    return (info['tcbLevels'] as List)
        .cast<Map<String, dynamic>>()
        .where((l) => le16(258) >= ((l['tcb'] as Map)['isvsvn'] as int))
        .firstOrNull?['tcbStatus'] as String?;
  });
  _verdict(checks, _qeTitle, status, const {});
}

void checkIntelRevocation(
  Checks checks,
  TdxQuote quote,
  Uint8List pckCrl,
  Uint8List rootCrl,
) {
  final RevocationList pck, root;
  try {
    pck = RevocationList.parse(pckCrl);
    root = RevocationList.parse(rootCrl);
    if (!pck.issuedBy(quote.pckCa) || !root.issuedBy(quote.root)) {
      throw const FormatException('issuer');
    }
  } catch (_) {
    checks.unmet(_crlTitle, tr('Intel’s signature under the list is not '
        'valid.'));
    return;
  }
  if (root.revoked.contains(quote.pckCa.serial) ||
      pck.revoked.contains(quote.pck.serial)) {
    checks.fail(_crlTitle, tr('Intel has revoked the certificate of this '
        'platform.'));
  }
  final fresh = [pck, root].every(
    (l) =>
        !checks.now.isBefore(l.thisUpdate) &&
        !checks.now.isAfter(l.nextUpdate),
  );
  fresh
      ? checks.pass(_crlTitle, tr('The certificates of the platform are '
          'not revoked.'))
      : checks.unmet(
          _crlTitle,
          tr('The revocation list is out of date, or the phone’s clock is '
              'wrong.'),
        );
}
