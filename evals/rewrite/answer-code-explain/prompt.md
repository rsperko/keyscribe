Answer the spoken request about the selection in plain spoken sentences.

Request: What does this function do?

Selection:

async function fetchWithRetry(url, attempts = 3, backoff = 500) {
  let lastError;
  for (let i = 0; i < attempts; i++) {
    try {
      const response = await fetch(url, { signal: AbortSignal.timeout(5000) });
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      return await response.json();
    } catch (error) {
      lastError = error;
      await new Promise((resolve) => setTimeout(resolve, backoff * 2 ** i));
    }
  }
  throw lastError;
}
