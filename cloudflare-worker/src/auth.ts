const encoder = new TextEncoder();
const decoder = new TextDecoder();

function base64UrlEncode(bytes: Uint8Array): string {
  let binary = '';
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
}

function base64UrlDecode(str: string): Uint8Array<ArrayBuffer> {
  const padded = str.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - (str.length % 4)) % 4);
  const binary = atob(padded);
  const out = new Uint8Array(new ArrayBuffer(binary.length));
  for (let i = 0; i < binary.length; i++) {
    out[i] = binary.charCodeAt(i);
  }
  return out;
}

async function importHmacKey(secret: string): Promise<CryptoKey> {
  return crypto.subtle.importKey(
    'raw',
    encoder.encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign', 'verify'],
  );
}

export async function signJwt(userId: string, secret: string, ttlSeconds = 30 * 86400): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const header = base64UrlEncode(encoder.encode(JSON.stringify({ alg: 'HS256', typ: 'JWT' })));
  const payload = base64UrlEncode(
    encoder.encode(JSON.stringify({ sub: userId, iat: now, exp: now + ttlSeconds })),
  );
  const signingInput = `${header}.${payload}`;
  const key = await importHmacKey(secret);
  const sig = new Uint8Array(await crypto.subtle.sign('HMAC', key, encoder.encode(signingInput)));
  return `${signingInput}.${base64UrlEncode(sig)}`;
}

export async function verifyJwt(token: string, secret: string): Promise<string> {
  const parts = token.split('.');
  if (parts.length !== 3) {
    throw new Error('登录凭证格式无效');
  }
  const [header, payload, sigB64] = parts;
  const key = await importHmacKey(secret);
  const sigBytes = base64UrlDecode(sigB64);
  const valid = await crypto.subtle.verify('HMAC', key, sigBytes, encoder.encode(`${header}.${payload}`));
  if (!valid) {
    throw new Error('登录凭证签名无效');
  }
  const claims = JSON.parse(decoder.decode(base64UrlDecode(payload))) as { sub?: string; exp?: number };
  if (!claims.sub) {
    throw new Error('登录凭证缺少用户标识');
  }
  if (claims.exp && claims.exp < Math.floor(Date.now() / 1000)) {
    throw new Error('登录凭证已过期');
  }
  return String(claims.sub);
}

export function decodeUnverifiedJwsPayload(jws: string): Record<string, unknown> {
  const parts = jws.split('.');
  if (parts.length !== 3) {
    throw new Error('无效的 Apple JWS 凭证格式');
  }
  return JSON.parse(decoder.decode(base64UrlDecode(parts[1]))) as Record<string, unknown>;
}
