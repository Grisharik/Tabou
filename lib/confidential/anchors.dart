import 'dart:typed_data';

import 'crypto.dart';

/// The vendor keys everything is verified against.
///
/// The app always uses [TrustAnchors.production]; other values exist only so
/// that tests can run the real verifiers against their own certificates.
class TrustAnchors {
  const TrustAnchors({
    required this.intelRootKey,
    required this.amdRootHashes,
    this.nvidiaRootHash = _nvidiaRoot,
  });

  factory TrustAnchors.production() => TrustAnchors(
    intelRootKey: unhex(_intelSgxRootCa),
    amdRootHashes: _amdArk,
  );

  /// Intel SGX Root CA public key, uncompressed P-256 point.
  final Uint8List intelRootKey;

  /// SHA-256 of the SubjectPublicKeyInfo of each accepted AMD ARK.
  final Set<String> amdRootHashes;

  /// SHA-256 of the SubjectPublicKeyInfo of NVIDIA Device Identity CA.
  final String nvidiaRootHash;

  static const _nvidiaRoot =
      'a90c4eb5acfd3e3d03a25db6a26b84f720ad0503196c627c21ddd48dd85b06a4';

  static const _intelSgxRootCa =
      '040ba9c4c0c0c86193a3fe23d6b02cda10a8bbd4e88e48b4458561a36e705525f5'
      '67918e2edc88e40d860bd0cc4ee26aacc988e505a953558c453f6b0904ae7394';

  static const _amdArk = {
    // ARK-Milan
    '9f056bee44377e29308cb5ffa895bdfb62d18881fa6bed8d6f075b0204089cb9',
    // ARK-Genoa
    '429a69c9422aa258ee4d8db5fcda9c6470ef15f8cd5a9cebd6cbc7d90b863831',
    // ARK-Turin
    '4f125410563a2ab9a50356f9243f6fe0b6f73de98603f53f90339c70e9d7ad08',
  };
}
