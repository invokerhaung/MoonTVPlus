import type { AuthInfo } from './auth';

const userInvalidBefore = new Map<string, number>();
const deviceInvalidBefore = new Map<string, number>();
const MAX_INVALIDATION_ENTRIES = 2000;

function capMap(m: Map<string, number>): void {
  if (m.size > MAX_INVALIDATION_ENTRIES) {
    const oldest = m.keys().next().value;
    if (oldest !== undefined) m.delete(oldest);
  }
}

function makeDeviceKey(username: string, tokenId: string): string {
  return `${username}:${tokenId}`;
}

export function invalidateUserAccessTokens(username: string, invalidatedAt = Date.now()): void {
  const current = userInvalidBefore.get(username) || 0;
  if (invalidatedAt > current) {
    userInvalidBefore.set(username, invalidatedAt);
    capMap(userInvalidBefore);
  }
}

export function invalidateDeviceAccessToken(
  username: string,
  tokenId: string,
  invalidatedAt = Date.now()
): void {
  const key = makeDeviceKey(username, tokenId);
  const current = deviceInvalidBefore.get(key) || 0;
  if (invalidatedAt > current) {
    deviceInvalidBefore.set(key, invalidatedAt);
    capMap(deviceInvalidBefore);
  }
}

export function isAccessTokenInvalidated(authInfo: AuthInfo | null): boolean {
  if (!authInfo?.username || !authInfo.timestamp) {
    return false;
  }

  const userInvalidatedAt = userInvalidBefore.get(authInfo.username);
  if (userInvalidatedAt && authInfo.timestamp <= userInvalidatedAt) {
    return true;
  }

  if (authInfo.tokenId) {
    const deviceInvalidatedAt = deviceInvalidBefore.get(
      makeDeviceKey(authInfo.username, authInfo.tokenId)
    );
    if (deviceInvalidatedAt && authInfo.timestamp <= deviceInvalidatedAt) {
      return true;
    }
  }

  return false;
}

export function getAccessTokenInvalidationState() {
  return {
    userInvalidBefore,
    deviceInvalidBefore,
  };
}
