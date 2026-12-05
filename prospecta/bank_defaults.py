"""What a bank created fresh stores: the hybrid architecture out of the box.

`Memory.create_bank` writes these two values into the new row (the INSERT in
db/queries.py), so every path that creates a bank gets them: `prospecta init`,
`prospecta create-bank`, the service, `migrate-bank`, `import hindsight`.

- channel_config: Stage 1, the native Postgres `hybrid_chunk` channel
  (docs/postgres-hybrid.md). It is stored, not implied, so that the row says what the bank runs;
  a bank whose `channel_config` is empty runs the same channel with its defaults
  (channels/registry.py).
- recall_config: Stage 2, the cross-encoder rerank. The model, floor, top_n and
  timeout are not stored: they come from the code defaults and the environment
  (stages.RERANKER_MODEL, PROSPECTA_RERANKER_MODEL), so changing a default reaches
  every bank that does not set its own.

Existing banks are never changed. These constants are used only by that INSERT:
there is no migration that writes them, and the column DEFAULTs of `banks` stay `[]` and `{}`.
Nothing here imports the channel or stage modules (tests validate each value
against them).
"""
from __future__ import annotations

import copy

NEW_BANK_CHANNEL_CONFIG: list[dict] = [
    {"name": "hybrid_chunk", "enabled": True, "weight": 1, "params": {}},
]
NEW_BANK_RECALL_CONFIG: dict = {
    "rerank": {"enabled": True, "stage": "cross_encoder"},
}
BANK_PROFILES: tuple[str, ...] = ("task_domain", "lived_experience", "staging")
DEFAULT_BANK_PROFILE: str = "task_domain"
NEW_BANK_PROFILE_CONFIG: dict = {}

PROFILE_POLICY_DEFAULTS: dict[str, dict] = {
    "task_domain": {
        "recall_allowed": True,
        "auto_retire": True,
    },
    "lived_experience": {
        "recall_allowed": True,
        "auto_retire": False,
    },
    "staging": {
        "recall_allowed": False,
        "auto_retire": True,
    },
}

PROFILE_CONFIG_KEYS: tuple[str, ...] = (
    "recall_allowed",
    "auto_retire",
    "promote_to",
    "retention_days",
    "window",
)


def validate_bank_profile(profile: str) -> str:
    if not isinstance(profile, str) or profile not in BANK_PROFILES:
        raise ValueError(
            f"Invalid bank profile {profile!r}: must be one of {', '.join(BANK_PROFILES)}"
        )
    return profile


def default_profile_config(profile: str) -> dict:
    """Return a fresh copy of the policy defaults for `profile`."""
    validate_bank_profile(profile)
    return copy.deepcopy(PROFILE_POLICY_DEFAULTS[profile])


def validate_profile_config(config: dict, *, profile: str | None = None) -> dict:
    """Validate a `profile_config` dict and return a normalized shallow copy.

    Allowed keys (`PROFILE_CONFIG_KEYS`):
      - `recall_allowed`: bool
      - `auto_retire`: bool (cannot be True for `lived_experience`)
      - `promote_to`: non-empty str (bank_id; optional)
      - `retention_days`: positive int (not bool)
      - `window`: positive int (not bool)
    """
    if not isinstance(config, dict):
        raise ValueError("profile_config must be a dict")
    if profile is not None:
        validate_bank_profile(profile)

    unknown = set(config) - set(PROFILE_CONFIG_KEYS)
    if unknown:
        raise ValueError(
            f"unknown profile_config key(s) {', '.join(sorted(unknown))}; "
            f"known: {', '.join(PROFILE_CONFIG_KEYS)}"
        )

    for bool_key in ("recall_allowed", "auto_retire"):
        if bool_key in config and not isinstance(config[bool_key], bool):
            raise ValueError(f"profile_config.{bool_key} must be a bool")

    if profile == "lived_experience" and config.get("auto_retire") is True:
        raise ValueError("lived_experience banks cannot enable auto_retire")

    if "promote_to" in config:
        val = config["promote_to"]
        if not isinstance(val, str) or not val.strip():
            raise ValueError("profile_config.promote_to must be a non-empty string")

    for int_key in ("retention_days", "window"):
        if int_key in config:
            val = config[int_key]
            if isinstance(val, bool) or not isinstance(val, int) or val <= 0:
                raise ValueError(f"profile_config.{int_key} must be a positive int")

    return dict(config)


def effective_profile_config(profile: str, stored: dict | None = None) -> dict:
    """Merge a bank's `PROFILE_POLICY_DEFAULTS[profile]` with its stored `profile_config`.

    Stored values override defaults, except `lived_experience` always keeps `auto_retire=False`.
    """
    merged = default_profile_config(profile)
    if isinstance(stored, dict):
        merged.update(stored)
    if profile == "lived_experience":
        merged["auto_retire"] = False
    return merged


def new_bank_configs() -> dict:
    """A fresh copy of the two values, keyed by the `banks` column they fill."""
    return {
        "channel_config": copy.deepcopy(NEW_BANK_CHANNEL_CONFIG),
        "recall_config": copy.deepcopy(NEW_BANK_RECALL_CONFIG),
    }
