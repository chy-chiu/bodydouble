export function domainFromUrl(url) {
  try {
    return new URL(url).hostname.toLowerCase();
  } catch {
    return null;
  }
}

export function domainsMatch(actual, expected) {
  if (!actual || !expected) return false;
  const normalizedActual = actual.toLowerCase();
  const normalizedExpected = expected.toLowerCase();
  return normalizedActual === normalizedExpected || normalizedActual.endsWith(`.${normalizedExpected}`);
}
