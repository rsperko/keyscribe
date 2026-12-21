Answer the spoken request about the selection in plain spoken sentences.

Request: What does this function do?

Selection:

def fetch_with_retry(url, attempts=3, backoff=0.5):
    last_error = None
    for i in range(attempts):
        try:
            response = requests.get(url, timeout=5)
            response.raise_for_status()
            return response.json()
        except requests.RequestException as error:
            last_error = error
            time.sleep(backoff * (2 ** i))
    raise last_error
