// Automatic HTTPS certificates over RFC 8555 (ACME v2) and RFC 8737 (TLS-ALPN-01).
// Re-exports the ACME client, storage backends, certificate/CSR helpers, and health checks
// integrated with serve({ tls: { acme: ... } }).

export const LETS_ENCRYPT_DIRECTORY = __ACME_LETS_ENCRYPT_DIRECTORY;
export const LETS_ENCRYPT_STAGING_DIRECTORY =
  __ACME_LETS_ENCRYPT_STAGING_DIRECTORY;
export const ACME_TLS_ALPN_PROTOCOL = __ACME_TLS_ALPN_PROTOCOL;
export const ACME_IDENTIFIER_OID = __ACME_IDENTIFIER_OID;

export type AcmeChallenge = AcmeChallengeType;

export { AcmeError };

export class MemoryAcmeStore extends __MemoryAcmeStore {
  constructor() {
    super();
  }
}

export class FileAcmeStore extends __FileAcmeStore {
  constructor(dir: string) {
    super(dir);
  }
}

export class AcmeClient extends __AcmeClient {
  constructor(options: AcmeOptions, store?: Dyn<AcmeStore>) throws TypeError {
    super(options, store);
  }
}

export class AcmeManager extends __AcmeManager {
  constructor(options: AcmeOptions) throws TypeError {
    super(options);
  }
}

export function validateAcmeOptions(
  options: AcmeOptions,
): void throws TypeError {
  __acmeUsed();
  __acmeValidateOptions(options);
}

export function computeJwkThumbprint(
  privateKeyPem: string,
): string throws AcmeError {
  try {
    return __acmeJwkThumbprint(privateKeyPem);
  } catch (e) {
    throw new AcmeError(e.message, e.problemType, e.status);
  }
}

export function computeTlsAlpn01Digest(
  token: string,
  thumbprint: string,
): u8[] throws AcmeError {
  try {
    return __acmeTlsAlpn01Digest(token, thumbprint);
  } catch (e) {
    throw new AcmeError(e.message, e.problemType, e.status);
  }
}

export function buildCsrDer(
  domains: Ref<string[]>,
  privateKeyPem: string,
): u8[] throws AcmeError {
  try {
    return __acmeBuildCsrDer(domains, privateKeyPem);
  } catch (e) {
    throw new AcmeError(e.message, e.problemType, e.status);
  }
}

export function buildSelfSignedCertPem(
  domains: Ref<string[]>,
  privateKeyPem: string,
  validSeconds?: i64,
  acmeIdentifierDigest?: u8[] | null,
): string throws AcmeError {
  try {
    return __acmeBuildSelfSignedCertPem(
      domains,
      privateKeyPem,
      validSeconds ?? 86400,
      acmeIdentifierDigest ?? null,
    );
  } catch (e) {
    throw new AcmeError(e.message, e.problemType, e.status);
  }
}

export function buildTlsAlpn01CertPem(
  domain: string,
  token: string,
  thumbprint: string,
): { certPem: string; keyPem: string; digest: u8[] } throws AcmeError {
  try {
    return __acmeBuildTlsAlpn01CertPem(domain, token, thumbprint);
  } catch (e) {
    throw new AcmeError(e.message, e.problemType, e.status);
  }
}

export function parseCertExpiryMs(certPem: string): i64 throws AcmeError {
  try {
    return __acmeParseCertExpiryMs(certPem);
  } catch (e) {
    throw new AcmeError(e.message, e.problemType, e.status);
  }
}

export function acmeStatus(): AcmeStatus | null {
  __acmeUsed();
  return __acmeGlobalStatus();
}

export function acmeHealthCheck(
  name?: string,
  manager?: AcmeManager,
): {
  name: string;
  run: () => Promise<boolean>;
  timeout?: i64;
  live?: boolean;
} {
  const checkName = name ?? "acme";
  __acmeUsed();
  if (manager !== null && manager !== undefined) {
    return manager.healthCheck(checkName);
  }
  return __acmeHealthCheckFor(checkName);
}
