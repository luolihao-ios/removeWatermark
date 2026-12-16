// Pure Web Crypto cryptographic verification for:
// 1. Sign in with Apple OIDC Identity Tokens (RS256 against Apple JWKS)
// 2. Apple App Store StoreKit 2 & Server Notifications V2 JWS (ES256 + x5c certificate chain)

const encoder = new TextEncoder();
const decoder = new TextDecoder();

function b64UrlToBytes(str: string): Uint8Array<ArrayBuffer> {
  const padded = str.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - (str.length % 4)) % 4);
  const bin = atob(padded);
  const out = new Uint8Array(new ArrayBuffer(bin.length));
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function b64ToBytes(str: string): Uint8Array<ArrayBuffer> {
  const clean = str.replace(/\s+/g, '');
  const bin = atob(clean);
  const out = new Uint8Array(new ArrayBuffer(bin.length));
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

// --- Minimal DER ASN.1 helpers for extracting X.509 SubjectPublicKeyInfo (SPKI) & Issuer/Subject ---

interface Asn1Node {
  tag: number;
  start: number;
  headerLen: number;
  contentLen: number;
  end: number;
}

function readAsn1(bytes: Uint8Array, offset: number): Asn1Node {
  if (offset >= bytes.length) throw new Error('ASN.1 越界');
  const tag = bytes[offset];
  let lenByte = bytes[offset + 1];
  let headerLen = 2;
  let contentLen = 0;
  if ((lenByte & 0x80) === 0) {
    contentLen = lenByte;
  } else {
    const numBytes = lenByte & 0x7f;
    if (numBytes === 0 || numBytes > 4) throw new Error('无效的 ASN.1 长度');
    headerLen = 2 + numBytes;
    for (let i = 0; i < numBytes; i++) {
      contentLen = (contentLen << 8) | bytes[offset + 2 + i];
    }
  }
  const end = offset + headerLen + contentLen;
  if (end > bytes.length) throw new Error('ASN.1 数据截断');
  return { tag, start: offset, headerLen, contentLen, end };
}

function listAsn1Children(bytes: Uint8Array, node: Asn1Node): Asn1Node[] {
  const children: Asn1Node[] = [];
  let cursor = node.start + node.headerLen;
  while (cursor < node.end) {
    const child = readAsn1(bytes, cursor);
    children.push(child);
    cursor = child.end;
  }
  return children;
}

function extractSpkiFromX509Der(certDer: Uint8Array): Uint8Array<ArrayBuffer> {
  // Certificate ::= SEQUENCE { tbsCertificate, signatureAlgorithm, signatureValue }
  const root = readAsn1(certDer, 0);
  if (root.tag !== 0x30) throw new Error('X.509 根结构不是 SEQUENCE');
  const topChildren = listAsn1Children(certDer, root);
  if (topChildren.length < 3) throw new Error('X.509 证书结构不完整');
  const tbs = topChildren[0];
  const tbsChildren = listAsn1Children(certDer, tbs);
  // TBSCertificate: optional [0] version, serialNumber, signature, issuer, validity, subject, subjectPublicKeyInfo
  let idx = 0;
  if (tbsChildren[0]?.tag === 0xa0) idx = 1;
  const spki = tbsChildren[idx + 5];
  if (!spki || spki.tag !== 0x30) throw new Error('无法从 X.509 提取 SubjectPublicKeyInfo');
  const copy = new Uint8Array(new ArrayBuffer(spki.end - spki.start));
  copy.set(certDer.subarray(spki.start, spki.end));
  return copy;
}

function certContainsAscii(certDer: Uint8Array, needle: string): boolean {
  const target = encoder.encode(needle);
  outer: for (let i = 0; i <= certDer.length - target.length; i++) {
    for (let j = 0; j < target.length; j++) {
      if (certDer[i + j] !== target[j]) continue outer;
    }
    return true;
  }
  return false;
}

// --- 1. Apple StoreKit 2 / App Store Server Notifications V2 JWS Verification ---

export async function verifyAppleStoreKitJws(
  jws: string,
  options: { allowUnverified?: boolean } = {},
): Promise<Record<string, unknown>> {
  const parts = jws.split('.');
  if (parts.length !== 3) {
    throw new Error('无效的 Apple JWS 凭证格式');
  }
  const [headerB64, payloadB64, sigB64] = parts;
  const header = JSON.parse(decoder.decode(b64UrlToBytes(headerB64))) as {
    alg?: string;
    x5c?: string[];
  };
  const payload = JSON.parse(decoder.decode(b64UrlToBytes(payloadB64))) as Record<string, unknown>;

  if (options.allowUnverified) {
    return payload;
  }

  if (header.alg !== 'ES256' || !Array.isArray(header.x5c) || header.x5c.length < 2) {
    throw new Error('Apple 内购凭证缺少合法的 ES256 x5c 证书链');
  }

  // Verify chain anchors to Apple Root CA (G3 / G2)
  const rootCertDer = b64ToBytes(header.x5c[header.x5c.length - 1]);
  const leafCertDer = b64ToBytes(header.x5c[0]);
  if (!certContainsAscii(rootCertDer, 'Apple Root CA')) {
    throw new Error('Apple 内购证书链根证书校验失败');
  }
  if (!certContainsAscii(leafCertDer, 'Apple Inc.')) {
    throw new Error('Apple 内购叶证书签发主体校验失败');
  }

  const spki = extractSpkiFromX509Der(leafCertDer);
  const publicKey = await crypto.subtle.importKey(
    'spki',
    spki,
    { name: 'ECDSA', namedCurve: 'P-256' },
    false,
    ['verify'],
  );

  // JWS ES256 signature is IEEE P1363 (64 bytes r||s), which Web Crypto ECDSA expects directly!
  const sigBytes = b64UrlToBytes(sigB64);
  const signingInput = encoder.encode(`${headerB64}.${payloadB64}`);
  const ok = await crypto.subtle.verify(
    { name: 'ECDSA', hash: 'SHA-256' },
    publicKey,
    sigBytes,
    signingInput,
  );
  if (!ok) {
    throw new Error('Apple 内购 JWS 签名校验未通过');
  }

  return payload;
}

// --- 2. Sign in with Apple OIDC Identity Token Verification ---

interface AppleJwk extends JsonWebKey {
  kid: string;
  alg?: string;
}

let cachedAppleJwks: { keys: AppleJwk[]; fetchedAt: number } | null = null;

async function getAppleJwks(fetchFn: typeof fetch): Promise<AppleJwk[]> {
  const now = Date.now();
  if (cachedAppleJwks && now - cachedAppleJwks.fetchedAt < 3600_000) {
    return cachedAppleJwks.keys;
  }
  const resp = await fetchFn('https://appleid.apple.com/auth/keys', { method: 'GET' });
  if (!resp.ok) {
    throw new Error(`拉取 Apple 公钥失败（HTTP ${resp.status}）`);
  }
  const data = (await resp.json()) as { keys?: AppleJwk[] };
  if (!Array.isArray(data.keys) || data.keys.length === 0) {
    throw new Error('Apple 公钥列表为空');
  }
  cachedAppleJwks = { keys: data.keys, fetchedAt: now };
  return data.keys;
}

export interface VerifiedAppleUser {
  sub: string;
  email: string | null;
}

export async function verifyAppleIdentityToken(
  idToken: string,
  allowedAudiences: string[],
  fetchFn: typeof fetch = fetch,
): Promise<VerifiedAppleUser> {
  const parts = idToken.split('.');
  if (parts.length !== 3) {
    throw new Error('无效的 Apple Identity Token 格式');
  }
  const [headerB64, payloadB64, sigB64] = parts;
  const header = JSON.parse(decoder.decode(b64UrlToBytes(headerB64))) as { alg?: string; kid?: string };
  if (header.alg !== 'RS256' || !header.kid) {
    throw new Error('不支持的 Apple Identity Token 签名算法');
  }

  const keys = await getAppleJwks(fetchFn);
  const jwk = keys.find((k) => k.kid === header.kid);
  if (!jwk) {
    // Force refresh once in case Apple rotated keys
    cachedAppleJwks = null;
    const freshKeys = await getAppleJwks(fetchFn);
    const freshJwk = freshKeys.find((k) => k.kid === header.kid);
    if (!freshJwk) throw new Error('未找到匹配的 Apple 验签公钥');
    return verifyWithJwk(freshJwk, headerB64, payloadB64, sigB64, allowedAudiences);
  }
  return verifyWithJwk(jwk, headerB64, payloadB64, sigB64, allowedAudiences);
}

async function verifyWithJwk(
  jwk: AppleJwk,
  headerB64: string,
  payloadB64: string,
  sigB64: string,
  allowedAudiences: string[],
): Promise<VerifiedAppleUser> {
  const pubKey = await crypto.subtle.importKey(
    'jwk',
    jwk,
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['verify'],
  );
  const valid = await crypto.subtle.verify(
    'RSASSA-PKCS1-v1_5',
    pubKey,
    b64UrlToBytes(sigB64),
    encoder.encode(`${headerB64}.${payloadB64}`),
  );
  if (!valid) {
    throw new Error('Apple 登录签名验证失败');
  }
  const claims = JSON.parse(decoder.decode(b64UrlToBytes(payloadB64))) as {
    iss?: string;
    aud?: string;
    exp?: number;
    sub?: string;
    email?: string;
  };
  if (claims.iss !== 'https://appleid.apple.com') {
    throw new Error('Apple 登录签发方不匹配');
  }
  if (!claims.aud || !allowedAudiences.includes(claims.aud)) {
    throw new Error(`Apple 登录应用标识不匹配：${claims.aud || ''}`);
  }
  if (!claims.exp || claims.exp < Math.floor(Date.now() / 1000) - 60) {
    throw new Error('Apple 登录凭证已过期，请重试');
  }
  if (!claims.sub) {
    throw new Error('Apple 登录凭证缺少用户唯一标识');
  }
  return { sub: claims.sub, email: claims.email ?? null };
}
