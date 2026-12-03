"""Probe only the explicitly selected provider; unavailable service is never PASS."""
from __future__ import annotations

import json
import os
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def probe(config: dict[str, str], opener=None) -> dict:
    provider_id = config.get("PROVIDER_ID", "").strip()
    result = {"providerID": provider_id, "status": "BLOCKED", "reason": "explicit selection or credential missing"}
    if not all(config.get(key, "").strip() for key in ("PROVIDER_ID", "PROVIDER_BASE_URL", "PROVIDER_MODEL", "PROVIDER_PROTOCOL", "PROVIDER_API_KEY")):
        return result
    parsed = urllib.parse.urlsplit(config["PROVIDER_BASE_URL"])
    if parsed.scheme != "https" or not parsed.netloc or parsed.username or parsed.password or parsed.query or parsed.fragment:
        return result | {"status": "FAIL", "reason": "base URL must be HTTPS without credentials, query, or fragment"}
    protocol = config["PROVIDER_PROTOCOL"]
    model = config["PROVIDER_MODEL"].strip()
    if protocol == "anthropic":
        endpoint = "messages"
        payload = {"model": model, "max_tokens": 16, "messages": [{"role": "user", "content": "Reply OK"}]}
    elif protocol == "openai_chat":
        endpoint = "chat/completions"
        payload = {"model": model, "max_tokens": 16, "messages": [{"role": "user", "content": "Reply OK"}]}
    elif protocol == "openai_responses":
        endpoint = "responses"
        payload = {"model": model, "max_output_tokens": 32, "input": "Reply OK"}
    else:
        return result | {"status": "FAIL", "reason": "unsupported protocol"}
    headers = {"Content-Type": "application/json", "Accept": "application/json", "User-Agent": "CloudCode-iOS-live-smoke/3"}
    auth = config.get("PROVIDER_AUTH_MODE", "bearer")
    if auth not in {"bearer", "x-api-key", "both"}:
        return result | {"status": "FAIL", "reason": "unsupported auth mode"}
    if auth in {"bearer", "both"}:
        headers["Authorization"] = "Bearer " + config["PROVIDER_API_KEY"]
    if auth in {"x-api-key", "both"}:
        headers["x-api-key"] = config["PROVIDER_API_KEY"]
    if protocol == "anthropic":
        headers["anthropic-version"] = "2023-06-01"
    request = urllib.request.Request(config["PROVIDER_BASE_URL"].rstrip("/") + "/" + endpoint, data=json.dumps(payload).encode(), headers=headers, method="POST")
    opener = opener or urllib.request.build_opener(NoRedirect()).open
    try:
        with opener(request, timeout=45) as response:
            status = response.status
            content_type = response.headers.get("Content-Type", "")
            body = response.read(262145)
    except urllib.error.HTTPError as error:
        blocked = error.code in {401, 402, 403, 408, 429} or error.code >= 500
        error.close()
        return result | {"status": "BLOCKED" if blocked else "FAIL", "reason": "provider HTTP rejection", "httpStatus": error.code}
    except (urllib.error.URLError, TimeoutError, OSError):
        return result | {"reason": "provider connection unavailable"}
    result |= {"httpStatus": status, "protocol": protocol, "model": model}
    if not 200 <= status < 300 or "json" not in content_type.lower() or len(body) > 262144:
        return result | {"status": "FAIL", "reason": "response is not a bounded successful JSON inference"}
    try:
        data = json.loads(body)
        if not isinstance(data, dict) or data.get("error"):
            raise ValueError("error response")
        if protocol == "anthropic":
            texts = [block.get("text", "") for block in data.get("content", []) if isinstance(block, dict) and block.get("type") == "text"]
        elif protocol == "openai_chat":
            texts = [choice.get("message", {}).get("content", "") for choice in data.get("choices", []) if isinstance(choice, dict)]
        else:
            texts = [part.get("text", "") for output in data.get("output", []) if isinstance(output, dict) for part in output.get("content", []) if isinstance(part, dict) and part.get("type") == "output_text"]
        if not any(isinstance(text, str) and text.strip() for text in texts):
            raise ValueError("no generated text")
    except (ValueError, TypeError, AttributeError):
        return result | {"status": "FAIL", "reason": "response did not contain generated text"}
    return result | {"status": "PASS", "reason": "selected provider returned generated text"}


def main() -> int:
    result = probe(dict(os.environ))
    Path("provider-live-result.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as stream:
            stream.write(f"Provider live inference: **{result['status']}** — {result['reason']}.\n")
    print(json.dumps(result))
    return 0 if result["status"] == "PASS" else 2 if result["status"] == "BLOCKED" else 1


if __name__ == "__main__":
    raise SystemExit(main())
