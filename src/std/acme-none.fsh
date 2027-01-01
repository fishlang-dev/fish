// Stubs for serve() when a program does not use ACME automatic HTTPS certificates.

type __AcmeHandle = {
  active: boolean;
};

async function __acmePrepare(
  _options: AcmeOptions,
  _stop: AbortSignal,
): Promise<__AcmeHandle> throws IoError {
  throw new IoError("ACME automatic HTTPS support is not loaded");
}

function __acmeCertPem(_handle: Ref<__AcmeHandle>): string {
  return "";
}

function __acmeKeyPem(_handle: Ref<__AcmeHandle>): string {
  return "";
}

function __acmeChallengeResponse(
  _handle: Ref<__AcmeHandle>,
  _req: Ref<Request>,
): Response | null {
  return null;
}

async function __acmeStartRenewal(
  _handle: __AcmeHandle,
  _listeners: TlsListener[],
  _ca: string,
  _clientAuthMode: string,
  _stop: AbortSignal,
): Promise<void> {}

function __acmeCloneHandle(handle: Ref<__AcmeHandle>): __AcmeHandle {
  return { active: handle.active };
}

function __acmeHandleStatus(_handle: Ref<__AcmeHandle>): AcmeStatus {
  return {
    ok: false,
    domains: [],
    expiresAt: 0,
    lastRenewedAt: 0,
    lastError: null,
    renewals: 0,
    failures: 0,
  };
}

function __acmeStopHandle(_handle: Ref<__AcmeHandle>): void {}
