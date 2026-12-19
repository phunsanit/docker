#!/usr/bin/env python3
import argparse
import base64
import html
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta

# ==============================================================================
# CONFIGURATION & ENVIRONMENT SETUP (RELATIVE TO BASE_DIR)
# ==============================================================================
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
BASE_DIR = os.path.abspath(os.path.join(SCRIPT_DIR, "..", ".."))

ENV_PATH = os.path.join(BASE_DIR, ".env")
LOG_DIR = os.path.join(BASE_DIR, "var", "logs", "wp")
SUCCESS_LOG_PATH = os.path.join(LOG_DIR, "wp_loop_post_update_success.log")
ERROR_LOG_PATH = os.path.join(LOG_DIR, "wp_loop_post_update_error.log")


def load_env_file(filepath):
    if not os.path.exists(filepath):
        return
    with open(filepath, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip()
            if (val.startswith('"') and val.endswith('"')) or (
                val.startswith("'") and val.endswith("'")
            ):
                val = val[1:-1]
            os.environ[key] = val


load_env_file(ENV_PATH)

raw_url = (
    os.getenv("WP_URL")
    or os.getenv("WP_SITE_URL")
    or os.getenv("WP_HOME")
    or "http://app_pitt.plusmagi.internal"
)
if not raw_url.startswith("http://") and not raw_url.startswith("https://"):
    raw_url = f"http://{raw_url}"
WP_SITE_URL = raw_url.rstrip("/")

WP_APP_PASSWORD = (
    os.getenv("WP_APPLICATION_PASSWORD")
    or os.getenv("WP_APP_PASSWORD")
    or os.getenv("WP_APP_PASS")
    or ""
).strip()

CANDIDATE_USERS = []
for u in [
    os.getenv("WP_APPLICATION_USER"),
    os.getenv("WP_ADMIN_USER"),
    os.getenv("WP_USER"),
    "phunsanit",
    "pitt",
]:
    if u and u.strip() and u.strip() not in CANDIDATE_USERS:
        CANDIDATE_USERS.append(u.strip())

WP_USERNAME = CANDIDATE_USERS[0] if CANDIDATE_USERS else "phunsanit"
OLLAMA_URL = os.getenv("OLLAMA_URL", "http://localhost:11434/api/generate")
DEFAULT_OLLAMA_MODEL = os.getenv("OLLAMA_MODEL", "gemma4:latest")
WP_API_PER_PAGE = 20

VALID_WP_STATUSES = {
    "publish",
    "future",
    "draft",
    "pending",
    "private",
    "trash",
    "auto-draft",
    "any",
}

SCHEMA_QUERY_PARAMS = {
    "status": "status",
    "slug": "slug",
    "author": "author",
    "author_exclude": "author_exclude",
    "categories": "categories",
    "categories_exclude": "categories_exclude",
    "tags": "tags",
    "tags_exclude": "tags_exclude",
    "after": "after",
    "before": "before",
    "modified_after": "modified_after",
    "modified_before": "modified_before",
    "search": "search",
    "search_columns": "search_columns",
    "sticky": "sticky",
    "tax_relation": "tax_relation",
    "include": "include",
    "exclude": "exclude",
}

USED_DATES_SET = set()
GLOBAL_MIN_DATE = datetime(2003, 8, 4, 7, 0, 0)

# ==============================================================================
# STDLIB HTTP CLIENT (ZERO EXTERNAL DEPENDENCIES)
# ==============================================================================


class HttpResponse:
    def __init__(self, status_code, text):
        self.status_code = status_code
        self.text = text

    def json(self):
        return json.loads(self.text)


def build_basic_auth_header(username, password):
    token = base64.b64encode(f"{username}:{password}".encode("utf-8")).decode("ascii")
    return f"Basic {token}"


def http_request(
    method,
    url,
    params=None,
    payload=None,
    auth=None,
    timeout=30,
    max_retries=3,
    backoff_factor=1.0,
):
    if params:
        clean_params = {
            k: v for k, v in params.items() if v is not None and str(v) != ""
        }
        if clean_params:
            sep = "&" if "?" in url else "?"
            url = f"{url}{sep}{urllib.parse.urlencode(clean_params)}"

    body_bytes = None
    if payload is not None:
        body_bytes = json.dumps(payload, ensure_ascii=False).encode("utf-8")

    headers = {
        "Content-Type": "application/json; charset=utf-8",
        "Accept": "application/json",
        "User-Agent": "Mozilla/5.0 WP-Loop-Engine/3.7-stdlib",
    }
    if auth and len(auth) == 2:
        headers["Authorization"] = build_basic_auth_header(auth[0], auth[1])

    retryable_codes = {500, 502, 503, 504}

    for attempt in range(max_retries + 1):
        req = urllib.request.Request(url, data=body_bytes, headers=headers, method=method.upper())
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                status = resp.getcode()
                raw = resp.read().decode("utf-8", errors="replace")
                return HttpResponse(status, raw)
        except urllib.error.HTTPError as e:
            status = e.code
            try:
                raw = e.read().decode("utf-8", errors="replace")
            except Exception:
                raw = str(e)
            if status in retryable_codes and attempt < max_retries:
                time.sleep(backoff_factor * (2 ** attempt))
                continue
            return HttpResponse(status, raw)
        except (urllib.error.URLError, TimeoutError, OSError) as e:
            if attempt < max_retries:
                time.sleep(backoff_factor * (2 ** attempt))
                continue
            raise RuntimeError(f"HTTP {method.upper()} {url} failed: {e}") from e


# ==============================================================================
# HELPERS & LOGGING
# ==============================================================================


def write_log(path, line):
    try:
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        with open(path, "a", encoding="utf-8") as f:
            f.write(line)
    except Exception as e:
        print(f"Warning: failed to write log {path}: {e}", flush=True)


def write_failed_log(post_id, title, reason):
    ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    clean_title = html.unescape(title or "")
    write_log(
        ERROR_LOG_PATH,
        f"[{ts}] FAIL | Post ID: {post_id} | Title: {clean_title} | Reason: {reason}\n",
    )


def write_success_log(post_id, title, action, details=""):
    ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    clean_title = html.unescape(title or "")
    detail_str = f" | Details: {details}" if details else ""
    write_log(
        SUCCESS_LOG_PATH,
        f"[{ts}] SUCCESS | Post ID: {post_id} | Title: {clean_title} | Action: {action}{detail_str}\n",
    )


def normalize_status_filter(status_arg=None, draft_only=False, mode="fill-empty"):
    raw = (status_arg or "").strip().lower()
    if not raw and draft_only:
        raw = "draft"
    if raw:
        if raw == "any":
            return "any"
        parts = [p.strip() for p in raw.split(",") if p.strip()]
        valid = [p for p in parts if p in VALID_WP_STATUSES]
        invalid = [p for p in parts if p not in VALID_WP_STATUSES]
        if invalid:
            print(f"Skip unsupported WP statuses: {', '.join(invalid)}", flush=True)
        if valid:
            return ",".join(dict.fromkeys(valid))
    return "publish,draft,auto-draft,future" if mode == "fill-empty" else "publish,draft,future"


def apply_wp_schema_query_filters(params, schema_filters):
    if not schema_filters:
        return params
    for arg_key, wp_param in SCHEMA_QUERY_PARAMS.items():
        if wp_param == "status":
            continue
        val = schema_filters.get(arg_key)
        if val is not None and str(val).strip() != "":
            params[wp_param] = str(val).strip()
    return params


def matches_post_schema_filters(post, schema_filters):
    if not schema_filters:
        return True
    title_filter = (schema_filters.get("title") or "").strip().lower()
    if title_filter:
        post_title = html.unescape(post.get("title", {}).get("rendered", "") or "").lower()
        if title_filter not in post_title:
            return False
    content_filter = (schema_filters.get("content_contains") or "").strip().lower()
    if content_filter:
        raw_cnt = post.get("content", {}).get("raw", "") or post.get("content", {}).get("rendered", "") or ""
        clean_cnt = re.sub(r"<[^>]*>", " ", html.unescape(raw_cnt)).lower()
        if content_filter not in clean_cnt:
            return False
    post_format_filter = (schema_filters.get("format") or "").strip().lower()
    if post_format_filter:
        post_fmt = (post.get("format") or "standard").strip().lower()
        if post_fmt != post_format_filter:
            return False
    return True


def verify_wp_connection():
    global WP_USERNAME
    me_url = f"{WP_SITE_URL}/wp-json/wp/v2/users/me"
    if not WP_APP_PASSWORD:
        print("Error: WP_APPLICATION_PASSWORD is missing in .env", flush=True)
        return False

    for user in CANDIDATE_USERS:
        try:
            res = http_request(
                "GET",
                me_url,
                auth=(user, WP_APP_PASSWORD),
                timeout=20,
            )
            if res.status_code == 200:
                info = res.json()
                WP_USERNAME = user
                print(f"Authenticated as '{WP_USERNAME}' (ID: {info.get('id')})", flush=True)
                return True
            print(f"User '{user}': HTTP {res.status_code}", flush=True)
        except Exception as e:
            print(f"Connection error for '{user}': {e}", flush=True)
    return False


def detect_article_technology(title, tags=None, cats=None, content=""):
    title_text = (title or "").lower()
    tax_text = f"{' '.join(tags or [])} {' '.join(cats or [])}".lower()
    header_text = f"{title_text} {tax_text}".strip()
    body_text = (content or "")[:2000].lower()

    header_rules = [
        ("php", "PHP", r"\b(php|laravel|composer|wp-cli|php extension)\b"),
        ("python", "Python", r"\b(python|pip|pytest|fastapi)\b"),
        ("javascript", "JavaScript / TypeScript", r"\b(javascript|typescript|node|npm|vue|react)\b"),
        ("sql", "SQL / Database", r"\b(postgres|postgresql|psql|sql server|tsql|snowflake|bigquery|oracle|mariadb|mysql)\b"),
        ("bash", "Linux / Shell / Homebrew", r"\b(brew|homebrew|nginx|docker|kubernetes|bash|zsh|ubuntu|macos)\b"),
    ]

    for lang, dialect, pattern in header_rules:
        if re.search(pattern, header_text):
            return {"lang": lang, "dialect": dialect, "domain": "tech"}

    if re.search(r"(?<![a-z0-9_])wp_[a-z0-9_]+|\bSELECT\s+.+\s+FROM\b", content or "", re.I):
        return {"lang": "sql", "dialect": "MySQL 8.0+ / MariaDB", "domain": "tech"}
    if re.search(r"\b(brew|homebrew|docker compose|systemctl|apt install)\b", body_text):
        return {"lang": "bash", "dialect": "Linux / Docker / Nginx", "domain": "tech"}

    return {"lang": "text", "dialect": "General", "domain": "general"}


def fetch_posts(status_filter, per_page=WP_API_PER_PAGE, max_pages=5, schema_filters=None):
    posts = []
    page = 1
    while page <= max_pages:
        url = f"{WP_SITE_URL}/wp-json/wp/v2/posts"
        params = {
            "status": status_filter,
            "per_page": per_page,
            "page": page,
            "context": "edit",
        }
        apply_wp_schema_query_filters(params, schema_filters)
        res = http_request(
            "GET",
            url,
            params=params,
            auth=(WP_USERNAME, WP_APP_PASSWORD),
            timeout=30,
        )
        if res.status_code != 200:
            break
        batch = res.json()
        if not batch:
            break
        for p in batch:
            if matches_post_schema_filters(p, schema_filters):
                posts.append(p)
        if len(batch) < per_page:
            break
        page += 1
    return posts


def next_available_date(start_dt=None):
    cur = start_dt or datetime.now()
    while cur >= GLOBAL_MIN_DATE:
        key = cur.strftime("%Y-%m-%d")
        if key not in USED_DATES_SET:
            USED_DATES_SET.add(key)
            return cur.strftime("%Y-%m-%dT%H:%M:%S")
        cur -= timedelta(days=1)
    return cur.strftime("%Y-%m-%dT%H:%M:%S")


def call_ollama_summary(title, raw_text, model):
    prompt = (
        "Summarize this article concisely in Thai (2-3 sentences) for metadata audit:\n"
        f"Title: {title}\n"
        f"Content: {raw_text[:1500]}"
    )
    res = http_request(
        "POST",
        OLLAMA_URL,
        payload={"model": model, "prompt": prompt, "stream": False},
        timeout=60,
    )
    if res.status_code == 200:
        return (res.json().get("response") or "").strip()
    return ""


def parse_args():
    parser = argparse.ArgumentParser(description="WordPress post audit & loop updater")
    parser.add_argument("--status", default="publish,draft", help="WP post status filter")
    parser.add_argument("--limit", type=int, default=5, help="Max posts to inspect/process")
    parser.add_argument("--model", default=DEFAULT_OLLAMA_MODEL, help="Ollama model name")
    parser.add_argument("--use-ollama", action="store_true", help="Request summary from Ollama")
    parser.add_argument("--dry-run", action="store_true", help="Inspect only, do not write logs/updates")
    parser.add_argument("--slug", default="", help="Filter by slug")
    parser.add_argument("--search", default="", help="Filter by search query")
    return parser.parse_args()


def main():
    args = parse_args()
    status_filter = normalize_status_filter(args.status)

    print(f"Base dir : {BASE_DIR}", flush=True)
    print(f"Site URL : {WP_SITE_URL}", flush=True)
    print(f"Status   : {status_filter} | Dry-run: {args.dry_run}", flush=True)

    if not verify_wp_connection():
        sys.exit(1)

    schema_filters = {"slug": args.slug, "search": args.search}
    posts = fetch_posts(
        status_filter=status_filter,
        per_page=min(max(args.limit, 1), 100),
        max_pages=1,
        schema_filters=schema_filters,
    )
    print(f"Fetched  : {len(posts)} post(s)", flush=True)

    processed = 0
    for post in posts[: args.limit]:
        pid = post.get("id")
        title = html.unescape(post.get("title", {}).get("rendered", "") or "")
        raw_content = post.get("content", {}).get("raw", "") or post.get("content", {}).get("rendered", "") or ""
        plain_text = re.sub(r"<[^>]*>", " ", html.unescape(raw_content))
        tech = detect_article_technology(title, content=plain_text)

        summary = ""
        if args.use_ollama:
            try:
                summary = call_ollama_summary(title, plain_text, args.model)
            except Exception as e:
                print(f"Ollama error on post {pid}: {e}", flush=True)

        print(f" - [{pid}] {title} | lang={tech['lang']} | summary_len={len(summary)}", flush=True)
        if not args.dry_run:
            write_success_log(pid, title, "audited", f"lang={tech['lang']}")
        processed += 1
        time.sleep(0.1)

    print(f"Done. Audited {processed} post(s). Logs -> {LOG_DIR}", flush=True)


if __name__ == "__main__":
    main()
