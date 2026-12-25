#!/usr/bin/env python3
"""Sync upstream CLIProxyAPI models into new-api channel 1.

Collapses models that expose -low/-medium/-high (and optional -xhigh) suffixes
into a single base model name with reasoning_effort param_override rules, while
leaving -tiered-high / -tiered-xhigh and all other models as-is.

Additive-only: existing models in new-api are never removed so transient
upstream auth outages cannot wipe configured models.
"""

from __future__ import annotations

import json
import os
import re
import sys
import urllib.error
import urllib.request
from typing import Any

EFFORT_SUFFIXES = ("low", "medium", "high", "xhigh")
STANDALONE_SUFFIXES = ("-tiered-high", "-tiered-xhigh")


def parse_cliproxy_api_key(yaml_text: str) -> str:
    """Extract the newapi- key (or first key) from cli-proxy-api-config.yaml."""
    in_api_keys = False
    keys: list[str] = []
    for raw_line in yaml_text.splitlines():
        line = raw_line.split("#", 1)[0].rstrip()
        if not line.strip():
            continue
        if re.match(r"^api-keys\s*:", line):
            in_api_keys = True
            continue
        if in_api_keys:
            if re.match(r"^\S", line):
                break
            m = re.match(r"^\s*-\s*['\"]?([^'\"\s]+)['\"]?\s*$", line)
            if m:
                keys.append(m.group(1))
    if not keys:
        raise ValueError("No api-keys found in cli-proxy-api config")
    for k in keys:
        if k.startswith("newapi-"):
            return k
    return keys[0]


def group_upstream_models(
    upstream_models: list[str],
    exclude_models: set[str] | None = None,
) -> tuple[list[str], dict[str, set[str]]]:
    """Return (desired_model_names, merged_groups).

    merged_groups maps base_name -> set of effort suffixes found upstream
    for every base model that has at least {low, medium, high}.
    """
    excluded = exclude_models or set()
    filtered = [m.strip() for m in upstream_models if m.strip() and m.strip() not in excluded]

    candidates: dict[str, set[str]] = {}
    for model in filtered:
        if model.endswith(STANDALONE_SUFFIXES):
            continue
        for suffix in EFFORT_SUFFIXES:
            tag = f"-{suffix}"
            if model.endswith(tag) and len(model) > len(tag):
                base = model[: -len(tag)]
                candidates.setdefault(base, set()).add(suffix)
                break

    merged_groups: dict[str, set[str]] = {
        base: suffixes
        for base, suffixes in candidates.items()
        if {"low", "medium", "high"}.issubset(suffixes)
    }

    consumed: set[str] = set()
    for base, suffixes in merged_groups.items():
        for suffix in suffixes:
            consumed.add(f"{base}-{suffix}")

    desired: set[str] = set(merged_groups.keys())
    for model in filtered:
        if model not in consumed:
            desired.add(model)

    return sorted(desired), merged_groups


def build_effort_ops(base: str, has_xhigh: bool) -> list[dict[str, Any]]:
    """Build the 5 param_override operations for a merged effort model."""
    top = "xhigh" if has_xhigh else "high"
    return [
        {
            "path": "model",
            "mode": "set",
            "value": f"{base}-low",
            "conditions": [
                {"path": "original_model", "mode": "full", "value": base},
            ],
        },
        {
            "path": "model",
            "mode": "set",
            "value": f"{base}-medium",
            "logic": "AND",
            "conditions": [
                {"path": "original_model", "mode": "full", "value": base},
                {"path": "reasoning_effort", "mode": "full", "value": "medium"},
            ],
        },
        {
            "path": "model",
            "mode": "set",
            "value": f"{base}-high",
            "logic": "AND",
            "conditions": [
                {"path": "original_model", "mode": "full", "value": base},
                {"path": "reasoning_effort", "mode": "full", "value": "high"},
            ],
        },
        {
            "path": "model",
            "mode": "set",
            "value": f"{base}-{top}",
            "logic": "AND",
            "conditions": [
                {"path": "original_model", "mode": "full", "value": base},
                {"path": "reasoning_effort", "mode": "full", "value": "xhigh"},
            ],
        },
        {
            "path": "model",
            "mode": "set",
            "value": f"{base}-{top}",
            "logic": "AND",
            "conditions": [
                {"path": "original_model", "mode": "full", "value": base},
                {"path": "reasoning_effort", "mode": "full", "value": "max"},
            ],
        },
    ]


def _op_original_model(op: dict[str, Any]) -> str | None:
    for cond in op.get("conditions") or []:
        if cond.get("path") == "original_model" and cond.get("mode") == "full":
            val = cond.get("value")
            if isinstance(val, str):
                return val
    return None


def compute_channel_update(
    existing_models_csv: str,
    existing_param_override: str | None,
    upstream_models: list[str],
    exclude_models: set[str] | None = None,
) -> tuple[list[str], list[dict[str, Any]], list[str], list[str]]:
    """Compute additive update for channel models and param_override operations.

    Returns (updated_models, updated_ops, added_models, updated_override_bases).
    """
    existing_models = [m.strip() for m in (existing_models_csv or "").split(",") if m.strip()]
    existing_set = set(existing_models)

    desired_models, merged_groups = group_upstream_models(upstream_models, exclude_models)
    added_models = [m for m in desired_models if m not in existing_set]
    updated_models = sorted(existing_set | set(desired_models))

    po = json.loads(existing_param_override) if existing_param_override else {}
    existing_ops: list[dict[str, Any]] = list(po.get("operations") or [])

    updated_ops = list(existing_ops)
    updated_override_bases: list[str] = []

    for base in sorted(merged_groups.keys()):
        target_ops = build_effort_ops(base, has_xhigh=("xhigh" in merged_groups[base]))
        current_base_ops = [op for op in updated_ops if _op_original_model(op) == base]
        if current_base_ops == target_ops:
            continue
        # Remove any outdated ops for this base and append the canonical 5 ops
        updated_ops = [op for op in updated_ops if _op_original_model(op) != base]
        updated_ops.extend(target_ops)
        updated_override_bases.append(base)

    return updated_models, updated_ops, added_models, updated_override_bases


def _http_json(
    url: str,
    method: str = "GET",
    headers: dict[str, str] | None = None,
    body: dict[str, Any] | None = None,
    timeout: int = 15,
) -> dict[str, Any]:
    data = json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else None
    req_headers = dict(headers or {})
    if data is not None:
        req_headers.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url, data=data, headers=req_headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def main() -> int:
    cliproxy_url = os.environ.get("CLIPROXY_URL", "http://cli-proxy-api:8317").rstrip("/")
    newapi_url = os.environ.get("NEWAPI_URL", "http://new-api:3000").rstrip("/")
    channel_id = int(os.environ.get("CHANNEL_ID", "1"))
    newapi_user = os.environ.get("NEWAPI_USERNAME", "root")
    cliproxy_cfg_path = os.environ.get("CLIPROXY_CONFIG_FILE", "/run/secrets/cli_proxy_api_config")
    newapi_pw_path = os.environ.get("NEWAPI_PASSWORD_FILE", "/run/secrets/new_api_root_password")
    exclude_raw = os.environ.get("EXCLUDE_MODELS", "qwen4-35b-a3b")
    exclude_models = {m.strip() for m in exclude_raw.split(",") if m.strip()}
    dry_run = os.environ.get("DRY_RUN", "").lower() in ("1", "true", "yes")

    with open(cliproxy_cfg_path, encoding="utf-8") as f:
        cliproxy_key = parse_cliproxy_api_key(f.read())
    with open(newapi_pw_path, encoding="utf-8") as f:
        newapi_pw = f.read().strip()

    upstream_resp = _http_json(
        f"{cliproxy_url}/v1/models",
        headers={"Authorization": f"Bearer {cliproxy_key}"},
    )
    upstream_models = [item["id"] for item in upstream_resp.get("data", []) if "id" in item]
    if not upstream_models:
        print("[sync] upstream returned 0 models; aborting to avoid bad state", file=sys.stderr)
        return 1

    login_resp = _http_json(
        f"{newapi_url}/api/user/login",
        method="POST",
        body={"username": newapi_user, "password": newapi_pw},
    )
    if not login_resp.get("success"):
        print(f"[sync] new-api login failed: {login_resp.get('message')}", file=sys.stderr)
        return 1

    login_data = login_resp["data"]
    auth_headers = {
        "Authorization": f"Bearer {login_data['access_token']}",
        "New-Api-User": str(login_data["user"]["id"]),
    }

    try:
        ch_resp = _http_json(f"{newapi_url}/api/channel/{channel_id}", headers=auth_headers)
        if not ch_resp.get("success"):
            print(f"[sync] get channel {channel_id} failed: {ch_resp.get('message')}", file=sys.stderr)
            return 1

        ch = ch_resp["data"]
        updated_models, updated_ops, added_models, updated_bases = compute_channel_update(
            existing_models_csv=ch.get("models") or "",
            existing_param_override=ch.get("param_override"),
            upstream_models=upstream_models,
            exclude_models=exclude_models,
        )

        if not added_models and not updated_bases:
            print(f"[sync] channel {channel_id} up to date ({len(updated_models)} models)")
            return 0

        print(
            f"[sync] channel {channel_id} diff: "
            f"+{len(added_models)} models {added_models}, "
            f"updated param_override for {updated_bases}"
        )

        if dry_run:
            print("[sync] DRY_RUN=1; skipping PUT /api/channel/")
            return 0

        po = json.loads(ch["param_override"]) if ch.get("param_override") else {}
        po["operations"] = updated_ops

        payload = {
            "id": ch["id"],
            "models": ",".join(updated_models),
            "param_override": json.dumps(po, ensure_ascii=False),
        }

        put_resp = _http_json(
            f"{newapi_url}/api/channel/",
            method="PUT",
            headers=auth_headers,
            body=payload,
        )
        if not put_resp.get("success"):
            print(f"[sync] PUT /api/channel/ failed: {put_resp.get('message')}", file=sys.stderr)
            return 1

        print(f"[sync] channel {channel_id} updated ({len(updated_models)} models)")
        return 0
    finally:
        # Unrevoked sessions last 30 days and count toward the per-user login limit.
        # The logout route rejects requests whose Origin does not match the host.
        try:
            _http_json(
                f"{newapi_url}/api/user/auth/logout",
                method="POST",
                headers={**auth_headers, "Origin": newapi_url},
            )
        except Exception as exc:
            print(f"[sync] new-api logout failed: {exc}", file=sys.stderr)


if __name__ == "__main__":
    sys.exit(main())
