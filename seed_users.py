"""Permanent seed users, recreated on every startup if missing.

Hosts without a persistent volume (e.g. Shiprr) wipe spider_state.json on
redeploy, which used to delete the panel users and rotate the web-proxy
secret whenever an env var such as SPIDER_WEBPROXY_SPONSOR_TAG changed.
These two users are therefore seeded on startup with stable credentials:

* ``public`` -- VLESS/SS/Trojan/VMess, unlimited traffic, 200 concurrent
  connections, 25 Mbps.
* ``public-webproxy`` -- Telegram web proxy with a stable secret, same limits.

Credentials can be overridden with SPIDER_SEED_PUBLIC_UUID /
SPIDER_SEED_WEBPROXY_SECRET / SPIDER_SEED_WEBPROXY_UUID; the hardcoded
defaults below are used when those are unset. Set SPIDER_SEED_USERS=0 to
disable seeding entirely.

Like tm.py/relays.py this module never imports main at import time; the
import happens inside ensure_seed_users() to avoid a cycle.
"""

import hashlib
import logging
import os
import uuid
from datetime import datetime, timezone

logger = logging.getLogger("Spider-Gateway")

_DEFAULT_PUBLIC_UUID = "5b94fdbe-1b4b-4786-8c45-413113568926"
_DEFAULT_WEBPROXY_SECRET = "3718245b7c64adff1af868cda98ff6e7"
_DEFAULT_WEBPROXY_HOST = "public.danhiil.kz.ci"


def _env(name, default):
    return (os.getenv(name) or "").strip() or default


def _stable_id(username):
    return hashlib.sha256(f"spiderpanel-seed:{username}".encode()).hexdigest()[:12]


async def ensure_seed_users():
    if (os.getenv("SPIDER_SEED_USERS") or "").strip().lower() in ("0", "false", "no", "off"):
        return
    import main as m

    public_uuid = _env("SPIDER_SEED_PUBLIC_UUID", _DEFAULT_PUBLIC_UUID)
    webproxy_secret = _env("SPIDER_SEED_WEBPROXY_SECRET", _DEFAULT_WEBPROXY_SECRET)
    webproxy_uuid = _env(
        "SPIDER_SEED_WEBPROXY_UUID",
        str(uuid.uuid5(uuid.NAMESPACE_URL, f"spiderpanel:public-webproxy:{webproxy_secret}")),
    )
    default_iid = m.find_default_tls_ws_inbound_id() or "default"
    # The web-proxy bridge capability is HMAC-bound to the canonical host
    # (SETTINGS["domain"]). A state wipe resets that to the platform domain,
    # so existing t.me/webproxy links for the public host are rejected
    # (bridge requests redirect to /login). Seed the host back.
    webproxy_host = _env("SPIDER_SEED_WEBPROXY_HOST", _env("SPIDER_PANEL_PUBLIC_DOMAIN", _DEFAULT_WEBPROXY_HOST)).lower()
    domain_changed = False
    if webproxy_host and (str(m.SETTINGS.get("domain") or "").strip().lower() != webproxy_host or m.SETTINGS.get("domain_source") != "manual"):
        m.SETTINGS["domain"] = webproxy_host
        m.SETTINGS["domain_source"] = "manual"; m.PUBLIC_ENDPOINT.update({"host": webproxy_host, "source": "manual", "ready": True, "last_error": ""}); m.CONFIG["host"] = webproxy_host
        domain_changed = True
        logger.info("seed panel domain restored: %s", webproxy_host)
    _wp_ib = m.INBOUNDS.get(m.WEB_PROXY_INBOUND_ID)
    if webproxy_host and isinstance(_wp_ib, dict) and _wp_ib.get("domain") != webproxy_host:
        _wp_ib["domain"] = webproxy_host
        domain_changed = True
    specs = [
        {
            "username": "public",
            "config_uuid": public_uuid,
            "inbound_ids": [default_iid, "relay_shadowsocks", "relay_trojan", "relay_vmess"],
            "webproxy_secret": None,
        },
        {
            "username": "public-webproxy",
            "config_uuid": webproxy_uuid,
            "inbound_ids": [m.WEB_PROXY_INBOUND_ID],
            "webproxy_secret": webproxy_secret,
        },
    ]
    changed = domain_changed
    async with m.USERS_LOCK:
        for spec in specs:
            uid = None
            user = None
            for existing_id, existing in m.USERS.items():
                if (
                    str(existing.get("username") or "").strip().lower() == spec["username"]
                    or str(existing.get("config_uuid") or "") == spec["config_uuid"]
                    or (spec["webproxy_secret"] and existing.get("webproxy_secret") == spec["webproxy_secret"])
                ):
                    uid, user = existing_id, existing
                    break
            if user is None:
                uid = _stable_id(spec["username"])
                if uid in m.USERS:
                    uid = m.generate_short_id()
                user = {
                    "id": uid,
                    "traffic_used_bytes": 0,
                    "created_at": datetime.now(timezone.utc).isoformat(),
                    "sni": "",
                    "server": "",
                    "proxy_ips": [],
                    "proxy_ip_enabled": False,
                    "custom_ip_type": "",
                    "note": "Seeded public user (recreated on startup if missing)",
                }
                m.USERS[uid] = user
                changed = True
                logger.info("seed user created: %s", spec["username"])
            enforced = {
                "id": uid,
                "username": spec["username"],
                "config_uuid": spec["config_uuid"],
                "protocol": "vless",
                "inbound_id": spec["inbound_ids"][0],
                "inbound_ids": list(spec["inbound_ids"]),
                "traffic_limit_bytes": 0,
                "expire_at": None,
                "expire_days": 0,
                "status": "active",
                "is_active": True,
                "path": f"/ws/{spec['config_uuid']}",
                "transport_type": "ws",
                "concurrent_connections": 200,
                "max_ip_per_user": 200,
                "speed_limit_mbps": 25,
                "seeded": True,
            }
            if spec["webproxy_secret"]:
                enforced["webproxy_secret"] = spec["webproxy_secret"]
            for key, value in enforced.items():
                if user.get(key) != value:
                    user[key] = value
                    changed = True
            if spec["webproxy_secret"]:
                bucket = m.WEB_PROXY_SECRETS.setdefault(m.WEB_PROXY_INBOUND_ID, {})
                if bucket.get(uid) != spec["webproxy_secret"]:
                    bucket[uid] = spec["webproxy_secret"]
                    changed = True
        if changed:
            m._migrate_user_links()
            m._rebuild_path_index()
    if changed:
        await m.save_state()
        logger.info(
            "seed users ensured: public uuid=%s, public-webproxy secret=...%s",
            public_uuid,
            webproxy_secret[-4:],
        )
    try:
        await m._sync_webproxy_sponsor_engine()
    except Exception as exc:
        logger.warning("seed users: sponsor engine sync failed: %s", exc)
