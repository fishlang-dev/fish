// Pure-Fish TLS 1.3 (RFC 8446) client and server, X.509 DER parser and chain verifier,
// ALPN negotiation, KeyUpdate, and PSK / NewSessionTicket session resumption.
// Built exclusively on std:crypto_fish and std:crypto randomBytes with zero foreign declarations.

import { randomBytes } from "std:crypto";
import {
  aesGcmOpen,
  aesGcmSeal,
  chacha20Poly1305Open,
  chacha20Poly1305Seal,
  ctEqBytes,
  ctZeroize,
  ed25519PublicKey,
  ed25519Sign,
  ed25519Verify,
  fishHkdfExpand,
  fishHkdfExtract,
  fishHmac,
  fishSha256,
  p256Ecdh,
  p256PublicKey,
  p256Sign,
  p256Verify,
  rsaVerifyPkcs1v15,
  rsaVerifyPss,
  Sha256State,
  x25519PublicKey,
  x25519SharedSecret,
  type FishHashAlg,
} from "std:crypto_fish";

// ============================================================================
// Protocol Constants (RFC 8446)
// ============================================================================

export const TLS_AES_128_GCM_SHA256: u16 = 0x1301 as u16;
export const TLS_CHACHA20_POLY1305_SHA256: u16 = 0x1303 as u16;

export const TLS_GROUP_X25519: u16 = 0x001d as u16;
export const TLS_GROUP_SECP256R1: u16 = 0x0017 as u16;

export const TLS_SIG_ECDSA_SECP256R1_SHA256: u16 = 0x0403 as u16;
export const TLS_SIG_RSA_PSS_RSAE_SHA256: u16 = 0x0804 as u16;
export const TLS_SIG_RSA_PSS_RSAE_SHA384: u16 = 0x0805 as u16;
export const TLS_SIG_RSA_PSS_RSAE_SHA512: u16 = 0x0806 as u16;
export const TLS_SIG_ED25519: u16 = 0x0807 as u16;
export const TLS_SIG_RSA_PSS_PSS_SHA256: u16 = 0x0809 as u16;
export const TLS_SIG_RSA_PSS_PSS_SHA384: u16 = 0x080a as u16;
export const TLS_SIG_RSA_PSS_PSS_SHA512: u16 = 0x080b as u16;

const RECORD_CHANGE_CIPHER_SPEC: u8 = 20 as u8;
const RECORD_ALERT: u8 = 21 as u8;
const RECORD_HANDSHAKE: u8 = 22 as u8;
const RECORD_APPLICATION_DATA: u8 = 23 as u8;

const HS_CLIENT_HELLO: u8 = 1 as u8;
const HS_SERVER_HELLO: u8 = 2 as u8;
const HS_NEW_SESSION_TICKET: u8 = 4 as u8;
const HS_ENCRYPTED_EXTENSIONS: u8 = 8 as u8;
const HS_CERTIFICATE: u8 = 11 as u8;
const HS_CERTIFICATE_VERIFY: u8 = 15 as u8;
const HS_FINISHED: u8 = 20 as u8;
const HS_KEY_UPDATE: u8 = 24 as u8;

const EXT_SERVER_NAME: u16 = 0x0000 as u16;
const EXT_SUPPORTED_GROUPS: u16 = 0x000a as u16;
const EXT_SIGNATURE_ALGORITHMS: u16 = 0x000d as u16;
const EXT_ALPN: u16 = 0x0010 as u16;
const EXT_PRE_SHARED_KEY: u16 = 0x0029 as u16;
const EXT_SUPPORTED_VERSIONS: u16 = 0x002b as u16;
const EXT_PSK_KEY_EXCHANGE_MODES: u16 = 0x002d as u16;
const EXT_KEY_SHARE: u16 = 0x0033 as u16;

const ALERT_WARNING: u8 = 1 as u8;
const ALERT_FATAL: u8 = 2 as u8;

export const ALERT_CLOSE_NOTIFY: u8 = 0 as u8;
export const ALERT_UNEXPECTED_MESSAGE: u8 = 10 as u8;
export const ALERT_BAD_RECORD_MAC: u8 = 20 as u8;
export const ALERT_RECORD_OVERFLOW: u8 = 22 as u8;
export const ALERT_HANDSHAKE_FAILURE: u8 = 40 as u8;
export const ALERT_BAD_CERTIFICATE: u8 = 42 as u8;
export const ALERT_CERTIFICATE_EXPIRED: u8 = 45 as u8;
export const ALERT_ILLEGAL_PARAMETER: u8 = 47 as u8;
export const ALERT_UNKNOWN_CA: u8 = 48 as u8;
export const ALERT_DECODE_ERROR: u8 = 50 as u8;
export const ALERT_DECRYPT_ERROR: u8 = 51 as u8;
export const ALERT_PROTOCOL_VERSION: u8 = 70 as u8;
export const ALERT_INTERNAL_ERROR: u8 = 80 as u8;
export const ALERT_USER_CANCELED: u8 = 90 as u8;
export const ALERT_MISSING_EXTENSION: u8 = 109 as u8;
export const ALERT_UNSUPPORTED_EXTENSION: u8 = 110 as u8;
export const ALERT_NO_APPLICATION_PROTOCOL: u8 = 120 as u8;

const MAX_TLS_SEQ: u64 = (0 as u64).wrappingSub(1 as u64);
const MAX_PLAINTEXT_RECORD: usize = 16384;
const MAX_CIPHERTEXT_RECORD: usize = 16640;
const MAX_CERT_CHAIN_LEN: usize = 10;
const MAX_HANDSHAKE_CCS: usize = 2;
const MAX_TICKET_LIFETIME_SECS: u32 = 604800 as u32;
const AEAD_TAG_LEN: usize = 16;
const TLS_VERSION_13: u16 = 0x0304 as u16;
const TLS_LEGACY_VERSION: u16 = 0x0303 as u16;
const TLS_RECORD_LEGACY_INIT: u16 = 0x0301 as u16;
const PSK_DHE_KE: u8 = 1 as u8;

// RFC 8446 Section 4.1.3 HelloRetryRequest sentinel random value.
const HRR_SENTINEL_RANDOM: u8[] = [
  0xcf as u8, 0x21 as u8, 0xad as u8, 0x74 as u8,
  0xe5 as u8, 0x9a as u8, 0x61 as u8, 0x11 as u8,
  0xbe as u8, 0x1d as u8, 0x8c as u8, 0x02 as u8,
  0x1e as u8, 0x65 as u8, 0xb8 as u8, 0x91 as u8,
  0xc2 as u8, 0xa2 as u8, 0x11 as u8, 0x16 as u8,
  0x7a as u8, 0xbb as u8, 0x8c as u8, 0x5e as u8,
  0x07 as u8, 0x9e as u8, 0x09 as u8, 0xe2 as u8,
  0xc8 as u8, 0xa8 as u8, 0x33 as u8, 0x9c as u8,
];

// ============================================================================
// Errors
// ============================================================================

export class TlsError extends Error {
  readonly code: string;
  readonly alert: u8;

  constructor(code: string, message: string, alert: u8 = ALERT_INTERNAL_ERROR) {
    super(message);
    this.code = code;
    this.alert = alert;
  }
}

export function cipherSuiteName(suite: u16): string {
  if (suite === TLS_CHACHA20_POLY1305_SHA256) {
    return "TLS_CHACHA20_POLY1305_SHA256";
  }
  if (suite === TLS_AES_128_GCM_SHA256) {
    return "TLS_AES_128_GCM_SHA256";
  }
  return "UNKNOWN_0x" + String(suite);
}

// ============================================================================
// Byte Encoding and Bounds-Checked Decoding Helpers
// ============================================================================

function asciiBytes(s: string): u8[] {
  return new TextEncoder().encode(s);
}

function bytesToAscii(b: Ref<u8[]>): string {
  return new TextDecoder().decode(b);
}

function concatBytes(parts: Ref<u8[][]>): u8[] {
  let total: usize = 0;
  for (let i: usize = 0; i < parts.length; i++) total += parts[i]!.length;
  let out: u8[] = new Array(total as i64).fill(0 as u8);
  let off: usize = 0;
  for (let i: usize = 0; i < parts.length; i++) {
    const p: Ref<u8[]> = parts[i]!;
    for (let j: usize = 0; j < p.length; j++) {
      out[off] = p[j]!;
      off += 1;
    }
  }
  return out;
}

function sliceBytes(b: Ref<u8[]>, start: usize, end: usize): u8[] {
  if (start >= end || start >= b.length) return [];
  const clampedEnd = end > b.length ? b.length : end;
  const len = clampedEnd - start;
  let out: u8[] = new Array(len as i64).fill(0 as u8);
  for (let i: usize = 0; i < len; i++) out[i] = b[start + i]!;
  return out;
}

function allZeros(b: Ref<u8[]>): boolean {
  let acc: u8 = 0 as u8;
  for (let i: usize = 0; i < b.length; i++) {
    acc = (acc | b[i]!) as u8;
  }
  return blackBox(acc) === (0 as u8);
}

class ByteWriter {
  buf: u8[];

  constructor() {
    this.buf = [];
  }

  writeU8(this: Mut<this>, v: u8): void {
    this.buf.push(v);
  }

  writeU16(this: Mut<this>, v: u16): void {
    this.buf.push(((v >> (8 as u16)) & (0xff as u16)) as u8);
    this.buf.push((v & (0xff as u16)) as u8);
  }

  writeU24(this: Mut<this>, v: u32): void {
    this.buf.push(((v >> (16 as u32)) & (0xff as u32)) as u8);
    this.buf.push(((v >> (8 as u32)) & (0xff as u32)) as u8);
    this.buf.push((v & (0xff as u32)) as u8);
  }

  writeU32(this: Mut<this>, v: u32): void {
    this.buf.push(((v >> (24 as u32)) & (0xff as u32)) as u8);
    this.buf.push(((v >> (16 as u32)) & (0xff as u32)) as u8);
    this.buf.push(((v >> (8 as u32)) & (0xff as u32)) as u8);
    this.buf.push((v & (0xff as u32)) as u8);
  }

  writeBytes(this: Mut<this>, data: Ref<u8[]>): void {
    for (let i: usize = 0; i < data.length; i++) {
      this.buf.push(data[i]!);
    }
  }

  writeVec8(this: Mut<this>, data: Ref<u8[]>): void {
    assert(data.length <= 255, "TLS vector8 exceeds 255 bytes");
    this.writeU8(data.length as u8);
    this.writeBytes(data);
  }

  writeVec16(this: Mut<this>, data: Ref<u8[]>): void {
    assert(data.length <= 65535, "TLS vector16 exceeds 65535 bytes");
    this.writeU16(data.length as u16);
    this.writeBytes(data);
  }

  writeVec24(this: Mut<this>, data: Ref<u8[]>): void {
    assert(data.length <= 16777215, "TLS vector24 exceeds 16777215 bytes");
    this.writeU24(data.length as u32);
    this.writeBytes(data);
  }

  toBytes(): u8[] {
    return this.buf.clone();
  }
}

class ByteReader {
  buf: u8[];
  pos: usize;

  constructor(buf: u8[]) {
    this.buf = buf;
    this.pos = 0;
  }

  remaining(): usize {
    return this.buf.length - this.pos;
  }

  eof(): boolean {
    return this.pos >= this.buf.length;
  }

  readU8(this: Mut<this>): u8 throws TlsError {
    if (this.pos + 1 > this.buf.length) {
      throw new TlsError("decode_error", "unexpected end of TLS data", ALERT_DECODE_ERROR);
    }
    const v = this.buf[this.pos]!;
    this.pos += 1;
    return v;
  }

  readU16(this: Mut<this>): u16 throws TlsError {
    if (this.pos + 2 > this.buf.length) {
      throw new TlsError("decode_error", "unexpected end of TLS u16", ALERT_DECODE_ERROR);
    }
    const hi = this.buf[this.pos]! as u16;
    const lo = this.buf[this.pos + 1]! as u16;
    this.pos += 2;
    return ((hi << (8 as u16)) | lo) as u16;
  }

  readU24(this: Mut<this>): u32 throws TlsError {
    if (this.pos + 3 > this.buf.length) {
      throw new TlsError("decode_error", "unexpected end of TLS u24", ALERT_DECODE_ERROR);
    }
    const b0 = this.buf[this.pos]! as u32;
    const b1 = this.buf[this.pos + 1]! as u32;
    const b2 = this.buf[this.pos + 2]! as u32;
    this.pos += 3;
    return ((b0 << (16 as u32)) | (b1 << (8 as u32)) | b2) as u32;
  }

  readU32(this: Mut<this>): u32 throws TlsError {
    if (this.pos + 4 > this.buf.length) {
      throw new TlsError("decode_error", "unexpected end of TLS u32", ALERT_DECODE_ERROR);
    }
    const b0 = this.buf[this.pos]! as u32;
    const b1 = this.buf[this.pos + 1]! as u32;
    const b2 = this.buf[this.pos + 2]! as u32;
    const b3 = this.buf[this.pos + 3]! as u32;
    this.pos += 4;
    return (
      (b0 << (24 as u32)) |
      (b1 << (16 as u32)) |
      (b2 << (8 as u32)) |
      b3
    ) as u32;
  }

  readBytes(this: Mut<this>, len: usize): u8[] throws TlsError {
    if (len > this.buf.length - this.pos) {
      throw new TlsError("decode_error", "unexpected end of TLS slice", ALERT_DECODE_ERROR);
    }
    const out = sliceBytes(this.buf, this.pos, this.pos + len);
    this.pos += len;
    return out;
  }

  readVec8(this: Mut<this>): u8[] throws TlsError {
    const len = this.readU8() as usize;
    return this.readBytes(len);
  }

  readVec16(this: Mut<this>): u8[] throws TlsError {
    const len = this.readU16() as usize;
    return this.readBytes(len);
  }

  readVec24(this: Mut<this>): u8[] throws TlsError {
    const len = this.readU24() as usize;
    return this.readBytes(len);
  }
}

// ============================================================================
// ASN.1 DER Parser and X.509 Certificate Parser / Verifier / Builder
// ============================================================================

const MAX_DER_DEPTH: usize = 32;

type DerTlv = {
  tag: u8;
  headerStart: usize;
  valueStart: usize;
  valueEnd: usize;
  nextOff: usize;
};

function parseDerTlv(
  buf: Ref<u8[]>,
  off: usize,
  end: usize,
  depth: usize,
): DerTlv throws TlsError {
  if (depth > MAX_DER_DEPTH) {
    throw new TlsError("bad_certificate", "DER nesting depth exceeded", ALERT_BAD_CERTIFICATE);
  }
  if (off >= end || end > buf.length) {
    throw new TlsError("bad_certificate", "truncated DER element", ALERT_BAD_CERTIFICATE);
  }
  const tag = buf[off]!;
  if (off + 1 >= end) {
    throw new TlsError("bad_certificate", "truncated DER length", ALERT_BAD_CERTIFICATE);
  }
  const lenByte = buf[off + 1]!;
  let valueStart: usize = off + 2;
  let valueLen: usize = 0;
  if ((lenByte & (0x80 as u8)) === (0 as u8)) {
    valueLen = lenByte as usize;
  } else {
    const numOctets = (lenByte & (0x7f as u8)) as usize;
    if (numOctets === 0 || numOctets > 4) {
      throw new TlsError("bad_certificate", "invalid DER length encoding", ALERT_BAD_CERTIFICATE);
    }
    if (off + 2 + numOctets > end) {
      throw new TlsError("bad_certificate", "truncated DER long length", ALERT_BAD_CERTIFICATE);
    }
    // Reject non-minimal leading zero in DER length.
    if (buf[off + 2]! === (0 as u8)) {
      throw new TlsError("bad_certificate", "non-canonical DER length", ALERT_BAD_CERTIFICATE);
    }
    let acc: usize = 0;
    for (let i: usize = 0; i < numOctets; i++) {
      acc = (acc << 8) | (buf[off + 2 + i]! as usize);
    }
    if (acc < 128) {
      throw new TlsError("bad_certificate", "non-minimal DER long length", ALERT_BAD_CERTIFICATE);
    }
    valueLen = acc;
    valueStart = off + 2 + numOctets;
  }
  if (valueLen > end - valueStart) {
    throw new TlsError("bad_certificate", "DER length exceeds container bounds", ALERT_BAD_CERTIFICATE);
  }
  const valueEnd = valueStart + valueLen;
  return {
    tag,
    headerStart: off,
    valueStart,
    valueEnd,
    nextOff: valueEnd,
  };
}

function expectDerTag(
  buf: Ref<u8[]>,
  off: usize,
  end: usize,
  expectedTag: u8,
  depth: usize,
): DerTlv throws TlsError {
  const tlv = parseDerTlv(buf, off, end, depth);
  if (tlv.tag !== expectedTag) {
    throw new TlsError(
      "bad_certificate",
      "unexpected DER tag: expected " + String(expectedTag) + ", got " + String(tlv.tag),
      ALERT_BAD_CERTIFICATE,
    );
  }
  return tlv;
}

function decodeDerOid(buf: Ref<u8[]>, start: usize, end: usize): string throws TlsError {
  if (start >= end || end > buf.length) {
    throw new TlsError("bad_certificate", "empty DER OID", ALERT_BAD_CERTIFICATE);
  }
  const first = buf[start]! as u64;
  let arc0: u64 = 0 as u64;
  let arc1: u64 = 0 as u64;
  if (first < (40 as u64)) {
    arc0 = 0 as u64;
    arc1 = first;
  } else if (first < (80 as u64)) {
    arc0 = 1 as u64;
    arc1 = first - (40 as u64);
  } else {
    arc0 = 2 as u64;
    arc1 = first - (80 as u64);
  }
  let out = String(arc0) + "." + String(arc1);
  let pos = start + 1;
  while (pos < end) {
    // Base-128 VLQ: reject non-canonical leading 0x80.
    if (buf[pos]! === (0x80 as u8)) {
      throw new TlsError("bad_certificate", "non-canonical DER OID arc", ALERT_BAD_CERTIFICATE);
    }
    let val: u64 = 0 as u64;
    let count: usize = 0;
    let done = false;
    while (pos < end) {
      const b = buf[pos]!;
      pos += 1;
      count += 1;
      if (count > 9) {
        throw new TlsError("bad_certificate", "DER OID arc overflow", ALERT_BAD_CERTIFICATE);
      }
      val = (val << (7 as u64)) | ((b & (0x7f as u8)) as u64);
      if ((b & (0x80 as u8)) === (0 as u8)) {
        done = true;
        break;
      }
    }
    if (!done) {
      throw new TlsError("bad_certificate", "truncated DER OID arc", ALERT_BAD_CERTIFICATE);
    }
    out = out + "." + String(val);
  }
  return out;
}

function decodeDerBitString(
  buf: Ref<u8[]>,
  tlv: Ref<DerTlv>,
): u8[] throws TlsError {
  if (tlv.valueEnd <= tlv.valueStart) {
    throw new TlsError("bad_certificate", "empty DER BIT STRING", ALERT_BAD_CERTIFICATE);
  }
  const unusedBits = buf[tlv.valueStart]!;
  if (unusedBits > (7 as u8)) {
    throw new TlsError("bad_certificate", "invalid BIT STRING unused bits", ALERT_BAD_CERTIFICATE);
  }
  if (unusedBits !== (0 as u8) && tlv.valueEnd === tlv.valueStart + 1) {
    throw new TlsError("bad_certificate", "invalid empty BIT STRING with unused bits", ALERT_BAD_CERTIFICATE);
  }
  return sliceBytes(buf, tlv.valueStart + 1, tlv.valueEnd);
}

function decodeDerPositiveInt(buf: Ref<u8[]>, tlv: Ref<DerTlv>): u8[] throws TlsError {
  if (tlv.valueEnd <= tlv.valueStart) {
    throw new TlsError("bad_certificate", "empty DER INTEGER", ALERT_BAD_CERTIFICATE);
  }
  const first = buf[tlv.valueStart]!;
  if ((first & (0x80 as u8)) !== (0 as u8)) {
    throw new TlsError("bad_certificate", "negative DER INTEGER", ALERT_BAD_CERTIFICATE);
  }
  const len = tlv.valueEnd - tlv.valueStart;
  if (len > 1 && first === (0 as u8) && (buf[tlv.valueStart + 1]! & (0x80 as u8)) === (0 as u8)) {
    throw new TlsError("bad_certificate", "non-canonical DER INTEGER", ALERT_BAD_CERTIFICATE);
  }
  const start = len > 1 && first === (0 as u8) ? tlv.valueStart + 1 : tlv.valueStart;
  return sliceBytes(buf, start, tlv.valueEnd);
}

function decodeDerSmallInt(buf: Ref<u8[]>, tlv: Ref<DerTlv>): i64 throws TlsError {
  const bytes = decodeDerPositiveInt(buf, tlv);
  if (bytes.length > 7) {
    throw new TlsError("bad_certificate", "DER integer too large", ALERT_BAD_CERTIFICATE);
  }
  let v: i64 = 0;
  for (let i: usize = 0; i < bytes.length; i++) {
    v = (v << 8) | (bytes[i]! as i64);
  }
  return v;
}

function parseDigits(buf: Ref<u8[]>, start: usize, len: usize): i64 throws TlsError {
  let acc: i64 = 0;
  for (let i: usize = 0; i < len; i++) {
    const c = buf[start + i]!;
    if (c < (48 as u8) || c > (57 as u8)) {
      throw new TlsError("bad_certificate", "invalid digit in ASN.1 time", ALERT_BAD_CERTIFICATE);
    }
    acc = acc * 10 + ((c - (48 as u8)) as i64);
  }
  return acc;
}

// Converts UTC calendar date to Unix epoch milliseconds using Howard Hinnant's civil algorithm.
function utcToEpochMs(
  year: i64,
  month: i64,
  day: i64,
  hour: i64,
  minute: i64,
  second: i64,
): i64 throws TlsError {
  if (
    month < 1 ||
    month > 12 ||
    day < 1 ||
    day > 31 ||
    hour < 0 ||
    hour > 23 ||
    minute < 0 ||
    minute > 59 ||
    second < 0 ||
    second > 60
  ) {
    throw new TlsError("bad_certificate", "out-of-range ASN.1 time component", ALERT_BAD_CERTIFICATE);
  }
  const y = month <= 2 ? year - 1 : year;
  const era = y >= 0 ? y / 400 : (y - 399) / 400;
  const yoe = y - era * 400;
  const mp = month > 2 ? month - 3 : month + 9;
  const doy = (153 * mp + 2) / 5 + day - 1;
  const doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
  const days = era * 146097 + doe - 719468;
  const secs = days * 86400 + hour * 3600 + minute * 60 + second;
  return secs * 1000;
}

function parseAsn1Time(buf: Ref<u8[]>, tlv: Ref<DerTlv>): i64 throws TlsError {
  const len = tlv.valueEnd - tlv.valueStart;
  if (tlv.tag === (0x17 as u8)) {
    // UTCTime: YYMMDDHHMMSSZ (13 bytes)
    if (len !== 13 || buf[tlv.valueEnd - 1]! !== (90 as u8)) {
      throw new TlsError("bad_certificate", "invalid UTCTime format", ALERT_BAD_CERTIFICATE);
    }
    const yy = parseDigits(buf, tlv.valueStart, 2);
    const year = yy >= 50 ? 1900 + yy : 2000 + yy;
    const month = parseDigits(buf, tlv.valueStart + 2, 2);
    const day = parseDigits(buf, tlv.valueStart + 4, 2);
    const hour = parseDigits(buf, tlv.valueStart + 6, 2);
    const minute = parseDigits(buf, tlv.valueStart + 8, 2);
    const second = parseDigits(buf, tlv.valueStart + 10, 2);
    return utcToEpochMs(year, month, day, hour, minute, second);
  }
  if (tlv.tag === (0x18 as u8)) {
    // GeneralizedTime: YYYYMMDDHHMMSSZ (15 bytes)
    if (len !== 15 || buf[tlv.valueEnd - 1]! !== (90 as u8)) {
      throw new TlsError("bad_certificate", "invalid GeneralizedTime format", ALERT_BAD_CERTIFICATE);
    }
    const year = parseDigits(buf, tlv.valueStart, 4);
    const month = parseDigits(buf, tlv.valueStart + 4, 2);
    const day = parseDigits(buf, tlv.valueStart + 6, 2);
    const hour = parseDigits(buf, tlv.valueStart + 8, 2);
    const minute = parseDigits(buf, tlv.valueStart + 10, 2);
    const second = parseDigits(buf, tlv.valueStart + 12, 2);
    return utcToEpochMs(year, month, day, hour, minute, second);
  }
  throw new TlsError("bad_certificate", "expected UTCTime or GeneralizedTime", ALERT_BAD_CERTIFICATE);
}

type ParsedName = {
  text: string;
  commonName: string;
};

function oidAttrLabel(oid: string): string {
  if (oid === "2.5.4.3") return "CN";
  if (oid === "2.5.4.6") return "C";
  if (oid === "2.5.4.7") return "L";
  if (oid === "2.5.4.8") return "ST";
  if (oid === "2.5.4.10") return "O";
  if (oid === "2.5.4.11") return "OU";
  return oid;
}

function parseX509Name(
  buf: Ref<u8[]>,
  seq: Ref<DerTlv>,
  depth: usize,
): ParsedName throws TlsError {
  let pos = seq.valueStart;
  let parts: string[] = [];
  let commonName = "";
  while (pos < seq.valueEnd) {
    const rdnSet = expectDerTag(buf, pos, seq.valueEnd, 0x31 as u8, depth + 1);
    let rPos = rdnSet.valueStart;
    while (rPos < rdnSet.valueEnd) {
      const atv = expectDerTag(buf, rPos, rdnSet.valueEnd, 0x30 as u8, depth + 2);
      const oidTlv = expectDerTag(buf, atv.valueStart, atv.valueEnd, 0x06 as u8, depth + 3);
      const oid = decodeDerOid(buf, oidTlv.valueStart, oidTlv.valueEnd);
      const valTlv = parseDerTlv(buf, oidTlv.nextOff, atv.valueEnd, depth + 3);
      const valStr = bytesToAscii(sliceBytes(buf, valTlv.valueStart, valTlv.valueEnd));
      if (oid === "2.5.4.3") commonName = valStr.clone();
      parts.push(oidAttrLabel(oid) + "=" + valStr);
      rPos = atv.nextOff;
    }
    pos = rdnSet.nextOff;
  }
  return { text: parts.join(", "), commonName };
}

type ParsedAlgId = {
  oid: string;
  paramOid: string;
  pssHash: FishHashAlg | null;
  pssSaltLen: i64;
};

function hashAlgFromOid(oid: string): FishHashAlg | null {
  if (oid === "2.16.840.1.101.3.4.2.1") return "sha256";
  if (oid === "2.16.840.1.101.3.4.2.2") return "sha384";
  if (oid === "2.16.840.1.101.3.4.2.3") return "sha512";
  return null;
}

function parseDerBooleanStrict(buf: Ref<u8[]>, tlv: Ref<DerTlv>): boolean throws TlsError {
  if (tlv.tag !== (0x01 as u8) || tlv.valueEnd - tlv.valueStart !== 1) {
    throw new TlsError("bad_certificate", "invalid DER BOOLEAN length", ALERT_BAD_CERTIFICATE);
  }
  const v = buf[tlv.valueStart]!;
  if (v === (0x00 as u8)) return false;
  if (v === (0xff as u8)) return true;
  throw new TlsError("bad_certificate", "non-canonical DER BOOLEAN value", ALERT_BAD_CERTIFICATE);
}

function parseAlgorithmIdentifier(
  buf: Ref<u8[]>,
  seq: Ref<DerTlv>,
  depth: usize,
): ParsedAlgId throws TlsError {
  const oidTlv = expectDerTag(buf, seq.valueStart, seq.valueEnd, 0x06 as u8, depth + 1);
  const oid = decodeDerOid(buf, oidTlv.valueStart, oidTlv.valueEnd);
  let paramOid = "";
  let pssHash: FishHashAlg | null = null;
  let pssSaltLen: i64 = 20;
  if (oidTlv.nextOff < seq.valueEnd) {
    const paramTlv = parseDerTlv(buf, oidTlv.nextOff, seq.valueEnd, depth + 1);
    if (paramTlv.tag === (0x06 as u8)) {
      paramOid = decodeDerOid(buf, paramTlv.valueStart, paramTlv.valueEnd);
    } else if (oid === "1.2.840.113549.1.1.10" && paramTlv.tag === (0x30 as u8)) {
      // RSASSA-PSS-params SEQUENCE
      let pPos = paramTlv.valueStart;
      while (pPos < paramTlv.valueEnd) {
        const field = parseDerTlv(buf, pPos, paramTlv.valueEnd, depth + 2);
        if (field.tag === (0xa0 as u8)) {
          const hashSeq = expectDerTag(buf, field.valueStart, field.valueEnd, 0x30 as u8, depth + 3);
          const hOid = expectDerTag(buf, hashSeq.valueStart, hashSeq.valueEnd, 0x06 as u8, depth + 4);
          const parsedHash = hashAlgFromOid(decodeDerOid(buf, hOid.valueStart, hOid.valueEnd));
          if (parsedHash === null) {
            throw new TlsError("bad_certificate", "unsupported or weak RSA-PSS hash OID", ALERT_BAD_CERTIFICATE);
          }
          pssHash = parsedHash;
        } else if (field.tag === (0xa2 as u8)) {
          const saltInt = expectDerTag(buf, field.valueStart, field.valueEnd, 0x02 as u8, depth + 3);
          pssSaltLen = decodeDerSmallInt(buf, saltInt);
        }
        pPos = field.nextOff;
      }
    }
  }
  if (oid === "1.2.840.113549.1.1.10" && pssHash === null) {
    throw new TlsError("bad_certificate", "RSA-PSS without SHA-256/384/512 hash is rejected", ALERT_BAD_CERTIFICATE);
  }
  return { oid, paramOid, pssHash, pssSaltLen };
}

export type X509PublicKey =
  | { kind: "ed25519"; key: u8[] }
  | { kind: "p256"; key: u8[] }
  | { kind: "rsa"; n: u8[]; e: u8[] };

export type X509Certificate = {
  rawDer: u8[];
  tbsRaw: u8[];
  version: i64;
  serialNumber: u8[];
  sigAlgOid: string;
  sigPssHash: FishHashAlg | null;
  sigPssSaltLen: i64;
  issuerRaw: u8[];
  issuer: string;
  subjectRaw: u8[];
  subject: string;
  commonName: string;
  notBeforeMs: i64;
  notAfterMs: i64;
  publicKey: X509PublicKey;
  hasSanExtension: boolean;
  dnsNames: string[];
  ipAddresses: string[];
  isCa: boolean;
  hasBasicConstraints: boolean;
  pathLenConstraint: i64;
  hasKeyUsage: boolean;
  keyUsageDigitalSignature: boolean;
  keyUsageKeyCertSign: boolean;
  signatureValue: u8[];
  fingerprint256: string;
};

function parseSpki(
  buf: Ref<u8[]>,
  spkiSeq: Ref<DerTlv>,
  depth: usize,
): X509PublicKey throws TlsError {
  const algSeq = expectDerTag(buf, spkiSeq.valueStart, spkiSeq.valueEnd, 0x30 as u8, depth + 1);
  const alg = parseAlgorithmIdentifier(buf, algSeq, depth + 1);
  const keyBitsTlv = expectDerTag(buf, algSeq.nextOff, spkiSeq.valueEnd, 0x03 as u8, depth + 1);
  if (keyBitsTlv.nextOff !== spkiSeq.valueEnd) {
    throw new TlsError("bad_certificate", "trailing data in SubjectPublicKeyInfo", ALERT_BAD_CERTIFICATE);
  }
  const keyBytes = decodeDerBitString(buf, keyBitsTlv);
  if (alg.oid === "1.3.101.112") {
    if (keyBytes.length !== 32) {
      throw new TlsError("bad_certificate", "invalid Ed25519 public key length", ALERT_BAD_CERTIFICATE);
    }
    return { kind: "ed25519", key: keyBytes };
  }
  if (alg.oid === "1.2.840.10045.2.1") {
    if (alg.paramOid !== "1.2.840.10045.3.1.7") {
      throw new TlsError("bad_certificate", "unsupported EC curve OID: " + alg.paramOid, ALERT_BAD_CERTIFICATE);
    }
    if (keyBytes.length !== 65 || keyBytes[0]! !== (0x04 as u8)) {
      throw new TlsError("bad_certificate", "invalid P-256 uncompressed public key", ALERT_BAD_CERTIFICATE);
    }
    return { kind: "p256", key: keyBytes };
  }
  if (alg.oid === "1.2.840.113549.1.1.1") {
    const rsaSeq = expectDerTag(keyBytes, 0, keyBytes.length, 0x30 as u8, depth + 2);
    if (rsaSeq.nextOff !== keyBytes.length) {
      throw new TlsError("bad_certificate", "trailing data in RSAPublicKey", ALERT_BAD_CERTIFICATE);
    }
    const nTlv = expectDerTag(keyBytes, rsaSeq.valueStart, rsaSeq.valueEnd, 0x02 as u8, depth + 3);
    const eTlv = expectDerTag(keyBytes, nTlv.nextOff, rsaSeq.valueEnd, 0x02 as u8, depth + 3);
    if (eTlv.nextOff !== rsaSeq.valueEnd) {
      throw new TlsError("bad_certificate", "trailing fields in RSAPublicKey", ALERT_BAD_CERTIFICATE);
    }
    const n = decodeDerPositiveInt(keyBytes, nTlv);
    const e = decodeDerPositiveInt(keyBytes, eTlv);
    return { kind: "rsa", n, e };
  }
  throw new TlsError("bad_certificate", "unsupported public key OID: " + alg.oid, ALERT_BAD_CERTIFICATE);
}

function formatIpv4(b: Ref<u8[]>, start: usize): string {
  return (
    String(b[start]!) +
    "." +
    String(b[start + 1]!) +
    "." +
    String(b[start + 2]!) +
    "." +
    String(b[start + 3]!)
  );
}

function hexByte(b: u8): string {
  const digits = "0123456789abcdef";
  const hi = ((b >> (4 as u8)) & (0x0f as u8)) as i64;
  const lo = (b & (0x0f as u8)) as i64;
  return digits.slice(hi, hi + 1) + digits.slice(lo, lo + 1);
}

function formatIpv6(b: Ref<u8[]>, start: usize): string {
  let parts: string[] = [];
  for (let i: usize = 0; i < 16; i += 2) {
    parts.push(hexByte(b[start + i]!) + hexByte(b[start + i + 1]!));
  }
  return parts.join(":");
}

export function parseX509Certificate(der: Ref<u8[]>): X509Certificate throws TlsError {
  if (der.length === 0) {
    throw new TlsError("bad_certificate", "empty certificate DER", ALERT_BAD_CERTIFICATE);
  }
  const certSeq = expectDerTag(der, 0, der.length, 0x30 as u8, 0);
  if (certSeq.nextOff !== der.length) {
    throw new TlsError("bad_certificate", "trailing bytes after X.509 Certificate", ALERT_BAD_CERTIFICATE);
  }

  const tbsSeq = expectDerTag(der, certSeq.valueStart, certSeq.valueEnd, 0x30 as u8, 1);
  const tbsRaw = sliceBytes(der, tbsSeq.headerStart, tbsSeq.valueEnd);

  const outerSigAlgSeq = expectDerTag(der, tbsSeq.nextOff, certSeq.valueEnd, 0x30 as u8, 1);
  const outerSigAlgRaw = sliceBytes(der, outerSigAlgSeq.headerStart, outerSigAlgSeq.valueEnd);
  const outerSigAlg = parseAlgorithmIdentifier(der, outerSigAlgSeq, 1);

  const sigBitsTlv = expectDerTag(der, outerSigAlgSeq.nextOff, certSeq.valueEnd, 0x03 as u8, 1);
  if (sigBitsTlv.nextOff !== certSeq.valueEnd) {
    throw new TlsError("bad_certificate", "trailing data in X.509 Certificate", ALERT_BAD_CERTIFICATE);
  }
  const signatureValue = decodeDerBitString(der, sigBitsTlv);

  // Parse TBSCertificate fields
  let pos = tbsSeq.valueStart;
  let version: i64 = 1;
  const firstTlv = parseDerTlv(der, pos, tbsSeq.valueEnd, 2);
  if (firstTlv.tag === (0xa0 as u8)) {
    const verInt = expectDerTag(der, firstTlv.valueStart, firstTlv.valueEnd, 0x02 as u8, 3);
    version = decodeDerSmallInt(der, verInt) + 1;
    pos = firstTlv.nextOff;
  }

  const serialTlv = expectDerTag(der, pos, tbsSeq.valueEnd, 0x02 as u8, 2);
  const serialNumber = sliceBytes(der, serialTlv.valueStart, serialTlv.valueEnd);
  pos = serialTlv.nextOff;

  const innerSigAlgSeq = expectDerTag(der, pos, tbsSeq.valueEnd, 0x30 as u8, 2);
  const innerSigAlgRaw = sliceBytes(der, innerSigAlgSeq.headerStart, innerSigAlgSeq.valueEnd);
  const _innerSigAlg = parseAlgorithmIdentifier(der, innerSigAlgSeq, 2);
  if (!ctEqBytes(innerSigAlgRaw, outerSigAlgRaw)) {
    throw new TlsError("bad_certificate", "signatureAlgorithm DER mismatch in X.509", ALERT_BAD_CERTIFICATE);
  }
  pos = innerSigAlgSeq.nextOff;

  const issuerSeq = expectDerTag(der, pos, tbsSeq.valueEnd, 0x30 as u8, 2);
  const issuerRaw = sliceBytes(der, issuerSeq.headerStart, issuerSeq.valueEnd);
  const issuerParsed = parseX509Name(der, issuerSeq, 2);
  pos = issuerSeq.nextOff;

  const validitySeq = expectDerTag(der, pos, tbsSeq.valueEnd, 0x30 as u8, 2);
  const notBeforeTlv = parseDerTlv(der, validitySeq.valueStart, validitySeq.valueEnd, 3);
  const notAfterTlv = parseDerTlv(der, notBeforeTlv.nextOff, validitySeq.valueEnd, 3);
  const notBeforeMs = parseAsn1Time(der, notBeforeTlv);
  const notAfterMs = parseAsn1Time(der, notAfterTlv);
  pos = validitySeq.nextOff;

  const subjectSeq = expectDerTag(der, pos, tbsSeq.valueEnd, 0x30 as u8, 2);
  const subjectRaw = sliceBytes(der, subjectSeq.headerStart, subjectSeq.valueEnd);
  const subjectParsed = parseX509Name(der, subjectSeq, 2);
  pos = subjectSeq.nextOff;

  const spkiSeq = expectDerTag(der, pos, tbsSeq.valueEnd, 0x30 as u8, 2);
  const publicKey = parseSpki(der, spkiSeq, 2);
  pos = spkiSeq.nextOff;

  let hasSanExtension = false;
  let dnsNames: string[] = [];
  let ipAddresses: string[] = [];
  let isCa = false;
  let hasBasicConstraints = false;
  let pathLenConstraint: i64 = -1;
  let hasKeyUsage = false;
  let keyUsageDigitalSignature = false;
  let keyUsageKeyCertSign = false;

  while (pos < tbsSeq.valueEnd) {
    const opt = parseDerTlv(der, pos, tbsSeq.valueEnd, 2);
    if (opt.tag === (0xa3 as u8)) {
      // Extensions SEQUENCE
      const extListSeq = expectDerTag(der, opt.valueStart, opt.valueEnd, 0x30 as u8, 3);
      let ePos = extListSeq.valueStart;
      while (ePos < extListSeq.valueEnd) {
        const extSeq = expectDerTag(der, ePos, extListSeq.valueEnd, 0x30 as u8, 4);
        const extOidTlv = expectDerTag(der, extSeq.valueStart, extSeq.valueEnd, 0x06 as u8, 5);
        const extOid = decodeDerOid(der, extOidTlv.valueStart, extOidTlv.valueEnd);
        let next = parseDerTlv(der, extOidTlv.nextOff, extSeq.valueEnd, 5);
        let isCritical = false;
        if (next.tag === (0x01 as u8)) {
          isCritical = parseDerBooleanStrict(der, next);
          next = parseDerTlv(der, next.nextOff, extSeq.valueEnd, 5);
        }
        if (next.tag !== (0x04 as u8) || next.nextOff !== extSeq.valueEnd) {
          throw new TlsError("bad_certificate", "extension value must be OCTET STRING", ALERT_BAD_CERTIFICATE);
        }
        if (extOid === "2.5.29.17") {
          // SubjectAltName: SEQUENCE OF GeneralName
          hasSanExtension = true;
          const sanSeq = expectDerTag(der, next.valueStart, next.valueEnd, 0x30 as u8, 6);
          let sPos = sanSeq.valueStart;
          while (sPos < sanSeq.valueEnd) {
            const gn = parseDerTlv(der, sPos, sanSeq.valueEnd, 7);
            if (gn.tag === (0x82 as u8)) {
              dnsNames.push(bytesToAscii(sliceBytes(der, gn.valueStart, gn.valueEnd)));
            } else if (gn.tag === (0x87 as u8)) {
              const ipLen = gn.valueEnd - gn.valueStart;
              if (ipLen === 4) {
                ipAddresses.push(formatIpv4(der, gn.valueStart));
              } else if (ipLen === 16) {
                ipAddresses.push(formatIpv6(der, gn.valueStart));
              }
            }
            sPos = gn.nextOff;
          }
        } else if (extOid === "2.5.29.19") {
          // BasicConstraints: SEQUENCE { cA BOOLEAN DEFAULT FALSE, pathLenConstraint INTEGER OPTIONAL }
          hasBasicConstraints = true;
          const bcSeq = expectDerTag(der, next.valueStart, next.valueEnd, 0x30 as u8, 6);
          let bPos = bcSeq.valueStart;
          if (bPos < bcSeq.valueEnd) {
            const firstBc = parseDerTlv(der, bPos, bcSeq.valueEnd, 7);
            if (firstBc.tag === (0x01 as u8)) {
              isCa = parseDerBooleanStrict(der, firstBc);
              bPos = firstBc.nextOff;
            }
          }
          if (bPos < bcSeq.valueEnd) {
            const plTlv = expectDerTag(der, bPos, bcSeq.valueEnd, 0x02 as u8, 7);
            pathLenConstraint = decodeDerSmallInt(der, plTlv);
          }
        } else if (extOid === "2.5.29.15") {
          // KeyUsage: BIT STRING (RFC 5280 Section 4.2.1.3)
          hasKeyUsage = true;
          const kuTlv = expectDerTag(der, next.valueStart, next.valueEnd, 0x03 as u8, 6);
          const kuBytes = decodeDerBitString(der, kuTlv);
          if (kuBytes.length > 0) {
            const b0 = kuBytes[0]!;
            // Bit 0 (0x80) = digitalSignature, Bit 5 (0x04) = keyCertSign
            keyUsageDigitalSignature = (b0 & (0x80 as u8)) !== (0 as u8);
            keyUsageKeyCertSign = (b0 & (0x04 as u8)) !== (0 as u8);
          }
        } else if (isCritical) {
          throw new TlsError(
            "bad_certificate",
            "unrecognized critical X.509 extension: " + extOid,
            ALERT_BAD_CERTIFICATE,
          );
        }
        ePos = extSeq.nextOff;
      }
    }
    pos = opt.nextOff;
  }

  const fpBytes = fishSha256(der);
  const fingerprint256 = fpBytes.toHex();

  return {
    rawDer: der.clone(),
    tbsRaw,
    version,
    serialNumber,
    sigAlgOid: outerSigAlg.oid,
    sigPssHash: outerSigAlg.pssHash,
    sigPssSaltLen: outerSigAlg.pssSaltLen,
    issuerRaw,
    issuer: issuerParsed.text,
    subjectRaw,
    subject: subjectParsed.text,
    commonName: subjectParsed.commonName,
    notBeforeMs,
    notAfterMs,
    publicKey,
    hasSanExtension,
    dnsNames,
    ipAddresses,
    isCa,
    hasBasicConstraints,
    pathLenConstraint,
    hasKeyUsage,
    keyUsageDigitalSignature,
    keyUsageKeyCertSign,
    signatureValue,
    fingerprint256,
  };
}

export function parsePemCertificates(pem: string): u8[][] throws TlsError {
  const beginMarker = "-----BEGIN CERTIFICATE-----";
  const endMarker = "-----END CERTIFICATE-----";
  let out: u8[][] = [];
  let searchFrom: i64 = 0;
  while (true) {
    const start = pem.indexOf(beginMarker, searchFrom);
    if (start < 0) break;
    const bodyStart = start + (beginMarker.length as i64);
    const end = pem.indexOf(endMarker, bodyStart);
    if (end < 0) {
      throw new TlsError("bad_certificate", "unterminated PEM certificate block", ALERT_BAD_CERTIFICATE);
    }
    const b64 = pem
      .slice(bodyStart, end)
      .replaceAll("\r", "")
      .replaceAll("\n", "")
      .replaceAll(" ", "")
      .replaceAll("\t", "");
    try {
      out.push(Uint8Array.fromBase64(b64));
    } catch (_e) {
      throw new TlsError("bad_certificate", "invalid base64 in PEM certificate", ALERT_BAD_CERTIFICATE);
    }
    searchFrom = end + (endMarker.length as i64);
  }
  return out;
}

export function verifyX509Signature(
  cert: Ref<X509Certificate>,
  issuerKey: Ref<X509PublicKey>,
): boolean {
  const oid = cert.sigAlgOid;
  if (oid === "1.3.101.112") {
    if (issuerKey.kind !== "ed25519") return false;
    return ed25519Verify(issuerKey.key, cert.tbsRaw, cert.signatureValue);
  }
  if (oid === "1.2.840.10045.4.3.2") {
    if (issuerKey.kind !== "p256") return false;
    return p256Verify(issuerKey.key, cert.tbsRaw, cert.signatureValue);
  }
  if (oid === "1.2.840.113549.1.1.11") {
    if (issuerKey.kind !== "rsa") return false;
    return rsaVerifyPkcs1v15(issuerKey.n, issuerKey.e, "sha256", cert.tbsRaw, cert.signatureValue);
  }
  if (oid === "1.2.840.113549.1.1.12") {
    if (issuerKey.kind !== "rsa") return false;
    return rsaVerifyPkcs1v15(issuerKey.n, issuerKey.e, "sha384", cert.tbsRaw, cert.signatureValue);
  }
  if (oid === "1.2.840.113549.1.1.13") {
    if (issuerKey.kind !== "rsa") return false;
    return rsaVerifyPkcs1v15(issuerKey.n, issuerKey.e, "sha512", cert.tbsRaw, cert.signatureValue);
  }
  if (oid === "1.2.840.113549.1.1.10") {
    if (issuerKey.kind !== "rsa" || cert.sigPssHash === null) return false;
    return rsaVerifyPss(
      issuerKey.n,
      issuerKey.e,
      cert.sigPssHash!,
      cert.tbsRaw,
      cert.signatureValue,
      cert.sigPssSaltLen,
    );
  }
  return false;
}

function normalizeHost(host: string): string {
  let h = host.toLowerCase();
  if (h.endsWith(".")) {
    h = h.slice(0, (h.length as i64) - 1);
  }
  return h;
}

function isIpv4Literal(host: string): boolean {
  const parts = host.split(".");
  if (parts.length !== 4) return false;
  for (let i: usize = 0; i < 4; i++) {
    const p: Ref<string> = parts[i]!;
    if (p.length === 0 || p.length > 3) return false;
    let val: i64 = 0;
    for (let j: usize = 0; j < p.length; j++) {
      const code = p.charCodeAt(j);
      if (code < 48 || code > 57) return false;
      val = val * 10 + ((code as i64) - 48);
    }
    if (val > 255) return false;
  }
  return true;
}

function matchDnsPattern(pattern: string, hostname: string): boolean {
  const p = normalizeHost(pattern);
  const h = normalizeHost(hostname);
  if (p.length === 0 || h.length === 0) return false;
  if (p === h) return true;
  if (p.startsWith("*.")) {
    const suffix = p.slice(1); // includes leading dot, e.g. ".example.com"
    // Require at least two labels in the suffix (e.g. "*.example.com", not "*.com")
    if (suffix.indexOf(".", 1) < 0) return false;
    if (!h.endsWith(suffix)) return false;
    const prefixLen = (h.length as i64) - (suffix.length as i64);
    if (prefixLen <= 0) return false;
    const leftLabel = h.slice(0, prefixLen);
    return leftLabel.indexOf(".") < 0;
  }
  return false;
}

export function matchHostname(cert: Ref<X509Certificate>, hostname: string): boolean {
  const h = normalizeHost(hostname);
  if (h.length === 0) return false;
  if (isIpv4Literal(h) || h.indexOf(":") >= 0) {
    for (let i: usize = 0; i < cert.ipAddresses.length; i++) {
      if (cert.ipAddresses[i]!.toLowerCase() === h) return true;
    }
    return false;
  }
  if (cert.hasSanExtension) {
    for (let i: usize = 0; i < cert.dnsNames.length; i++) {
      if (matchDnsPattern(cert.dnsNames[i]!, h)) return true;
    }
    return false;
  }
  if (cert.commonName.length > 0) {
    return matchDnsPattern(cert.commonName, h);
  }
  return false;
}

function checkValidityWindow(cert: Ref<X509Certificate>, nowMs: i64): void throws TlsError {
  if (nowMs < cert.notBeforeMs || nowMs > cert.notAfterMs) {
    throw new TlsError(
      "certificate_expired",
      "certificate is not valid at current time (" + cert.subject + ")",
      ALERT_CERTIFICATE_EXPIRED,
    );
  }
}

export function verifyX509Chain(
  chainDers: Ref<u8[][]>,
  trustedRootDers: Ref<u8[][]>,
  serverName: string,
  nowMs: i64 = -1,
): X509Certificate[] throws TlsError {
  if (chainDers.length === 0) {
    throw new TlsError("bad_certificate", "empty certificate chain", ALERT_BAD_CERTIFICATE);
  }
  if (chainDers.length > MAX_CERT_CHAIN_LEN) {
    throw new TlsError("bad_certificate", "certificate chain exceeds maximum length", ALERT_BAD_CERTIFICATE);
  }
  const now = nowMs >= 0 ? nowMs : Date.now();
  let chain: X509Certificate[] = [];
  for (let i: usize = 0; i < chainDers.length; i++) {
    chain.push(parseX509Certificate(chainDers[i]!));
  }
  let roots: X509Certificate[] = [];
  for (let i: usize = 0; i < trustedRootDers.length; i++) {
    roots.push(parseX509Certificate(trustedRootDers[i]!));
  }

  const leaf: Ref<X509Certificate> = chain[0]!;
  checkValidityWindow(leaf, now);
  if (leaf.hasKeyUsage && !leaf.keyUsageDigitalSignature) {
    throw new TlsError(
      "bad_certificate",
      "leaf certificate KeyUsage lacks digitalSignature",
      ALERT_BAD_CERTIFICATE,
    );
  }
  if (serverName.length > 0 && !matchHostname(leaf, serverName)) {
    throw new TlsError(
      "hostname_mismatch",
      "certificate does not match server name: " + serverName,
      ALERT_BAD_CERTIFICATE,
    );
  }

  // Allow direct trust if leaf itself is in trustedRoots (e.g. pinned self-signed cert)
  let trustedDirect = false;
  for (let r: usize = 0; r < roots.length; r++) {
    if (ctEqBytes(leaf.rawDer, roots[r]!.rawDer)) {
      if (ctEqBytes(leaf.issuerRaw, leaf.subjectRaw)) {
        if (!verifyX509Signature(leaf, leaf.publicKey)) {
          throw new TlsError("bad_certificate", "self-signed leaf signature invalid", ALERT_BAD_CERTIFICATE);
        }
      }
      trustedDirect = true;
      break;
    }
  }
  if (trustedDirect) return chain;

  // Walk chain from leaf toward a trusted root
  let intermediatesSeen: i64 = 0;
  let chainVerified = false;
  for (let i: usize = 0; i < chain.length; i++) {
    const cur: Ref<X509Certificate> = chain[i]!;
    checkValidityWindow(cur, now);

    // Check if any trusted root directly signs `cur`
    let signedByRoot = false;
    let matchedRootDn = false;
    for (let r: usize = 0; r < roots.length; r++) {
      const root: Ref<X509Certificate> = roots[r]!;
      if (ctEqBytes(cur.issuerRaw, root.subjectRaw)) {
        matchedRootDn = true;
        if (now < root.notBeforeMs || now > root.notAfterMs) continue;
        if (root.version >= 3 && !root.isCa) continue;
        if (root.hasKeyUsage && !root.keyUsageKeyCertSign) continue;
        if (root.pathLenConstraint >= 0 && intermediatesSeen > root.pathLenConstraint) continue;
        if (verifyX509Signature(cur, root.publicKey)) {
          signedByRoot = true;
          break;
        }
      }
    }
    if (signedByRoot) {
      chainVerified = true;
      break;
    }

    // Otherwise, next cert in chain must be the valid CA issuer
    if (i + 1 >= chain.length) {
      if (matchedRootDn) {
        throw new TlsError(
          "bad_certificate",
          "certificate signature verification failed against trusted root",
          ALERT_BAD_CERTIFICATE,
        );
      }
      throw new TlsError(
        "unknown_ca",
        "certificate chain does not terminate at a trusted root",
        ALERT_UNKNOWN_CA,
      );
    }
    const issuer: Ref<X509Certificate> = chain[i + 1]!;
    if (!ctEqBytes(cur.issuerRaw, issuer.subjectRaw)) {
      throw new TlsError("bad_certificate", "certificate issuer DN mismatch", ALERT_BAD_CERTIFICATE);
    }
    if (!issuer.isCa) {
      throw new TlsError("bad_certificate", "issuer certificate is not a CA", ALERT_BAD_CERTIFICATE);
    }
    if (issuer.hasKeyUsage && !issuer.keyUsageKeyCertSign) {
      throw new TlsError("bad_certificate", "issuer certificate KeyUsage lacks keyCertSign", ALERT_BAD_CERTIFICATE);
    }
    if (issuer.pathLenConstraint >= 0 && intermediatesSeen > issuer.pathLenConstraint) {
      throw new TlsError("bad_certificate", "CA pathLenConstraint exceeded", ALERT_BAD_CERTIFICATE);
    }
    if (!verifyX509Signature(cur, issuer.publicKey)) {
      throw new TlsError("bad_certificate", "certificate chain signature invalid", ALERT_BAD_CERTIFICATE);
    }
    intermediatesSeen += 1;
  }

  if (chainVerified) return chain;
  throw new TlsError("unknown_ca", "untrusted certificate chain", ALERT_UNKNOWN_CA);
}

// ============================================================================
// Pure-Fish DER Encoders and X.509 Certificate Builder (Ed25519 / P-256)
// ============================================================================

function derEncodeTagLen(tag: u8, content: Ref<u8[]>): u8[] {
  let w = new ByteWriter();
  w.writeU8(tag);
  const len = content.length;
  if (len < 128) {
    w.writeU8(len as u8);
  } else if (len < 256) {
    w.writeU8(0x81 as u8);
    w.writeU8(len as u8);
  } else if (len < 65536) {
    w.writeU8(0x82 as u8);
    w.writeU16(len as u16);
  } else {
    w.writeU8(0x83 as u8);
    w.writeU24(len as u32);
  }
  w.writeBytes(content);
  return w.toBytes();
}

function derSequence(items: Ref<u8[][]>): u8[] {
  return derEncodeTagLen(0x30 as u8, concatBytes(items));
}

function derSet(items: Ref<u8[][]>): u8[] {
  return derEncodeTagLen(0x31 as u8, concatBytes(items));
}

function derIntegerPositive(bytes: Ref<u8[]>): u8[] {
  let start: usize = 0;
  while (start + 1 < bytes.length && bytes[start]! === (0 as u8)) start += 1;
  const trimmed = sliceBytes(bytes, start, bytes.length);
  if (trimmed.length === 0) {
    return derEncodeTagLen(0x02 as u8, [0 as u8]);
  }
  if ((trimmed[0]! & (0x80 as u8)) !== (0 as u8)) {
    return derEncodeTagLen(0x02 as u8, concatBytes([[0 as u8], trimmed]));
  }
  return derEncodeTagLen(0x02 as u8, trimmed);
}

function derBitString(bytes: Ref<u8[]>): u8[] {
  return derEncodeTagLen(0x03 as u8, concatBytes([[0 as u8], bytes.clone()]));
}

function derOctetString(bytes: Ref<u8[]>): u8[] {
  return derEncodeTagLen(0x04 as u8, bytes);
}

function derOid(encodedBody: Ref<u8[]>): u8[] {
  return derEncodeTagLen(0x06 as u8, encodedBody);
}

function derUtf8String(s: string): u8[] {
  return derEncodeTagLen(0x0c as u8, asciiBytes(s));
}

// Encodes a 64-byte raw P-256 signature (r || s) into strict ASN.1 DER SEQUENCE { r, s }.
export function encodeDerEcdsaSig(raw64: Ref<u8[]>): u8[] {
  assert(raw64.length === 64, "ECDSA P-256 raw signature must be 64 bytes");
  const r = sliceBytes(raw64, 0, 32);
  const s = sliceBytes(raw64, 32, 64);
  return derSequence([derIntegerPositive(r), derIntegerPositive(s)]);
}

function formatTwoDigits(n: i64): string {
  const s = String(n);
  return s.length < 2 ? "0" + s : s;
}

function formatFourDigits(n: i64): string {
  let s = String(n);
  while (s.length < 4) s = "0" + s;
  return s;
}

// Converts Unix epoch ms to DER GeneralizedTime (YYYYMMDDHHMMSSZ).
function derGeneralizedTime(epochMs: i64): u8[] {
  const totalSecs = epochMs / 1000;
  let days = totalSecs / 86400;
  let rem = totalSecs % 86400;
  if (rem < 0) {
    rem += 86400;
    days -= 1;
  }
  const hour = rem / 3600;
  const minute = (rem % 3600) / 60;
  const second = rem % 60;

  const z = days + 719468;
  const era = z >= 0 ? z / 146097 : (z - 146096) / 146097;
  const doe = z - era * 146097;
  const yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  let year = yoe + era * 400;
  const doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  const mp = (5 * doy + 2) / 153;
  const day = doy - (153 * mp + 2) / 5 + 1;
  const month = mp < 10 ? mp + 3 : mp - 9;
  if (month <= 2) year += 1;

  const str =
    formatFourDigits(year) +
    formatTwoDigits(month) +
    formatTwoDigits(day) +
    formatTwoDigits(hour) +
    formatTwoDigits(minute) +
    formatTwoDigits(second) +
    "Z";
  return derEncodeTagLen(0x18 as u8, asciiBytes(str));
}

// OIDs in DER body form
const OID_CN: u8[] = [0x55 as u8, 0x04 as u8, 0x03 as u8]; // 2.5.4.3
const OID_ED25519: u8[] = [0x2b as u8, 0x65 as u8, 0x70 as u8]; // 1.3.101.112
const OID_EC_PUBKEY: u8[] = [
  0x2a as u8,
  0x86 as u8,
  0x48 as u8,
  0xce as u8,
  0x3d as u8,
  0x02 as u8,
  0x01 as u8,
]; // 1.2.840.10045.2.1
const OID_SECP256R1: u8[] = [
  0x2a as u8,
  0x86 as u8,
  0x48 as u8,
  0xce as u8,
  0x3d as u8,
  0x03 as u8,
  0x01 as u8,
  0x07 as u8,
]; // 1.2.840.10045.3.1.7
const OID_ECDSA_SHA256: u8[] = [
  0x2a as u8,
  0x86 as u8,
  0x48 as u8,
  0xce as u8,
  0x3d as u8,
  0x04 as u8,
  0x03 as u8,
  0x02 as u8,
]; // 1.2.840.10045.4.3.2
const OID_SAN: u8[] = [0x55 as u8, 0x1d as u8, 0x11 as u8]; // 2.5.29.17
const OID_BASIC_CONSTRAINTS: u8[] = [0x55 as u8, 0x1d as u8, 0x13 as u8]; // 2.5.29.19

export type Tls13PrivateKey =
  | { kind: "ed25519"; seed: u8[] }
  | { kind: "p256"; privateKey: u8[] };

export type X509BuildOptions = {
  subjectCn: string;
  issuerCn?: string;
  subjectKey: Tls13PrivateKey;
  issuerKey?: Tls13PrivateKey;
  dnsNames?: string[];
  ipv4Addresses?: string[];
  isCa?: boolean;
  omitBasicConstraints?: boolean;
  extraExtensions?: { oidBody: u8[]; critical: boolean; value: u8[] }[];
  notBeforeMs: i64;
  notAfterMs: i64;
  serialBytes?: u8[];
};

function encodeDerNameCn(cn: string): u8[] {
  const atv = derSequence([derOid(OID_CN), derUtf8String(cn)]);
  return derSequence([derSet([atv])]);
}

function encodeIpv4Bytes(ip: string): u8[] {
  const parts = ip.split(".");
  assert(parts.length === 4, "invalid IPv4 address: " + ip);
  let out: u8[] = [];
  for (let i: usize = 0; i < 4; i++) {
    const n = Number(parts[i]!);
    assert(n !== null, "invalid IPv4 octet: " + ip);
    out.push((n! as i64) as u8);
  }
  return out;
}

// Builds a DER-encoded X.509 v3 certificate signed by Ed25519 or P-256 in pure Fish.
export function buildX509Certificate(opts: X509BuildOptions): u8[] {
  const issuerCn = opts.issuerCn ?? opts.subjectCn;
  const serial = opts.serialBytes ?? [1 as u8];
  const isCa = opts.isCa ?? false;

  // Determine issuer signing algorithm
  let issuerIsEd25519 = true;
  if (opts.issuerKey !== undefined) {
    issuerIsEd25519 = opts.issuerKey!.kind === "ed25519";
  } else {
    issuerIsEd25519 = opts.subjectKey.kind === "ed25519";
  }
  const sigAlgDer = issuerIsEd25519
    ? derSequence([derOid(OID_ED25519)])
    : derSequence([derOid(OID_ECDSA_SHA256)]);

  // Build SubjectPublicKeyInfo
  let spkiDer: u8[] = [];
  if (opts.subjectKey.kind === "ed25519") {
    const pub = ed25519PublicKey(opts.subjectKey.seed);
    spkiDer = derSequence([
      derSequence([derOid(OID_ED25519)]),
      derBitString(pub),
    ]);
  } else {
    const pubOpt = p256PublicKey(opts.subjectKey.privateKey);
    assert(pubOpt !== null, "invalid P-256 private key");
    spkiDer = derSequence([
      derSequence([derOid(OID_EC_PUBKEY), derOid(OID_SECP256R1)]),
      derBitString(pubOpt!),
    ]);
  }

  // Extensions
  let extItems: u8[][] = [];
  if (!(opts.omitBasicConstraints ?? false)) {
    const bcBody = isCa
      ? derSequence([derEncodeTagLen(0x01 as u8, [0xff as u8])])
      : derSequence([]);
    extItems.push(
      derSequence([
        derOid(OID_BASIC_CONSTRAINTS),
        derEncodeTagLen(0x01 as u8, [0xff as u8]),
        derOctetString(bcBody),
      ]),
    );
  }
  if (opts.extraExtensions !== undefined) {
    const extras = opts.extraExtensions!;
    for (let i: usize = 0; i < extras.length; i++) {
      const ex: Ref<{ oidBody: u8[]; critical: boolean; value: u8[] }> = extras[i]!;
      if (ex.critical) {
        extItems.push(
          derSequence([
            derOid(ex.oidBody),
            derEncodeTagLen(0x01 as u8, [0xff as u8]),
            derOctetString(ex.value),
          ]),
        );
      } else {
        extItems.push(derSequence([derOid(ex.oidBody), derOctetString(ex.value)]));
      }
    }
  }

  let sanItems: u8[][] = [];
  if (opts.dnsNames !== undefined) {
    const dns = opts.dnsNames!;
    for (let i: usize = 0; i < dns.length; i++) {
      sanItems.push(derEncodeTagLen(0x82 as u8, asciiBytes(dns[i]!)));
    }
  }
  if (opts.ipv4Addresses !== undefined) {
    const ips = opts.ipv4Addresses!;
    for (let i: usize = 0; i < ips.length; i++) {
      sanItems.push(derEncodeTagLen(0x87 as u8, encodeIpv4Bytes(ips[i]!)));
    }
  }
  if (sanItems.length > 0) {
    extItems.push(
      derSequence([derOid(OID_SAN), derOctetString(derSequence(sanItems))]),
    );
  }

  const versionDer = derEncodeTagLen(0xa0 as u8, derIntegerPositive([2 as u8]));
  const validityDer = derSequence([
    derGeneralizedTime(opts.notBeforeMs),
    derGeneralizedTime(opts.notAfterMs),
  ]);
  const extsWrapper = derEncodeTagLen(0xa3 as u8, derSequence(extItems));

  const tbsDer = derSequence([
    versionDer,
    derIntegerPositive(serial),
    sigAlgDer.clone(),
    encodeDerNameCn(issuerCn),
    validityDer,
    encodeDerNameCn(opts.subjectCn),
    spkiDer,
    extsWrapper,
  ]);

  let sigBytes: u8[] = [];
  if (opts.issuerKey !== undefined) {
    const ik = opts.issuerKey!;
    if (ik.kind === "ed25519") {
      sigBytes = ed25519Sign(ik.seed, tbsDer);
    } else {
      const raw = p256Sign(ik.privateKey, tbsDer);
      assert(raw !== null, "P-256 signing failed");
      sigBytes = encodeDerEcdsaSig(raw!);
    }
  } else {
    if (opts.subjectKey.kind === "ed25519") {
      sigBytes = ed25519Sign(opts.subjectKey.seed, tbsDer);
    } else {
      const raw = p256Sign(opts.subjectKey.privateKey, tbsDer);
      assert(raw !== null, "P-256 signing failed");
      sigBytes = encodeDerEcdsaSig(raw!);
    }
  }

  return derSequence([tbsDer, sigAlgDer, derBitString(sigBytes)]);
}

// ============================================================================
// TLS 1.3 Key Schedule (RFC 8446 Section 7.1)
// ============================================================================

export function hkdfExpandLabel(
  secret: Ref<u8[]>,
  label: string,
  context: Ref<u8[]>,
  length: usize,
): u8[] {
  const fullLabel = asciiBytes("tls13 " + label);
  let w = new ByteWriter();
  w.writeU16(length as u16);
  w.writeVec8(fullLabel);
  w.writeVec8(context);
  return fishHkdfExpand("sha256", secret, w.toBytes(), length);
}

export function deriveSecret(
  secret: Ref<u8[]>,
  label: string,
  transcriptHash: Ref<u8[]>,
): u8[] {
  return hkdfExpandLabel(secret, label, transcriptHash, 32);
}

function cipherKeyLen(suite: u16): usize {
  if (suite === TLS_CHACHA20_POLY1305_SHA256) return 32;
  return 16;
}

type TrafficKeys = {
  key: u8[];
  iv: u8[];
};

function computeTrafficKeys(suite: u16, trafficSecret: Ref<u8[]>): TrafficKeys {
  const empty: u8[] = [];
  const key = hkdfExpandLabel(trafficSecret, "key", empty, cipherKeyLen(suite));
  const iv = hkdfExpandLabel(trafficSecret, "iv", empty, 12);
  return { key, iv };
}

function computeFinishedVerifyData(
  baseKey: Ref<u8[]>,
  transcriptHash: Ref<u8[]>,
): u8[] {
  const empty: u8[] = [];
  let finishedKey = hkdfExpandLabel(baseKey, "finished", empty, 32);
  const mac = fishHmac("sha256", finishedKey, transcriptHash);
  ctZeroize(finishedKey);
  return mac;
}

function emptySha256(): u8[] {
  return fishSha256([]);
}

function zero32(): u8[] {
  return new Array(32).fill(0 as u8);
}

function buildCertVerifyContent(
  contextString: string,
  transcriptHash: Ref<u8[]>,
): u8[] {
  let prefix: u8[] = new Array(64).fill(0x20 as u8);
  const ctx = asciiBytes(contextString);
  return concatBytes([prefix, ctx, [0x00 as u8], transcriptHash.clone()]);
}

// ============================================================================
// Transport Interface, TcpTlsTransport, and In-Memory Duplex Transport
// ============================================================================

export type TlsReadResult =
  | { kind: "data"; bytes: u8[] }
  | { kind: "eof" }
  | { kind: "error"; message: string };

export interface TlsTransport {
  read(maxBytes: i64): Promise<TlsReadResult>;
  write(data: u8[]): Promise<string | null>;
  close(): void;
}

export class TcpTlsTransport implements TlsTransport {
  #stream: TcpStream;

  constructor(stream: TcpStream) {
    this.#stream = stream;
  }

  async read(maxBytes: i64): Promise<TlsReadResult> {
    try {
      const chunk = await this.#stream.read(maxBytes);
      if (chunk.length === 0) return { kind: "eof" };
      return { kind: "data", bytes: chunk };
    } catch (e) {
      return { kind: "error", message: e.message };
    }
  }

  async write(data: u8[]): Promise<string | null> {
    if (data.length === 0) return null;
    try {
      await this.#stream.write(data);
      return null;
    } catch (e) {
      return e.message;
    }
  }

  close(): void {
    this.#stream.shutdown("both");
  }
}

export class MemoryTlsTransport implements TlsTransport {
  #rx: Channel<u8[]>;
  #tx: Channel<u8[]>;
  #closed: Atomic<i64>;
  #onWriteIntercept: ((bytes: u8[]) => u8[]) | null;

  constructor(
    rx: Channel<u8[]>,
    tx: Channel<u8[]>,
    onWriteIntercept: ((bytes: u8[]) => u8[]) | null = null,
  ) {
    this.#rx = rx;
    this.#tx = tx;
    this.#closed = new Atomic(0);
    this.#onWriteIntercept = onWriteIntercept;
  }

  async read(_maxBytes: i64): Promise<TlsReadResult> {
    const item = await this.#rx.receive();
    if (item === null) return { kind: "eof" };
    return { kind: "data", bytes: item };
  }

  async write(data: u8[]): Promise<string | null> {
    if (this.#closed.load() !== 0) {
      return "memory transport closed";
    }
    let out = data;
    if (this.#onWriteIntercept !== null) {
      const hook = this.#onWriteIntercept!.clone();
      out = hook(out);
    }
    await this.#tx.send(out);
    return null;
  }

  close(): void {
    if (this.#closed.load() === 0) {
      this.#closed.store(1);
      this.#tx.close();
    }
  }
}

export type MemoryTransportPair = {
  client: MemoryTlsTransport;
  server: MemoryTlsTransport;
};

export function createMemoryTransportPair(
  clientToServerHook: ((bytes: u8[]) => u8[]) | null = null,
  serverToClientHook: ((bytes: u8[]) => u8[]) | null = null,
): MemoryTransportPair {
  const c2s = new Channel<u8[]>(64);
  const s2c = new Channel<u8[]>(64);
  const client = new MemoryTlsTransport(s2c.clone(), c2s.clone(), clientToServerHook);
  const server = new MemoryTlsTransport(c2s, s2c, serverToClientHook);
  return { client, server };
}

// ============================================================================
// TLS 1.3 Record Layer (RFC 8446 Section 5)
// ============================================================================

class TrafficState {
  active: boolean;
  suite: u16;
  secret: u8[];
  key: u8[];
  iv: u8[];
  seq: u64;

  constructor() {
    this.active = false;
    this.suite = TLS_CHACHA20_POLY1305_SHA256;
    this.secret = [];
    this.key = [];
    this.iv = [];
    this.seq = 0 as u64;
  }

  setTrafficSecret(this: Mut<this>, suite: u16, secret: u8[]): void {
    this.zeroize();
    const keys = computeTrafficKeys(suite, secret);
    this.active = true;
    this.suite = suite;
    this.secret = secret;
    this.key = keys.key;
    this.iv = keys.iv;
    this.seq = 0 as u64;
  }

  updateTrafficSecret(this: Mut<this>): void {
    assert(this.active, "cannot update inactive traffic state");
    const empty: u8[] = [];
    const nextSecret = hkdfExpandLabel(this.secret, "traffic upd", empty, 32);
    this.setTrafficSecret(this.suite, nextSecret);
  }

  computeNonce(): u8[] {
    let nonce = this.iv.clone();
    const s = this.seq;
    for (let i: usize = 0; i < 8; i++) {
      const shift = ((7 - i) * 8) as u64;
      const b = ((s >> shift) & (0xff as u64)) as u8;
      nonce[4 + i] = (nonce[4 + i]! ^ b) as u8;
    }
    return nonce;
  }

  zeroize(this: Mut<this>): void {
    ctZeroize(this.secret);
    ctZeroize(this.key);
    ctZeroize(this.iv);
    this.secret = [];
    this.key = [];
    this.iv = [];
    this.seq = 0 as u64;
    this.active = false;
  }
}

type DecodedRecord = {
  contentType: u8;
  payload: u8[];
};

class RecordLayer<T extends TlsTransport> {
  #transport: T;
  #readBuf: u8[];
  #readPos: usize;
  #hsBuf: u8[];
  #hsPos: usize;
  #handshakeComplete: boolean;
  #ccsCount: usize;
  readState: TrafficState;
  writeState: TrafficState;

  constructor(transport: T) {
    this.#transport = transport;
    this.#readBuf = [];
    this.#readPos = 0;
    this.#hsBuf = [];
    this.#hsPos = 0;
    this.#handshakeComplete = false;
    this.#ccsCount = 0;
    this.readState = new TrafficState();
    this.writeState = new TrafficState();
  }

  markHandshakeComplete(this: Mut<this>): void {
    this.#handshakeComplete = true;
  }

  async #readExact(this: Mut<this>, n: usize): Promise<u8[] | null> throws IoError {
    while (this.#readBuf.length - this.#readPos < n) {
      if (this.#readPos > 0) {
        this.#readBuf = sliceBytes(this.#readBuf, this.#readPos, this.#readBuf.length);
        this.#readPos = 0;
      }
      const res = await this.#transport.read(16645);
      if (res.kind === "error") {
        throw new IoError(res.message);
      }
      if (res.kind === "eof" || res.bytes.length === 0) {
        if (this.#readBuf.length === 0) return null;
        throw new IoError("unexpected EOF while reading TLS record");
      }
      for (let i: usize = 0; i < res.bytes.length; i++) {
        this.#readBuf.push(res.bytes[i]!);
      }
    }
    const out = sliceBytes(this.#readBuf, this.#readPos, this.#readPos + n);
    this.#readPos += n;
    if (this.#readPos === this.#readBuf.length) {
      this.#readBuf = [];
      this.#readPos = 0;
    }
    return out;
  }

  async #writeRaw(this: Mut<this>, data: u8[]): Promise<void> throws IoError {
    const err = await this.#transport.write(data);
    if (err !== null) {
      throw new IoError(err!);
    }
  }

  async writeRecord(
    this: Mut<this>,
    contentType: u8,
    payload: u8[],
    legacyVersion: u16 = TLS_LEGACY_VERSION,
  ): Promise<void> throws TlsError | IoError {
    let off: usize = 0;
    while (off < payload.length || (payload.length === 0 && off === 0)) {
      const remaining = payload.length - off;
      const chunkLen = remaining > MAX_PLAINTEXT_RECORD ? MAX_PLAINTEXT_RECORD : remaining;
      const chunk = sliceBytes(payload, off, off + chunkLen);
      off += chunkLen;

      if (!this.writeState.active) {
        let w = new ByteWriter();
        w.writeU8(contentType);
        w.writeU16(legacyVersion);
        w.writeU16(chunk.length as u16);
        w.writeBytes(chunk);
        const raw = w.toBytes();
        await this.#writeRaw(raw);
      } else {
        if (this.writeState.seq === MAX_TLS_SEQ) {
          throw new TlsError("internal_error", "TLS write sequence number overflow", ALERT_INTERNAL_ERROR);
        }
        let inner: u8[] = new Array((chunk.length + 1) as i64).fill(0 as u8);
        for (let i: usize = 0; i < chunk.length; i++) inner[i] = chunk[i]!;
        inner[chunk.length] = contentType;

        const outLen = (inner.length + AEAD_TAG_LEN) as u16;
        let aad: u8[] = [
          RECORD_APPLICATION_DATA,
          0x03 as u8,
          0x03 as u8,
          ((outLen >> (8 as u16)) & (0xff as u16)) as u8,
          (outLen & (0xff as u16)) as u8,
        ];
        const nonce = this.writeState.computeNonce();
        const sealed =
          this.writeState.suite === TLS_CHACHA20_POLY1305_SHA256
            ? chacha20Poly1305Seal(this.writeState.key, nonce, inner, aad)
            : aesGcmSeal(this.writeState.key, nonce, inner, aad);
        this.writeState.seq = this.writeState.seq.wrappingAdd(1 as u64);

        const record = concatBytes([aad, sealed.ciphertext, sealed.tag]);
        await this.#writeRaw(record);
      }

      if (payload.length === 0) break;
    }
  }

  async sendAlert(this: Mut<this>, level: u8, description: u8): Promise<void> {
    try {
      await this.writeRecord(RECORD_ALERT, [level, description]);
    } catch (_e) {
      // Best-effort alert delivery
    }
  }

  async readRecord(this: Mut<this>): Promise<DecodedRecord | null> throws TlsError | IoError {
    while (true) {
      const header = await this.#readExact(5);
      if (header === null) return null;
      const outerType = header[0]!;
      const len: usize = (((header[3]! as usize) << 8) | (header[4]! as usize)) as usize;
      if (len > MAX_CIPHERTEXT_RECORD) {
        await this.sendAlert(ALERT_FATAL, ALERT_RECORD_OVERFLOW);
        throw new TlsError("record_overflow", "TLS record exceeds maximum length", ALERT_RECORD_OVERFLOW);
      }
      const bodyOpt = await this.#readExact(len);
      if (bodyOpt === null) {
        throw new TlsError("decode_error", "truncated TLS record payload", ALERT_DECODE_ERROR);
      }
      const body = bodyOpt!;

      // Middlebox compatibility: allow bounded ChangeCipherSpec only during handshake.
      if (outerType === RECORD_CHANGE_CIPHER_SPEC) {
        if (this.#handshakeComplete) {
          await this.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
          throw new TlsError("unexpected_message", "unexpected ChangeCipherSpec after handshake", ALERT_UNEXPECTED_MESSAGE);
        }
        this.#ccsCount += 1;
        if (this.#ccsCount > MAX_HANDSHAKE_CCS) {
          await this.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
          throw new TlsError("unexpected_message", "excessive ChangeCipherSpec records", ALERT_UNEXPECTED_MESSAGE);
        }
        if (body.length === 1 && body[0]! === (1 as u8)) {
          continue;
        }
        await this.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
        throw new TlsError("unexpected_message", "invalid ChangeCipherSpec record", ALERT_UNEXPECTED_MESSAGE);
      }

      if (!this.readState.active) {
        if (len > MAX_PLAINTEXT_RECORD) {
          await this.sendAlert(ALERT_FATAL, ALERT_RECORD_OVERFLOW);
          throw new TlsError("record_overflow", "unencrypted TLS record exceeds 16384 bytes", ALERT_RECORD_OVERFLOW);
        }
        if ((outerType === RECORD_HANDSHAKE || outerType === RECORD_ALERT) && body.length === 0) {
          await this.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
          throw new TlsError("unexpected_message", "zero-length handshake or alert record", ALERT_UNEXPECTED_MESSAGE);
        }
        if (outerType === RECORD_ALERT) {
          this.#handleAlertPayload(body);
          return { contentType: RECORD_ALERT, payload: body };
        }
        return { contentType: outerType, payload: body };
      }

      // Once readState is active, all non-CCS records MUST be encrypted application_data.
      if (outerType !== RECORD_APPLICATION_DATA) {
        await this.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
        throw new TlsError(
          "unexpected_message",
          "expected encrypted application_data record, got " + String(outerType),
          ALERT_UNEXPECTED_MESSAGE,
        );
      }
      if (body.length < AEAD_TAG_LEN + 1) {
        await this.sendAlert(ALERT_FATAL, ALERT_BAD_RECORD_MAC);
        throw new TlsError("bad_record_mac", "encrypted record too short", ALERT_BAD_RECORD_MAC);
      }
      if (this.readState.seq === MAX_TLS_SEQ) {
        throw new TlsError("internal_error", "TLS read sequence number overflow", ALERT_INTERNAL_ERROR);
      }

      const ctLen = body.length - AEAD_TAG_LEN;
      const ciphertext = sliceBytes(body, 0, ctLen);
      const tag = sliceBytes(body, ctLen, body.length);
      const nonce = this.readState.computeNonce();
      const plainOpt =
        this.readState.suite === TLS_CHACHA20_POLY1305_SHA256
          ? chacha20Poly1305Open(this.readState.key, nonce, ciphertext, tag, header)
          : aesGcmOpen(this.readState.key, nonce, ciphertext, tag, header);
      if (plainOpt === null) {
        await this.sendAlert(ALERT_FATAL, ALERT_BAD_RECORD_MAC);
        throw new TlsError("bad_record_mac", "TLS record authentication failed", ALERT_BAD_RECORD_MAC);
      }
      this.readState.seq = this.readState.seq.wrappingAdd(1 as u64);

      const plain = plainOpt!;
      let endIdx: i64 = (plain.length as i64) - 1;
      while (endIdx >= 0 && plain[endIdx as usize]! === (0 as u8)) {
        endIdx -= 1;
      }
      if (endIdx < 0) {
        await this.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
        throw new TlsError("unexpected_message", "TLS inner plaintext missing content type", ALERT_UNEXPECTED_MESSAGE);
      }
      const innerType = plain[endIdx as usize]!;
      const innerPayload = sliceBytes(plain, 0, endIdx as usize);
      if (innerPayload.length > MAX_PLAINTEXT_RECORD) {
        await this.sendAlert(ALERT_FATAL, ALERT_RECORD_OVERFLOW);
        throw new TlsError("record_overflow", "decrypted TLS plaintext exceeds 16384 bytes", ALERT_RECORD_OVERFLOW);
      }
      if ((innerType === RECORD_HANDSHAKE || innerType === RECORD_ALERT) && innerPayload.length === 0) {
        await this.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
        throw new TlsError("unexpected_message", "zero-length encrypted handshake or alert record", ALERT_UNEXPECTED_MESSAGE);
      }
      if (innerType === RECORD_ALERT) {
        this.#handleAlertPayload(innerPayload);
      }
      return { contentType: innerType, payload: innerPayload };
    }
  }

  #handleAlertPayload(body: Ref<u8[]>): void throws TlsError {
    if (body.length !== 2) {
      throw new TlsError("decode_error", "malformed TLS alert", ALERT_DECODE_ERROR);
    }
    const level = body[0]!;
    const desc = body[1]!;
    if (desc === ALERT_CLOSE_NOTIFY) return;
    if (desc === ALERT_USER_CANCELED && level === ALERT_WARNING) return;
    // RFC 8446 Section 6: all other alerts MUST be treated as fatal regardless of level.
    throw new TlsError("peer_alert", "received TLS alert " + String(desc), desc);
  }

  pushHandshakeBytes(this: Mut<this>, data: Ref<u8[]>): void {
    if (this.#hsPos > 0) {
      this.#hsBuf = sliceBytes(this.#hsBuf, this.#hsPos, this.#hsBuf.length);
      this.#hsPos = 0;
    }
    for (let i: usize = 0; i < data.length; i++) {
      this.#hsBuf.push(data[i]!);
    }
  }

  hasBufferedHandshakeBytes(): boolean {
    return this.#hsPos < this.#hsBuf.length;
  }

  async assertNoBufferedHandshake(this: Mut<this>): Promise<void> throws TlsError {
    if (this.hasBufferedHandshakeBytes()) {
      await this.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
      throw new TlsError(
        "unexpected_message",
        "unexpected buffered handshake bytes across traffic key change",
        ALERT_UNEXPECTED_MESSAGE,
      );
    }
  }

  tryPopHandshakeMessage(
    this: Mut<this>,
  ): { msgType: u8; rawMsg: u8[]; body: u8[] } | null throws TlsError {
    const avail = this.#hsBuf.length - this.#hsPos;
    if (avail < 4) return null;
    const msgType = this.#hsBuf[this.#hsPos]!;
    const bodyLen: usize = (
      ((this.#hsBuf[this.#hsPos + 1]! as usize) << 16) |
      ((this.#hsBuf[this.#hsPos + 2]! as usize) << 8) |
      (this.#hsBuf[this.#hsPos + 3]! as usize)
    ) as usize;
    if (bodyLen > 131072) {
      throw new TlsError("decode_error", "handshake message exceeds limit", ALERT_DECODE_ERROR);
    }
    if (avail < 4 + bodyLen) return null;
    const rawMsg = sliceBytes(this.#hsBuf, this.#hsPos, this.#hsPos + 4 + bodyLen);
    const body = sliceBytes(this.#hsBuf, this.#hsPos + 4, this.#hsPos + 4 + bodyLen);
    this.#hsPos += 4 + bodyLen;
    if (this.#hsPos === this.#hsBuf.length) {
      this.#hsBuf = [];
      this.#hsPos = 0;
    }
    return { msgType, rawMsg, body };
  }

  async readHandshakeMessage(
    this: Mut<this>,
  ): Promise<{ msgType: u8; rawMsg: u8[]; body: u8[] }> throws TlsError | IoError {
    while (true) {
      const popped = this.tryPopHandshakeMessage();
      if (popped !== null) return popped!;
      const rec = await this.readRecord();
      if (rec === null) {
        throw new TlsError("unexpected_eof", "EOF during TLS handshake", ALERT_HANDSHAKE_FAILURE);
      }
      if (rec!.contentType === RECORD_ALERT) {
        throw new TlsError("peer_alert", "unexpected alert during handshake", ALERT_HANDSHAKE_FAILURE);
      }
      if (rec!.contentType !== RECORD_HANDSHAKE) {
        await this.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
        throw new TlsError(
          "unexpected_message",
          "expected handshake record, got " + String(rec!.contentType),
          ALERT_UNEXPECTED_MESSAGE,
        );
      }
      this.pushHandshakeBytes(rec!.payload);
    }
  }

  closeTransport(this: Mut<this>): void {
    this.readState.zeroize();
    this.writeState.zeroize();
    this.#transport.close();
  }
}

function frameHandshakeMessage(msgType: u8, body: Ref<u8[]>): u8[] {
  let w = new ByteWriter();
  w.writeU8(msgType);
  w.writeVec24(body);
  return w.toBytes();
}

// ============================================================================
// Session Tickets and Server Session Store (RFC 8446 Section 4.6.1)
// ============================================================================

export type Tls13SessionTicket = {
  ticket: u8[];
  psk: u8[];
  cipherSuite: u16;
  ticketAgeAdd: u32;
  ticketLifetimeSecs: u32;
  receivedAtMs: i64;
  serverName: string;
  alpnProtocol: string | null;
};

type StoredServerTicket = {
  psk: u8[];
  cipherSuite: u16;
  ticketAgeAdd: u32;
  createdAtMs: i64;
  lifetimeSecs: u32;
  alpnProtocol: string | null;
};

type SessionStoreInner = {
  entries: Lock<Map<string, StoredServerTicket>>;
};

export class Tls13SessionStore {
  #inner: shared<SessionStoreInner>;

  constructor(inner?: shared<SessionStoreInner>) {
    this.#inner =
      inner ??
      shared<SessionStoreInner>({
        entries: new Lock<Map<string, StoredServerTicket>>(new Map()),
      });
  }

  clone(): Tls13SessionStore {
    return new Tls13SessionStore(this.#inner.clone());
  }

  issue(
    psk: Ref<u8[]>,
    cipherSuite: u16,
    lifetimeSecs: u32,
    alpnProtocol: string | null,
  ): { ticket: u8[]; ticketAgeAdd: u32; nonce: u8[] } {
    const cappedLifetime =
      lifetimeSecs > MAX_TICKET_LIFETIME_SECS ? MAX_TICKET_LIFETIME_SECS : lifetimeSecs;
    const ticket = randomBytes(32);
    const nonce = randomBytes(16);
    const ageBytes = randomBytes(4);
    const ticketAgeAdd = (
      ((ageBytes[0]! as u32) << (24 as u32)) |
      ((ageBytes[1]! as u32) << (16 as u32)) |
      ((ageBytes[2]! as u32) << (8 as u32)) |
      (ageBytes[3]! as u32)
    ) as u32;
    const key = ticket.toHex();
    const pskCopy = psk.clone();
    const alpnCopy = alpnProtocol !== null ? alpnProtocol!.clone() : null;
    const now = Date.now();
    this.#inner.entries.update((m) => {
      m.set(key, {
        psk: pskCopy,
        cipherSuite,
        ticketAgeAdd,
        createdAtMs: now,
        lifetimeSecs: cappedLifetime,
        alpnProtocol: alpnCopy,
      });
    });
    return { ticket, ticketAgeAdd, nonce };
  }

  lookup(
    ticket: Ref<u8[]>,
    nowMs: i64 = -1,
  ): { psk: u8[]; cipherSuite: u16; alpnProtocol: string | null } | null {
    const key = ticket.toHex();
    const now = nowMs >= 0 ? nowMs : Date.now();
    return this.#inner.entries.update((m) => {
      const entry = m.get(key);
      if (entry === undefined) return null;
      const maxAgeMs = (entry!.lifetimeSecs as i64) * 1000;
      if (now < entry!.createdAtMs || now - entry!.createdAtMs > maxAgeMs) {
        let dead = entry!.psk.clone();
        ctZeroize(dead);
        m.delete(key);
        return null;
      }
      return {
        psk: entry!.psk.clone(),
        cipherSuite: entry!.cipherSuite,
        alpnProtocol: entry!.alpnProtocol !== null ? entry!.alpnProtocol!.clone() : null,
      };
    });
  }

  clear(): void {
    this.#inner.entries.update((m) => {
      for (const [_k, v] of m.entries()) {
        ctZeroize(v.psk);
      }
      m.clear();
    });
  }
}

// ============================================================================
// Handshake Extension Encoders and Decoders
// ============================================================================

function encodeExtension(extType: u16, body: Ref<u8[]>): u8[] {
  let w = new ByteWriter();
  w.writeU16(extType);
  w.writeVec16(body);
  return w.toBytes();
}

function encodeSniExtension(serverName: string): u8[] {
  const nameBytes = asciiBytes(serverName);
  let entry = new ByteWriter();
  entry.writeU8(0x00 as u8); // host_name
  entry.writeVec16(nameBytes);
  let list = new ByteWriter();
  list.writeVec16(entry.toBytes());
  return encodeExtension(EXT_SERVER_NAME, list.toBytes());
}

function encodeAlpnExtension(protocols: Ref<string[]>): u8[] {
  let inner = new ByteWriter();
  for (let i: usize = 0; i < protocols.length; i++) {
    inner.writeVec8(asciiBytes(protocols[i]!));
  }
  let outer = new ByteWriter();
  outer.writeVec16(inner.toBytes());
  return encodeExtension(EXT_ALPN, outer.toBytes());
}

function parseAlpnExtension(body: Ref<u8[]>): string[] throws TlsError {
  let r = new ByteReader(body.clone());
  const listBytes = r.readVec16();
  if (!r.eof()) {
    throw new TlsError("decode_error", "trailing bytes in ALPN extension", ALERT_DECODE_ERROR);
  }
  let lr = new ByteReader(listBytes);
  let out: string[] = [];
  while (!lr.eof()) {
    const proto = lr.readVec8();
    if (proto.length === 0) {
      throw new TlsError("decode_error", "empty ALPN protocol name", ALERT_DECODE_ERROR);
    }
    out.push(bytesToAscii(proto));
  }
  return out;
}

function parseSniExtension(body: Ref<u8[]>): string throws TlsError {
  let r = new ByteReader(body.clone());
  const listBytes = r.readVec16();
  let lr = new ByteReader(listBytes);
  while (!lr.eof()) {
    const nameType = lr.readU8();
    const nameBytes = lr.readVec16();
    if (nameType === (0x00 as u8)) {
      return bytesToAscii(nameBytes);
    }
  }
  return "";
}

// ============================================================================
// Handshake Options, Session Info, and Tls13Connection
// ============================================================================

export type Tls13ClientOptions = {
  serverName?: string;
  trustedRoots?: u8[][];
  trustedRootsPem?: string;
  rejectUnauthorized?: boolean;
  alpnProtocols?: string[];
  cipherSuites?: u16[];
  resumptionTicket?: Tls13SessionTicket;
  nowMs?: i64;
};

export type Tls13ServerOptions = {
  certificateChain: u8[][];
  privateKey: Tls13PrivateKey;
  alpnProtocols?: string[];
  cipherSuites?: u16[];
  sessionStore?: Tls13SessionStore;
  sendSessionTicket?: boolean;
  ticketLifetimeSecs?: u32;
};

export type Tls13SessionInfo = {
  version: string;
  cipherSuite: u16;
  cipherName: string;
  alpnProtocol: string | null;
  serverName: string;
  resumed: boolean;
  peerCertificates: X509Certificate[];
};

export class Tls13Connection<T extends TlsTransport> {
  #records: RecordLayer<T>;
  #isServer: boolean;
  #cipherSuite: u16;
  #alpnProtocol: string | null;
  #serverName: string;
  #resumed: boolean;
  #peerCertificates: X509Certificate[];
  #resumptionMasterSecret: u8[];
  #tickets: Tls13SessionTicket[];
  #sessionStore: Tls13SessionStore | null;
  #appReadBuf: u8[];
  #appReadPos: usize;
  #peerEof: boolean;
  #closed: boolean;
  #nowMs: i64;

  constructor(
    records: RecordLayer<T>,
    isServer: boolean,
    cipherSuite: u16,
    alpnProtocol: string | null,
    serverName: string,
    resumed: boolean,
    peerCertificates: X509Certificate[],
    resumptionMasterSecret: u8[],
    sessionStore: Tls13SessionStore | null,
    nowMs: i64 = -1,
  ) {
    this.#records = records;
    this.#isServer = isServer;
    this.#cipherSuite = cipherSuite;
    this.#alpnProtocol = alpnProtocol;
    this.#serverName = serverName;
    this.#resumed = resumed;
    this.#peerCertificates = peerCertificates;
    this.#resumptionMasterSecret = resumptionMasterSecret;
    this.#tickets = [];
    this.#sessionStore = sessionStore;
    this.#appReadBuf = [];
    this.#appReadPos = 0;
    this.#peerEof = false;
    this.#closed = false;
    this.#nowMs = nowMs;
  }

  sessionInfo(): Tls13SessionInfo {
    return {
      version: "TLSv1.3",
      cipherSuite: this.#cipherSuite,
      cipherName: cipherSuiteName(this.#cipherSuite),
      alpnProtocol: this.#alpnProtocol !== null ? this.#alpnProtocol!.clone() : null,
      serverName: this.#serverName.clone(),
      resumed: this.#resumed,
      peerCertificates: this.#peerCertificates.clone(),
    };
  }

  takeTickets(this: Mut<this>): Tls13SessionTicket[] {
    const out = this.#tickets.clone();
    this.#tickets = [];
    return out;
  }

  async write(this: Mut<this>, data: u8[]): Promise<void> throws TlsError | IoError {
    if (this.#closed) {
      throw new TlsError("closed", "TLS connection is closed", ALERT_CLOSE_NOTIFY);
    }
    if (data.length === 0) return;
    await this.#records.writeRecord(RECORD_APPLICATION_DATA, data);
  }

  async keyUpdate(
    this: Mut<this>,
    requestPeerUpdate: boolean = false,
  ): Promise<void> throws TlsError | IoError {
    if (this.#closed) {
      throw new TlsError("closed", "TLS connection is closed", ALERT_CLOSE_NOTIFY);
    }
    const flag: u8 = requestPeerUpdate ? (1 as u8) : (0 as u8);
    const msg = frameHandshakeMessage(HS_KEY_UPDATE, [flag]);
    await this.#records.writeRecord(RECORD_HANDSHAKE, msg);
    this.#records.writeState.updateTrafficSecret();
  }

  async sendNewSessionTicket(
    this: Mut<this>,
    lifetimeSecs: u32 = 3600 as u32,
  ): Promise<void> throws TlsError | IoError {
    if (!this.#isServer) {
      throw new TlsError("internal_error", "only server can send NewSessionTicket", ALERT_INTERNAL_ERROR);
    }
    if (this.#sessionStore === null) return;
    const cappedLifetime =
      lifetimeSecs > MAX_TICKET_LIFETIME_SECS ? MAX_TICKET_LIFETIME_SECS : lifetimeSecs;
    const store = this.#sessionStore!.clone();
    const nonce = randomBytes(16);
    let psk = hkdfExpandLabel(this.#resumptionMasterSecret, "resumption", nonce, 32);
    const issued = store.issue(psk, this.#cipherSuite, cappedLifetime, this.#alpnProtocol);
    ctZeroize(psk);
    let w = new ByteWriter();
    w.writeU32(cappedLifetime);
    w.writeU32(issued.ticketAgeAdd);
    w.writeVec8(nonce);
    w.writeVec16(issued.ticket);
    w.writeU16(0 as u16); // empty extensions
    const msg = frameHandshakeMessage(HS_NEW_SESSION_TICKET, w.toBytes());
    await this.#records.writeRecord(RECORD_HANDSHAKE, msg);
  }

  async #handlePostHandshake(this: Mut<this>): Promise<void> throws TlsError | IoError {
    while (true) {
      const msgOpt = this.#records.tryPopHandshakeMessage();
      if (msgOpt === null) return;
      const msg = msgOpt!;
      if (msg.msgType === HS_NEW_SESSION_TICKET) {
        if (this.#isServer) {
          await this.#records.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
          throw new TlsError("unexpected_message", "server received NewSessionTicket", ALERT_UNEXPECTED_MESSAGE);
        }
        let r = new ByteReader(msg.body);
        const lifetime = r.readU32();
        const ageAdd = r.readU32();
        const nonce = r.readVec8();
        const ticket = r.readVec16();
        const _exts = r.readVec16();
        if (!r.eof()) {
          throw new TlsError("decode_error", "trailing bytes in NewSessionTicket", ALERT_DECODE_ERROR);
        }
        if (lifetime > MAX_TICKET_LIFETIME_SECS) {
          await this.#records.sendAlert(ALERT_FATAL, ALERT_ILLEGAL_PARAMETER);
          throw new TlsError("illegal_parameter", "NewSessionTicket lifetime exceeds 7 days", ALERT_ILLEGAL_PARAMETER);
        }
        if (lifetime === (0 as u32)) {
          continue;
        }
        const psk = hkdfExpandLabel(this.#resumptionMasterSecret, "resumption", nonce, 32);
        const now = this.#nowMs >= 0 ? this.#nowMs : Date.now();
        this.#tickets.push({
          ticket,
          psk,
          cipherSuite: this.#cipherSuite,
          ticketAgeAdd: ageAdd,
          ticketLifetimeSecs: lifetime,
          receivedAtMs: now,
          serverName: this.#serverName.clone(),
          alpnProtocol: this.#alpnProtocol !== null ? this.#alpnProtocol!.clone() : null,
        });
      } else if (msg.msgType === HS_KEY_UPDATE) {
        if (msg.body.length !== 1) {
          await this.#records.sendAlert(ALERT_FATAL, ALERT_DECODE_ERROR);
          throw new TlsError("decode_error", "invalid KeyUpdate length", ALERT_DECODE_ERROR);
        }
        const reqUpdate = msg.body[0]!;
        if (reqUpdate !== (0 as u8) && reqUpdate !== (1 as u8)) {
          await this.#records.sendAlert(ALERT_FATAL, ALERT_DECODE_ERROR);
          throw new TlsError("decode_error", "invalid KeyUpdate request value", ALERT_DECODE_ERROR);
        }
        await this.#records.assertNoBufferedHandshake();
        this.#records.readState.updateTrafficSecret();
        if (reqUpdate === (1 as u8)) {
          const reply = frameHandshakeMessage(HS_KEY_UPDATE, [0 as u8]);
          await this.#records.writeRecord(RECORD_HANDSHAKE, reply);
          this.#records.writeState.updateTrafficSecret();
        }
      } else {
        await this.#records.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
        throw new TlsError(
          "unexpected_message",
          "unexpected post-handshake message " + String(msg.msgType),
          ALERT_UNEXPECTED_MESSAGE,
        );
      }
    }
  }

  async read(this: Mut<this>, maxBytes: i64): Promise<u8[] | null> throws TlsError | IoError {
    if (this.#appReadPos < this.#appReadBuf.length) {
      const avail = this.#appReadBuf.length - this.#appReadPos;
      const take = (maxBytes as usize) < avail ? (maxBytes as usize) : avail;
      const out = sliceBytes(this.#appReadBuf, this.#appReadPos, this.#appReadPos + take);
      this.#appReadPos += take;
      if (this.#appReadPos === this.#appReadBuf.length) {
        this.#appReadBuf = [];
        this.#appReadPos = 0;
      }
      return out;
    }
    if (this.#peerEof) return null;

    while (true) {
      const recOpt = await this.#records.readRecord();
      if (recOpt === null) {
        this.#peerEof = true;
        return null;
      }
      const rec = recOpt!;
      if (rec.contentType === RECORD_ALERT) {
        if (rec.payload.length === 2 && rec.payload[1]! === ALERT_CLOSE_NOTIFY) {
          this.#peerEof = true;
          return null;
        }
        continue;
      }
      if (rec.contentType === RECORD_HANDSHAKE) {
        this.#records.pushHandshakeBytes(rec.payload);
        await this.#handlePostHandshake();
        continue;
      }
      if (rec.contentType === RECORD_APPLICATION_DATA) {
        if (rec.payload.length === 0) continue;
        if (rec.payload.length <= (maxBytes as usize)) {
          return rec.payload;
        }
        const out = sliceBytes(rec.payload, 0, maxBytes as usize);
        this.#appReadBuf = sliceBytes(rec.payload, maxBytes as usize, rec.payload.length);
        this.#appReadPos = 0;
        return out;
      }
      await this.#records.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
      throw new TlsError("unexpected_message", "unexpected record type in application state", ALERT_UNEXPECTED_MESSAGE);
    }
  }

  async close(this: Mut<this>): Promise<void> {
    if (this.#closed) return;
    this.#closed = true;
    await this.#records.sendAlert(ALERT_WARNING, ALERT_CLOSE_NOTIFY);
    ctZeroize(this.#resumptionMasterSecret);
    this.#resumptionMasterSecret = [];
    this.#records.closeTransport();
  }
}

// ============================================================================
// Signature Verification and Signing for CertificateVerify (RFC 8446 Section 4.4.3)
// ============================================================================

function signCertVerify(
  privateKey: Ref<Tls13PrivateKey>,
  transcriptHash: Ref<u8[]>,
  contextString: string,
): { scheme: u16; signature: u8[] } throws TlsError {
  const content = buildCertVerifyContent(contextString, transcriptHash);
  if (privateKey.kind === "ed25519") {
    return {
      scheme: TLS_SIG_ED25519,
      signature: ed25519Sign(privateKey.seed, content),
    };
  }
  const raw = p256Sign(privateKey.privateKey, content);
  if (raw === null) {
    throw new TlsError("internal_error", "P-256 CertificateVerify signing failed", ALERT_INTERNAL_ERROR);
  }
  return {
    scheme: TLS_SIG_ECDSA_SECP256R1_SHA256,
    signature: encodeDerEcdsaSig(raw!),
  };
}

function verifyCertVerify(
  publicKey: Ref<X509PublicKey>,
  scheme: u16,
  signature: Ref<u8[]>,
  transcriptHash: Ref<u8[]>,
  contextString: string,
): boolean {
  const content = buildCertVerifyContent(contextString, transcriptHash);
  if (scheme === TLS_SIG_ED25519) {
    if (publicKey.kind !== "ed25519") return false;
    return ed25519Verify(publicKey.key, content, signature);
  }
  if (scheme === TLS_SIG_ECDSA_SECP256R1_SHA256) {
    if (publicKey.kind !== "p256") return false;
    return p256Verify(publicKey.key, content, signature);
  }
  if (scheme === TLS_SIG_RSA_PSS_RSAE_SHA256 || scheme === TLS_SIG_RSA_PSS_PSS_SHA256) {
    if (publicKey.kind !== "rsa") return false;
    return rsaVerifyPss(publicKey.n, publicKey.e, "sha256", content, signature, 32);
  }
  if (scheme === TLS_SIG_RSA_PSS_RSAE_SHA384 || scheme === TLS_SIG_RSA_PSS_PSS_SHA384) {
    if (publicKey.kind !== "rsa") return false;
    return rsaVerifyPss(publicKey.n, publicKey.e, "sha384", content, signature, 48);
  }
  if (scheme === TLS_SIG_RSA_PSS_RSAE_SHA512 || scheme === TLS_SIG_RSA_PSS_PSS_SHA512) {
    if (publicKey.kind !== "rsa") return false;
    return rsaVerifyPss(publicKey.n, publicKey.e, "sha512", content, signature, 64);
  }
  return false;
}

// ============================================================================
// TLS 1.3 Client Handshake (RFC 8446)
// ============================================================================

export async function tls13ClientHandshake<T extends TlsTransport>(
  transport: T,
  options: Tls13ClientOptions = {},
): Promise<Tls13Connection<T>> throws TlsError | IoError {
  let records = new RecordLayer<T>(transport);
  let transcript = new Sha256State();

  const serverName = options.serverName ?? "";
  const rejectUnauthorized = options.rejectUnauthorized ?? true;
  const suites = options.cipherSuites ?? [
    TLS_CHACHA20_POLY1305_SHA256,
    TLS_AES_128_GCM_SHA256,
  ];
  assert(suites.length > 0, "at least one TLS 1.3 cipher suite required");

  // Ephemeral X25519 key pair (preferred first for fast handshake latency)
  let x25519Priv = randomBytes(32);
  const x25519Pub = x25519PublicKey(x25519Priv);

  const clientRandom = randomBytes(32);
  const legacySessionId = randomBytes(32);

  // Assemble ClientHello extensions
  let extsWriter = new ByteWriter();
  if (serverName.length > 0 && !isIpv4Literal(serverName) && serverName.indexOf(":") < 0) {
    extsWriter.writeBytes(encodeSniExtension(serverName));
  }

  // supported_versions: [0x0304]
  let svBody = new ByteWriter();
  svBody.writeU8(2 as u8);
  svBody.writeU16(TLS_VERSION_13);
  extsWriter.writeBytes(encodeExtension(EXT_SUPPORTED_VERSIONS, svBody.toBytes()));

  // supported_groups: X25519 first, then secp256r1
  let sgList = new ByteWriter();
  sgList.writeU16(TLS_GROUP_X25519);
  sgList.writeU16(TLS_GROUP_SECP256R1);
  let sgBody = new ByteWriter();
  sgBody.writeVec16(sgList.toBytes());
  extsWriter.writeBytes(encodeExtension(EXT_SUPPORTED_GROUPS, sgBody.toBytes()));

  // signature_algorithms
  let saList = new ByteWriter();
  saList.writeU16(TLS_SIG_ED25519);
  saList.writeU16(TLS_SIG_ECDSA_SECP256R1_SHA256);
  saList.writeU16(TLS_SIG_RSA_PSS_RSAE_SHA256);
  saList.writeU16(TLS_SIG_RSA_PSS_RSAE_SHA384);
  saList.writeU16(TLS_SIG_RSA_PSS_RSAE_SHA512);
  saList.writeU16(TLS_SIG_RSA_PSS_PSS_SHA256);
  let saBody = new ByteWriter();
  saBody.writeVec16(saList.toBytes());
  extsWriter.writeBytes(encodeExtension(EXT_SIGNATURE_ALGORITHMS, saBody.toBytes()));

  // key_share: X25519
  let ksEntry = new ByteWriter();
  ksEntry.writeU16(TLS_GROUP_X25519);
  ksEntry.writeVec16(x25519Pub);
  let ksBody = new ByteWriter();
  ksBody.writeVec16(ksEntry.toBytes());
  extsWriter.writeBytes(encodeExtension(EXT_KEY_SHARE, ksBody.toBytes()));

  // ALPN
  if (options.alpnProtocols !== undefined && options.alpnProtocols!.length > 0) {
    extsWriter.writeBytes(encodeAlpnExtension(options.alpnProtocols!));
  }

  // Optional PSK resumption extensions (pre_shared_key MUST be last per RFC 8446 Section 4.2.11)
  let offeredPsk: u8[] | null = null;
  let offeredPskSuite: u16 = 0 as u16;
  let pskBinderLen: usize = 0;
  if (options.resumptionTicket !== undefined) {
    const t = options.resumptionTicket!;
    const now = options.nowMs !== undefined ? options.nowMs! : Date.now();
    const maxAgeMs = (t.ticketLifetimeSecs as i64) * 1000;
    const ticketValid =
      t.ticketLifetimeSecs > (0 as u32) &&
      t.ticketLifetimeSecs <= MAX_TICKET_LIFETIME_SECS &&
      now >= t.receivedAtMs &&
      now - t.receivedAtMs <= maxAgeMs &&
      t.serverName === serverName;
    if (ticketValid) {
      offeredPsk = t.psk.clone();
      offeredPskSuite = t.cipherSuite;

      // psk_key_exchange_modes: [psk_dhe_ke (1)]
      let pkem = new ByteWriter();
      pkem.writeU8(1 as u8);
      pkem.writeU8(PSK_DHE_KE);
      extsWriter.writeBytes(encodeExtension(EXT_PSK_KEY_EXCHANGE_MODES, pkem.toBytes()));

      // pre_shared_key with 32-byte zero binder placeholder
      const ageMs = now > t.receivedAtMs ? ((now - t.receivedAtMs) as u32) : (0 as u32);
      const obfAge = ageMs.wrappingAdd(t.ticketAgeAdd);
      let idWriter = new ByteWriter();
      idWriter.writeVec16(t.ticket);
      idWriter.writeU32(obfAge);

      let binderWriter = new ByteWriter();
      binderWriter.writeVec8(zero32());

      let pskBody = new ByteWriter();
      pskBody.writeVec16(idWriter.toBytes());
      pskBody.writeVec16(binderWriter.toBytes());
      // Binders section at the end of pre_shared_key is 2 + 1 + 32 = 35 bytes
      pskBinderLen = 35;
      extsWriter.writeBytes(encodeExtension(EXT_PRE_SHARED_KEY, pskBody.toBytes()));
    }
  }

  // Build ClientHello body
  let chBody = new ByteWriter();
  chBody.writeU16(TLS_LEGACY_VERSION);
  chBody.writeBytes(clientRandom);
  chBody.writeVec8(legacySessionId);
  let csBytes = new ByteWriter();
  for (let i: usize = 0; i < suites.length; i++) csBytes.writeU16(suites[i]!);
  chBody.writeVec16(csBytes.toBytes());
  chBody.writeVec8([0x00 as u8]); // legacy_compression_methods
  chBody.writeVec16(extsWriter.toBytes());

  let chMsg = frameHandshakeMessage(HS_CLIENT_HELLO, chBody.toBytes());

  // Compute and patch PSK binder if offering a ticket
  if (offeredPsk !== null) {
    const emptySalt: u8[] = [];
    let earlyForBinder = fishHkdfExtract("sha256", emptySalt, offeredPsk!);
    let binderKey = deriveSecret(earlyForBinder, "res binder", emptySha256());
    const truncLen = chMsg.length - pskBinderLen;
    const truncHash = fishSha256(sliceBytes(chMsg, 0, truncLen));
    const binder = computeFinishedVerifyData(binderKey, truncHash);
    ctZeroize(earlyForBinder);
    ctZeroize(binderKey);
    const binderOffset = chMsg.length - 32;
    for (let i: usize = 0; i < 32; i++) {
      chMsg[binderOffset + i] = binder[i]!;
    }
  }

  transcript.update(chMsg);
  await records.writeRecord(RECORD_HANDSHAKE, chMsg, TLS_RECORD_LEGACY_INIT);

  // Read ServerHello
  const shMsg = await records.readHandshakeMessage();
  if (shMsg.msgType !== HS_SERVER_HELLO) {
    await records.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
    throw new TlsError("unexpected_message", "expected ServerHello", ALERT_UNEXPECTED_MESSAGE);
  }
  await records.assertNoBufferedHandshake();
  let shReader = new ByteReader(shMsg.body);
  const shLegacyVer = shReader.readU16();
  if (shLegacyVer !== TLS_LEGACY_VERSION) {
    await records.sendAlert(ALERT_FATAL, ALERT_PROTOCOL_VERSION);
    throw new TlsError("protocol_version", "ServerHello legacy_version must be 0x0303", ALERT_PROTOCOL_VERSION);
  }
  const shRandom = shReader.readBytes(32);
  if (ctEqBytes(shRandom, HRR_SENTINEL_RANDOM)) {
    await records.sendAlert(ALERT_FATAL, ALERT_HANDSHAKE_FAILURE);
    throw new TlsError("handshake_failure", "HelloRetryRequest is not supported", ALERT_HANDSHAKE_FAILURE);
  }
  const shSessionId = shReader.readVec8();
  if (!ctEqBytes(shSessionId, legacySessionId)) {
    await records.sendAlert(ALERT_FATAL, ALERT_ILLEGAL_PARAMETER);
    throw new TlsError("illegal_parameter", "ServerHello legacy_session_id_echo mismatch", ALERT_ILLEGAL_PARAMETER);
  }
  const selectedSuite = shReader.readU16();
  const shComp = shReader.readU8();
  if (shComp !== (0 as u8)) {
    throw new TlsError("decode_error", "invalid ServerHello compression method", ALERT_DECODE_ERROR);
  }

  let suiteAllowed = false;
  for (let i: usize = 0; i < suites.length; i++) {
    if (suites[i]! === selectedSuite) suiteAllowed = true;
  }
  if (!suiteAllowed) {
    await records.sendAlert(ALERT_FATAL, ALERT_HANDSHAKE_FAILURE);
    throw new TlsError("handshake_failure", "server selected unoffered cipher suite", ALERT_HANDSHAKE_FAILURE);
  }

  const shExtsBytes = shReader.readVec16();
  if (!shReader.eof()) {
    throw new TlsError("decode_error", "trailing bytes in ServerHello", ALERT_DECODE_ERROR);
  }

  let sawTls13 = false;
  let serverKeyShareGroup: u16 = 0 as u16;
  let serverKeyShareBytes: u8[] = [];
  let pskSelected = false;

  let shExtReader = new ByteReader(shExtsBytes);
  while (!shExtReader.eof()) {
    const extType = shExtReader.readU16();
    const extData = shExtReader.readVec16();
    if (extType === EXT_SUPPORTED_VERSIONS) {
      let er = new ByteReader(extData);
      const ver = er.readU16();
      if (ver !== TLS_VERSION_13 || !er.eof()) {
        await records.sendAlert(ALERT_FATAL, ALERT_PROTOCOL_VERSION);
        throw new TlsError("protocol_version", "server did not select TLS 1.3", ALERT_PROTOCOL_VERSION);
      }
      sawTls13 = true;
    } else if (extType === EXT_KEY_SHARE) {
      let er = new ByteReader(extData);
      serverKeyShareGroup = er.readU16();
      serverKeyShareBytes = er.readVec16();
      if (!er.eof()) {
        throw new TlsError("decode_error", "trailing bytes in ServerHello key_share", ALERT_DECODE_ERROR);
      }
    } else if (extType === EXT_PRE_SHARED_KEY) {
      let er = new ByteReader(extData);
      const idx = er.readU16();
      if (idx !== (0 as u16) || !er.eof() || offeredPsk === null || selectedSuite !== offeredPskSuite) {
        await records.sendAlert(ALERT_FATAL, ALERT_HANDSHAKE_FAILURE);
        throw new TlsError("handshake_failure", "invalid ServerHello pre_shared_key", ALERT_HANDSHAKE_FAILURE);
      }
      pskSelected = true;
    }
  }

  if (!sawTls13) {
    await records.sendAlert(ALERT_FATAL, ALERT_PROTOCOL_VERSION);
    throw new TlsError("protocol_version", "ServerHello missing supported_versions TLS 1.3", ALERT_PROTOCOL_VERSION);
  }
  if (serverKeyShareGroup !== TLS_GROUP_X25519 || serverKeyShareBytes.length !== 32) {
    await records.sendAlert(ALERT_FATAL, ALERT_HANDSHAKE_FAILURE);
    throw new TlsError("handshake_failure", "unsupported or missing ServerHello key_share", ALERT_HANDSHAKE_FAILURE);
  }

  const sharedSecretOpt = x25519SharedSecret(x25519Priv, serverKeyShareBytes);
  ctZeroize(x25519Priv);
  if (sharedSecretOpt === null || allZeros(sharedSecretOpt!)) {
    await records.sendAlert(ALERT_FATAL, ALERT_HANDSHAKE_FAILURE);
    throw new TlsError("handshake_failure", "all-zero X25519 shared secret", ALERT_HANDSHAKE_FAILURE);
  }
  let sharedSecret = sharedSecretOpt!;

  transcript.update(shMsg.rawMsg);
  const shHash = transcript.digest();

  // Key schedule: Early Secret -> Handshake Secret
  let pskInput: u8[] = zero32();
  if (offeredPsk !== null) {
    let pskOwned = offeredPsk!;
    if (pskSelected) {
      pskInput = pskOwned;
    } else {
      ctZeroize(pskOwned);
    }
  }
  const emptySalt: u8[] = [];
  let earlySecret = fishHkdfExtract("sha256", emptySalt, pskInput);
  ctZeroize(pskInput);
  let derivedEarly = deriveSecret(earlySecret, "derived", emptySha256());
  let handshakeSecret = fishHkdfExtract("sha256", derivedEarly, sharedSecret);
  ctZeroize(sharedSecret);
  ctZeroize(earlySecret);
  ctZeroize(derivedEarly);

  let clientHsSecret = deriveSecret(handshakeSecret, "c hs traffic", shHash);
  let serverHsSecret = deriveSecret(handshakeSecret, "s hs traffic", shHash);

  records.readState.setTrafficSecret(selectedSuite, serverHsSecret.clone());
  records.writeState.setTrafficSecret(selectedSuite, clientHsSecret.clone());

  // Read EncryptedExtensions
  const eeMsg = await records.readHandshakeMessage();
  if (eeMsg.msgType !== HS_ENCRYPTED_EXTENSIONS) {
    await records.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
    throw new TlsError("unexpected_message", "expected EncryptedExtensions", ALERT_UNEXPECTED_MESSAGE);
  }
  let alpnNegotiated: string | null = null;
  let eeReader = new ByteReader(eeMsg.body);
  const eeExtsBytes = eeReader.readVec16();
  let eeExtReader = new ByteReader(eeExtsBytes);
  while (!eeExtReader.eof()) {
    const extType = eeExtReader.readU16();
    const extData = eeExtReader.readVec16();
    if (extType === EXT_ALPN) {
      if (options.alpnProtocols === undefined || options.alpnProtocols!.length === 0) {
        await records.sendAlert(ALERT_FATAL, ALERT_UNSUPPORTED_EXTENSION);
        throw new TlsError("unsupported_extension", "server sent unsolicited ALPN extension", ALERT_UNSUPPORTED_EXTENSION);
      }
      const protos = parseAlpnExtension(extData);
      if (protos.length !== 1) {
        await records.sendAlert(ALERT_FATAL, ALERT_DECODE_ERROR);
        throw new TlsError("decode_error", "server ALPN must contain exactly one protocol", ALERT_DECODE_ERROR);
      }
      const chosen = protos[0]!;
      let matched = false;
      const offered: Ref<string[]> = options.alpnProtocols!;
      for (let i: usize = 0; i < offered.length; i++) {
        if (offered[i]! === chosen) matched = true;
      }
      if (!matched) {
        await records.sendAlert(ALERT_FATAL, ALERT_NO_APPLICATION_PROTOCOL);
        throw new TlsError("alpn_mismatch", "server selected unoffered ALPN protocol", ALERT_NO_APPLICATION_PROTOCOL);
      }
      alpnNegotiated = chosen;
    }
  }
  transcript.update(eeMsg.rawMsg);

  let verifiedChain: X509Certificate[] = [];

  if (!pskSelected) {
    // Read Certificate
    const certMsg = await records.readHandshakeMessage();
    if (certMsg.msgType !== HS_CERTIFICATE) {
      await records.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
      throw new TlsError("unexpected_message", "expected Certificate", ALERT_UNEXPECTED_MESSAGE);
    }
    let certReader = new ByteReader(certMsg.body);
    const reqCtx = certReader.readVec8();
    if (reqCtx.length !== 0) {
      await records.sendAlert(ALERT_FATAL, ALERT_ILLEGAL_PARAMETER);
      throw new TlsError("illegal_parameter", "server Certificate must have empty request context", ALERT_ILLEGAL_PARAMETER);
    }
    const certListBytes = certReader.readVec24();
    let listReader = new ByteReader(certListBytes);
    let certDers: u8[][] = [];
    while (!listReader.eof()) {
      const der = listReader.readVec24();
      const _entryExts = listReader.readVec16();
      certDers.push(der);
      if (certDers.length > MAX_CERT_CHAIN_LEN) {
        await records.sendAlert(ALERT_FATAL, ALERT_BAD_CERTIFICATE);
        throw new TlsError("bad_certificate", "server certificate chain exceeds maximum length", ALERT_BAD_CERTIFICATE);
      }
    }
    if (certDers.length === 0) {
      await records.sendAlert(ALERT_FATAL, ALERT_BAD_CERTIFICATE);
      throw new TlsError("bad_certificate", "server sent empty certificate list", ALERT_BAD_CERTIFICATE);
    }

    if (rejectUnauthorized) {
      let roots: u8[][] = [];
      if (options.trustedRoots !== undefined) {
        const r = options.trustedRoots!;
        for (let i: usize = 0; i < r.length; i++) roots.push(r[i]!.clone());
      }
      if (options.trustedRootsPem !== undefined && options.trustedRootsPem!.length > 0) {
        const pemRoots = parsePemCertificates(options.trustedRootsPem!);
        for (let i: usize = 0; i < pemRoots.length; i++) roots.push(pemRoots[i]!.clone());
      }
      const nowMs = options.nowMs !== undefined ? options.nowMs! : -1;
      try {
        verifiedChain = verifyX509Chain(certDers, roots, serverName, nowMs);
      } catch (e) {
        if (e instanceof TlsError) {
          await records.sendAlert(ALERT_FATAL, e.alert);
        }
        throw e;
      }
    } else {
      for (let i: usize = 0; i < certDers.length; i++) {
        verifiedChain.push(parseX509Certificate(certDers[i]!));
      }
    }

    transcript.update(certMsg.rawMsg);
    const certHash = transcript.digest();

    // Read CertificateVerify
    const cvMsg = await records.readHandshakeMessage();
    if (cvMsg.msgType !== HS_CERTIFICATE_VERIFY) {
      await records.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
      throw new TlsError("unexpected_message", "expected CertificateVerify", ALERT_UNEXPECTED_MESSAGE);
    }
    let cvReader = new ByteReader(cvMsg.body);
    const sigScheme = cvReader.readU16();
    const sigBytes = cvReader.readVec16();
    if (!cvReader.eof()) {
      throw new TlsError("decode_error", "trailing bytes in CertificateVerify", ALERT_DECODE_ERROR);
    }
    const leafCert: Ref<X509Certificate> = verifiedChain[0]!;
    const ok = verifyCertVerify(
      leafCert.publicKey,
      sigScheme,
      sigBytes,
      certHash,
      "TLS 1.3, server CertificateVerify",
    );
    if (!ok) {
      await records.sendAlert(ALERT_FATAL, ALERT_DECRYPT_ERROR);
      throw new TlsError("decrypt_error", "server CertificateVerify signature invalid", ALERT_DECRYPT_ERROR);
    }
    transcript.update(cvMsg.rawMsg);
  }

  // Read Server Finished
  const beforeSfHash = transcript.digest();
  const sfMsg = await records.readHandshakeMessage();
  if (sfMsg.msgType !== HS_FINISHED) {
    await records.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
    throw new TlsError("unexpected_message", "expected server Finished", ALERT_UNEXPECTED_MESSAGE);
  }
  const expectedSf = computeFinishedVerifyData(serverHsSecret, beforeSfHash);
  if (!ctEqBytes(sfMsg.body, expectedSf)) {
    await records.sendAlert(ALERT_FATAL, ALERT_DECRYPT_ERROR);
    throw new TlsError("decrypt_error", "server Finished verify_data mismatch", ALERT_DECRYPT_ERROR);
  }
  await records.assertNoBufferedHandshake();
  transcript.update(sfMsg.rawMsg);
  const afterSfHash = transcript.digest();

  // Derive Master Secret and Application Traffic Secrets
  let derivedHs = deriveSecret(handshakeSecret, "derived", emptySha256());
  let masterSecret = fishHkdfExtract("sha256", derivedHs, zero32());
  ctZeroize(handshakeSecret);
  ctZeroize(derivedHs);

  const clientAppSecret = deriveSecret(masterSecret, "c ap traffic", afterSfHash);
  const serverAppSecret = deriveSecret(masterSecret, "s ap traffic", afterSfHash);

  // Send Client Finished under client handshake key
  const cfVerify = computeFinishedVerifyData(clientHsSecret, afterSfHash);
  const cfMsg = frameHandshakeMessage(HS_FINISHED, cfVerify);
  transcript.update(cfMsg);
  await records.writeRecord(RECORD_HANDSHAKE, cfMsg);
  const afterCfHash = transcript.digest();

  const resumptionMasterSecret = deriveSecret(masterSecret, "res master", afterCfHash);
  ctZeroize(masterSecret);
  ctZeroize(clientHsSecret);
  ctZeroize(serverHsSecret);

  // Switch to application traffic keys
  records.readState.setTrafficSecret(selectedSuite, serverAppSecret);
  records.writeState.setTrafficSecret(selectedSuite, clientAppSecret);
  records.markHandshakeComplete();

  const connNowMs = options.nowMs !== undefined ? options.nowMs! : -1;
  return new Tls13Connection<T>(
    records,
    false,
    selectedSuite,
    alpnNegotiated,
    serverName,
    pskSelected,
    verifiedChain,
    resumptionMasterSecret,
    null,
    connNowMs,
  );
}

// ============================================================================
// TLS 1.3 Server Handshake (RFC 8446)
// ============================================================================

export async function tls13ServerHandshake<T extends TlsTransport>(
  transport: T,
  options: Tls13ServerOptions,
): Promise<Tls13Connection<T>> throws TlsError | IoError {
  let records = new RecordLayer<T>(transport);
  let transcript = new Sha256State();

  const serverSuites = options.cipherSuites ?? [
    TLS_CHACHA20_POLY1305_SHA256,
    TLS_AES_128_GCM_SHA256,
  ];
  assert(serverSuites.length > 0, "server requires at least one TLS 1.3 cipher suite");
  assert(options.certificateChain.length > 0, "server requires at least one certificate");

  // Read ClientHello
  const chMsg = await records.readHandshakeMessage();
  if (chMsg.msgType !== HS_CLIENT_HELLO) {
    await records.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
    throw new TlsError("unexpected_message", "expected ClientHello", ALERT_UNEXPECTED_MESSAGE);
  }
  await records.assertNoBufferedHandshake();
  let chReader = new ByteReader(chMsg.body);
  const _legacyVer = chReader.readU16();
  const _clientRandom = chReader.readBytes(32);
  const legacySessionId = chReader.readVec8();
  const csBytes = chReader.readVec16();
  let clientSuites: u16[] = [];
  let csReader = new ByteReader(csBytes);
  while (!csReader.eof()) {
    clientSuites.push(csReader.readU16());
  }
  const _compMethods = chReader.readVec8();
  const extsBytes = chReader.readVec16();
  if (!chReader.eof()) {
    throw new TlsError("decode_error", "trailing bytes in ClientHello", ALERT_DECODE_ERROR);
  }

  // Select cipher suite using server preference order (ChaCha20-Poly1305 first)
  let selectedSuite: u16 = 0 as u16;
  for (let i: usize = 0; i < serverSuites.length; i++) {
    const s = serverSuites[i]!;
    let offered = false;
    for (let j: usize = 0; j < clientSuites.length; j++) {
      if (clientSuites[j]! === s) offered = true;
    }
    if (offered) {
      selectedSuite = s;
      break;
    }
  }
  if (selectedSuite === (0 as u16)) {
    await records.sendAlert(ALERT_FATAL, ALERT_HANDSHAKE_FAILURE);
    throw new TlsError("handshake_failure", "no mutually supported TLS 1.3 cipher suite", ALERT_HANDSHAKE_FAILURE);
  }

  let supportsTls13 = false;
  let sni = "";
  let clientAlpn: string[] = [];
  let clientX25519Key: u8[] | null = null;
  let clientP256Key: u8[] | null = null;
  let pskDheModeOffered = false;
  let pskIdentity: u8[] | null = null;
  let pskBinder: u8[] | null = null;
  let pskBindersSectionLen: usize = 0;

  let extReader = new ByteReader(extsBytes);
  while (!extReader.eof()) {
    const extType = extReader.readU16();
    const extData = extReader.readVec16();
    if (extType === EXT_SUPPORTED_VERSIONS) {
      let er = new ByteReader(extData);
      const versBytes = er.readVec8();
      let vr = new ByteReader(versBytes);
      while (!vr.eof()) {
        if (vr.readU16() === TLS_VERSION_13) supportsTls13 = true;
      }
    } else if (extType === EXT_SERVER_NAME) {
      sni = parseSniExtension(extData);
    } else if (extType === EXT_ALPN) {
      clientAlpn = parseAlpnExtension(extData);
    } else if (extType === EXT_KEY_SHARE) {
      let er = new ByteReader(extData);
      const ksList = er.readVec16();
      let kr = new ByteReader(ksList);
      while (!kr.eof()) {
        const grp = kr.readU16();
        const keyBytes = kr.readVec16();
        if (grp === TLS_GROUP_X25519 && keyBytes.length === 32) {
          clientX25519Key = keyBytes;
        } else if (grp === TLS_GROUP_SECP256R1 && keyBytes.length === 65) {
          clientP256Key = keyBytes;
        }
      }
    } else if (extType === EXT_PSK_KEY_EXCHANGE_MODES) {
      let er = new ByteReader(extData);
      const modes = er.readVec8();
      for (let i: usize = 0; i < modes.length; i++) {
        if (modes[i]! === PSK_DHE_KE) pskDheModeOffered = true;
      }
    } else if (extType === EXT_PRE_SHARED_KEY) {
      // RFC 8446 Section 4.2.11: pre_shared_key must be the last extension
      if (!extReader.eof()) {
        await records.sendAlert(ALERT_FATAL, ALERT_DECODE_ERROR);
        throw new TlsError("decode_error", "pre_shared_key must be last extension", ALERT_DECODE_ERROR);
      }
      let er = new ByteReader(extData);
      const idsBytes = er.readVec16();
      const bindersStart = er.pos;
      const bindersBytes = er.readVec16();
      pskBindersSectionLen = er.pos - bindersStart;
      if (!er.eof()) {
        throw new TlsError("decode_error", "trailing bytes in pre_shared_key", ALERT_DECODE_ERROR);
      }
      let ir = new ByteReader(idsBytes);
      if (!ir.eof()) {
        pskIdentity = ir.readVec16();
        const _obfAge = ir.readU32();
      }
      let br = new ByteReader(bindersBytes);
      if (!br.eof()) {
        pskBinder = br.readVec8();
      }
    }
  }

  if (!supportsTls13) {
    await records.sendAlert(ALERT_FATAL, ALERT_PROTOCOL_VERSION);
    throw new TlsError("protocol_version", "client does not support TLS 1.3", ALERT_PROTOCOL_VERSION);
  }

  // Negotiate ALPN (RFC 7301 Section 3.2)
  let alpnNegotiated: string | null = null;
  if (options.alpnProtocols !== undefined && options.alpnProtocols!.length > 0 && clientAlpn.length > 0) {
    const srvAlpn = options.alpnProtocols!;
    for (let i: usize = 0; i < srvAlpn.length; i++) {
      const candidate = srvAlpn[i]!;
      for (let j: usize = 0; j < clientAlpn.length; j++) {
        if (clientAlpn[j]! === candidate) {
          alpnNegotiated = candidate.clone();
          break;
        }
      }
      if (alpnNegotiated !== null) break;
    }
    if (alpnNegotiated === null) {
      await records.sendAlert(ALERT_FATAL, ALERT_NO_APPLICATION_PROTOCOL);
      throw new TlsError("no_application_protocol", "no mutually supported ALPN protocol", ALERT_NO_APPLICATION_PROTOCOL);
    }
  }

  // Attempt PSK session resumption if sessionStore and PSK identity are present
  let resumed = false;
  let resumedPsk: u8[] | null = null;
  if (
    options.sessionStore !== undefined &&
    pskDheModeOffered &&
    pskIdentity !== null &&
    pskBinder !== null &&
    pskBindersSectionLen > 0 &&
    pskBindersSectionLen < chMsg.rawMsg.length
  ) {
    const stored = options.sessionStore!.lookup(pskIdentity!);
    if (stored !== null && stored!.cipherSuite === selectedSuite) {
      const emptySalt: u8[] = [];
      let earlyForBinder = fishHkdfExtract("sha256", emptySalt, stored!.psk);
      let binderKey = deriveSecret(earlyForBinder, "res binder", emptySha256());
      const truncLen = chMsg.rawMsg.length - pskBindersSectionLen;
      const truncHash = fishSha256(sliceBytes(chMsg.rawMsg, 0, truncLen));
      const expectedBinder = computeFinishedVerifyData(binderKey, truncHash);
      ctZeroize(earlyForBinder);
      ctZeroize(binderKey);
      if (ctEqBytes(pskBinder!, expectedBinder)) {
        resumed = true;
        resumedPsk = stored!.psk;
      } else {
        await records.sendAlert(ALERT_FATAL, ALERT_DECRYPT_ERROR);
        throw new TlsError("decrypt_error", "PSK binder verification failed", ALERT_DECRYPT_ERROR);
      }
    }
  }

  // Perform ephemeral key exchange (prefer X25519)
  let chosenGroup: u16 = 0 as u16;
  let serverPubKey: u8[] = [];
  let sharedSecret: u8[] = [];
  if (clientX25519Key !== null) {
    chosenGroup = TLS_GROUP_X25519;
    let priv = randomBytes(32);
    serverPubKey = x25519PublicKey(priv);
    const secOpt = x25519SharedSecret(priv, clientX25519Key!);
    ctZeroize(priv);
    if (secOpt === null) {
      await records.sendAlert(ALERT_FATAL, ALERT_HANDSHAKE_FAILURE);
      throw new TlsError("handshake_failure", "all-zero X25519 shared secret", ALERT_HANDSHAKE_FAILURE);
    }
    sharedSecret = secOpt!;
  } else if (clientP256Key !== null) {
    chosenGroup = TLS_GROUP_SECP256R1;
    let priv = randomBytes(32);
    const pubOpt = p256PublicKey(priv);
    const secOpt = p256Ecdh(priv, clientP256Key!);
    ctZeroize(priv);
    if (pubOpt === null || secOpt === null) {
      await records.sendAlert(ALERT_FATAL, ALERT_HANDSHAKE_FAILURE);
      throw new TlsError("handshake_failure", "P-256 key exchange failed", ALERT_HANDSHAKE_FAILURE);
    }
    serverPubKey = pubOpt!;
    sharedSecret = secOpt!;
  } else {
    await records.sendAlert(ALERT_FATAL, ALERT_MISSING_EXTENSION);
    throw new TlsError("missing_extension", "ClientHello missing supported key_share", ALERT_MISSING_EXTENSION);
  }
  if (allZeros(sharedSecret)) {
    await records.sendAlert(ALERT_FATAL, ALERT_HANDSHAKE_FAILURE);
    throw new TlsError("handshake_failure", "all-zero ECDH shared secret", ALERT_HANDSHAKE_FAILURE);
  }

  transcript.update(chMsg.rawMsg);

  // Build and send ServerHello
  let shExts = new ByteWriter();
  let svOut = new ByteWriter();
  svOut.writeU16(TLS_VERSION_13);
  shExts.writeBytes(encodeExtension(EXT_SUPPORTED_VERSIONS, svOut.toBytes()));

  let ksOut = new ByteWriter();
  ksOut.writeU16(chosenGroup);
  ksOut.writeVec16(serverPubKey);
  shExts.writeBytes(encodeExtension(EXT_KEY_SHARE, ksOut.toBytes()));

  if (resumed) {
    let pskOut = new ByteWriter();
    pskOut.writeU16(0 as u16); // selected_identity = 0
    shExts.writeBytes(encodeExtension(EXT_PRE_SHARED_KEY, pskOut.toBytes()));
  }

  let shBody = new ByteWriter();
  shBody.writeU16(TLS_LEGACY_VERSION);
  shBody.writeBytes(randomBytes(32));
  shBody.writeVec8(legacySessionId);
  shBody.writeU16(selectedSuite);
  shBody.writeU8(0x00 as u8);
  shBody.writeVec16(shExts.toBytes());

  const shMsg = frameHandshakeMessage(HS_SERVER_HELLO, shBody.toBytes());
  transcript.update(shMsg);
  const shHash = transcript.digest();
  await records.writeRecord(RECORD_HANDSHAKE, shMsg);

  // Key schedule: Early Secret -> Handshake Secret
  let pskInput: u8[] = zero32();
  if (resumedPsk !== null) {
    let pskOwned = resumedPsk!;
    if (resumed) {
      pskInput = pskOwned;
    } else {
      ctZeroize(pskOwned);
    }
  }
  const emptySalt: u8[] = [];
  let earlySecret = fishHkdfExtract("sha256", emptySalt, pskInput);
  ctZeroize(pskInput);
  let derivedEarly = deriveSecret(earlySecret, "derived", emptySha256());
  let handshakeSecret = fishHkdfExtract("sha256", derivedEarly, sharedSecret);
  ctZeroize(sharedSecret);
  ctZeroize(earlySecret);
  ctZeroize(derivedEarly);

  let clientHsSecret = deriveSecret(handshakeSecret, "c hs traffic", shHash);
  let serverHsSecret = deriveSecret(handshakeSecret, "s hs traffic", shHash);

  records.readState.setTrafficSecret(selectedSuite, clientHsSecret.clone());
  records.writeState.setTrafficSecret(selectedSuite, serverHsSecret.clone());

  // Send EncryptedExtensions
  let eeExts = new ByteWriter();
  if (alpnNegotiated !== null) {
    eeExts.writeBytes(encodeAlpnExtension([alpnNegotiated!]));
  }
  let eeBody = new ByteWriter();
  eeBody.writeVec16(eeExts.toBytes());
  const eeMsg = frameHandshakeMessage(HS_ENCRYPTED_EXTENSIONS, eeBody.toBytes());
  transcript.update(eeMsg);
  await records.writeRecord(RECORD_HANDSHAKE, eeMsg);

  // Send Certificate and CertificateVerify on full handshake (skipped on PSK resumption)
  if (!resumed) {
    let certEntries = new ByteWriter();
    for (let i: usize = 0; i < options.certificateChain.length; i++) {
      certEntries.writeVec24(options.certificateChain[i]!);
      certEntries.writeU16(0 as u16); // empty per-cert extensions
    }
    let certBody = new ByteWriter();
    certBody.writeU8(0 as u8); // empty certificate_request_context
    certBody.writeVec24(certEntries.toBytes());
    const certMsg = frameHandshakeMessage(HS_CERTIFICATE, certBody.toBytes());
    transcript.update(certMsg);
    await records.writeRecord(RECORD_HANDSHAKE, certMsg);

    const certHash = transcript.digest();
    const signed = signCertVerify(
      options.privateKey,
      certHash,
      "TLS 1.3, server CertificateVerify",
    );
    let cvBody = new ByteWriter();
    cvBody.writeU16(signed.scheme);
    cvBody.writeVec16(signed.signature);
    const cvMsg = frameHandshakeMessage(HS_CERTIFICATE_VERIFY, cvBody.toBytes());
    transcript.update(cvMsg);
    await records.writeRecord(RECORD_HANDSHAKE, cvMsg);
  }

  // Send Server Finished
  const beforeSfHash = transcript.digest();
  const sfVerify = computeFinishedVerifyData(serverHsSecret, beforeSfHash);
  const sfMsg = frameHandshakeMessage(HS_FINISHED, sfVerify);
  transcript.update(sfMsg);
  const afterSfHash = transcript.digest();
  await records.writeRecord(RECORD_HANDSHAKE, sfMsg);

  // Derive Master Secret and Application Traffic Secrets
  let derivedHs = deriveSecret(handshakeSecret, "derived", emptySha256());
  let masterSecret = fishHkdfExtract("sha256", derivedHs, zero32());
  ctZeroize(handshakeSecret);
  ctZeroize(derivedHs);

  const clientAppSecret = deriveSecret(masterSecret, "c ap traffic", afterSfHash);
  const serverAppSecret = deriveSecret(masterSecret, "s ap traffic", afterSfHash);

  // Switch server write state to application traffic key
  records.writeState.setTrafficSecret(selectedSuite, serverAppSecret);

  // Read and verify Client Finished
  const cfMsg = await records.readHandshakeMessage();
  if (cfMsg.msgType !== HS_FINISHED) {
    await records.sendAlert(ALERT_FATAL, ALERT_UNEXPECTED_MESSAGE);
    throw new TlsError("unexpected_message", "expected client Finished", ALERT_UNEXPECTED_MESSAGE);
  }
  const expectedCf = computeFinishedVerifyData(clientHsSecret, afterSfHash);
  if (!ctEqBytes(cfMsg.body, expectedCf)) {
    await records.sendAlert(ALERT_FATAL, ALERT_DECRYPT_ERROR);
    throw new TlsError("decrypt_error", "client Finished verify_data mismatch", ALERT_DECRYPT_ERROR);
  }
  await records.assertNoBufferedHandshake();
  transcript.update(cfMsg.rawMsg);
  const afterCfHash = transcript.digest();

  const resumptionMasterSecret = deriveSecret(masterSecret, "res master", afterCfHash);
  ctZeroize(masterSecret);
  ctZeroize(clientHsSecret);
  ctZeroize(serverHsSecret);

  // Switch server read state to application traffic key
  records.readState.setTrafficSecret(selectedSuite, clientAppSecret);
  records.markHandshakeComplete();

  const hasStore = options.sessionStore !== undefined;
  const storeOrNull: Tls13SessionStore | null =
    options.sessionStore !== undefined ? options.sessionStore! : null;

  let conn = new Tls13Connection<T>(
    records,
    true,
    selectedSuite,
    alpnNegotiated,
    sni,
    resumed,
    [],
    resumptionMasterSecret,
    storeOrNull,
  );

  // Automatically issue a NewSessionTicket if a session store is configured
  const shouldSendTicket = options.sendSessionTicket ?? true;
  if (hasStore && shouldSendTicket) {
    const lifetime = options.ticketLifetimeSecs ?? (3600 as u32);
    await conn.sendNewSessionTicket(lifetime);
  }

  return conn;
}

// ============================================================================
// High-Level TCP Convenience Helper
// ============================================================================

export async function tls13Connect(
  host: string,
  port: i64,
  options: Tls13ClientOptions = {},
): Promise<Tls13Connection<TcpTlsTransport>> throws TlsError | IoError {
  const stream = await TcpStream.connect(host, port);
  const closer = stream.clone();
  const transport = new TcpTlsTransport(stream);
  let effectiveOpts = options;
  if (effectiveOpts.serverName === undefined) {
    effectiveOpts.serverName = host.clone();
  }
  try {
    return await tls13ClientHandshake(transport, effectiveOpts);
  } catch (e) {
    closer.shutdown("both");
    throw e;
  }
}
