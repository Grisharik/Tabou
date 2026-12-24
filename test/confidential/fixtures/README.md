Test vectors and sample evidence copied from upstream projects.

- `tdx*`: sample quotes from Phala-Network/dcap-qvl.
- `snp_*`: real AMD Milan evidence from nearai/nearai-cloud-verifier (originally dstack).
- `dstack_snp_turin*`, `tdx_dstack_*`: real AMD Turin and Intel TDX evidence with Intel's collateral of 2025-06, from Dstack-TEE/dstack.
- `nvidia_*`: sample Hopper report and certificates from NVIDIA's nv-local-gpu-verifier 2.7.3.
- `sigstore_provenance.json`: build provenance of docker.io/nearaidev/vllm-proxy-rs, from Docker Hub.
- `near_e2ee_v4.json`: made with python `cryptography`, checked against nearai/inference-proxy.
- `venice_secp256k1.json`: made with python `cryptography`.
- `ehbp_*.json`: tinfoilsh/encrypted-http-body-protocol.
- `rfc9180_*.json`: cfrg/draft-irtf-cfrg-hpke test-vectors.json (Base, 0x0020/0x0001/0x0002).
- `enclave42.json`: made with OpenSSL (python `cryptography`), after the open-source `enclave42` SDK 0.1.2.
- `prem.json`: made with @noble/post-quantum 0.5.2 and @noble/ciphers 2.1.1, the libraries of the Prem SDK.
