"""The limits part of a usage record, taken from `agentmeter --json`.

Omarchy's collectors ask the vendors directly, with the token from the agent's own login file.
Here Hermes holds the sign-ins, so nothing in this folder opens a credential file. `collect` asks
agentmeter once and hands the answer to every collector in AGENTMETER_LIMITS.
"""

import json
import os
from datetime import datetime, timezone

HELP = "Limits come from Hermes. Sign in there to see them; the token counts below are from this computer."


def _window(raw):
  label = str(raw.get("label") or "Limit")
  resets = raw.get("resets_at")
  return {
    "label": label,
    "title": "Weekly" if label == "Week" else label,
    "percent": min(1.0, max(0.0, float(raw.get("used") or 0) / 100)),
    "resetsAt": datetime.fromtimestamp(resets, timezone.utc).isoformat() if resets else "",
  }


def limits_for(provider_id):
  """Record fields for one Hermes provider (`anthropic`, `openai-codex`)."""
  out = {"limits": [], "tierLabel": "", "usageStatusText": "Limits unavailable", "authHelpText": HELP}
  try:
    snapshot = json.loads(os.environ.get("AGENTMETER_LIMITS") or "{}")
    provider = next(p for p in snapshot.get("providers", []) if p.get("id") == provider_id)
    out["limits"] = [_window(w) for w in provider.get("windows") or []]
    out["tierLabel"] = str(provider.get("plan") or "")
  except (ValueError, TypeError, AttributeError, StopIteration):
    return out
  if out["limits"]:
    out["usageStatusText"] = ""
  return out
