"""Creates a Deck card for every Nextcloud note that contains a tag such as #todo.

Each note and tag gives one card. The note itself is never changed, and later
edits of the note do not change the card. Standard library only.
"""
import base64, json, os, re, sys, time, urllib.error, urllib.request

E = os.environ
STATE = E.get("STATE_FILE", "/state/done.json")
EVERY = 120    # seconds between checks
QUIET = 60     # a note must be untouched this long, so half-typed notes wait


def log(*a):
    print(time.strftime("%F %T"), *a, flush=True)


def call(path, body=None, headers=None):
    auth = base64.b64encode(f"{E['NC_USER']}:{E['NC_APP_PASSWORD']}".encode()).decode()
    req = urllib.request.Request(
        E["NC_URL"].rstrip("/") + "/index.php/apps/" + path,
        json.dumps(body).encode() if body is not None else None,
        {"Authorization": "Basic " + auth, "OCS-APIRequest": "true", "Accept": "application/json",
         "Content-Type": "application/json", **(headers or {})})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r), r.headers.get("ETag")


def tag_pattern(tag):
    return re.compile(r"(?<!\S)#" + re.escape(tag) + r"(?![\w-])", re.I)


def find_list(target):
    """'Board' or 'Board/List' -> (board id, list id)"""
    board, _, wanted = target.partition("/")
    boards, _ = call("deck/api/v1.0/boards")
    match = [b for b in boards if b["title"].lower() == board.strip().lower()
             and not b.get("archived") and not b.get("deletedAt")]
    if not match:
        raise LookupError(f"no Deck board called {board!r}")
    stacks, _ = call(f"deck/api/v1.0/boards/{match[0]['id']}/stacks")
    stacks = sorted((s for s in stacks if not s.get("deletedAt")), key=lambda s: s["order"])
    if wanted:
        stacks = [s for s in stacks if s["title"].lower() == wanted.strip().lower()]
    if not stacks:
        raise LookupError(f"board {board!r} has no list {wanted or 'at all'!r}")
    return match[0]["id"], stacks[0]["id"]


def make_card(note, pattern, target):
    board, stack = find_list(target)
    text = pattern.sub("", note["content"])
    lines = [re.sub(r"^[\s#>*+-]*(\[[ xX]?\])?\s*", "", line).strip() for line in text.splitlines()]
    title = next((line for line in lines if line), "") or pattern.sub("", note["title"]).strip() or "Note"
    link = f"{E['NC_URL'].rstrip('/')}/index.php/apps/notes/note/{note['id']}"
    call(f"deck/api/v1.0/boards/{board}/stacks/{stack}/cards", {
        "title": title[:250], "type": "plain", "order": 0,
        "description": f"{text.strip()}\n\n[Open note]({link})"})
    log(f"card created on {target}: {title[:60]}")


def check(tags, done, etag):
    try:
        notes, new_etag = call("notes/api/v1/notes", headers={"If-None-Match": etag} if etag else None)
    except urllib.error.HTTPError as err:
        if err.code == 304:
            return etag
        raise
    complete = True
    for note in notes:
        if note.get("error"):
            complete = False
            continue
        for tag, target in tags.items():
            key = f"{note['id']}#{tag}"
            pattern = tag_pattern(tag)
            if key in done or not pattern.search(note["content"]):
                continue
            if time.time() - note["modified"] < QUIET:
                complete = False
                continue
            try:
                make_card(note, pattern, target)
            except LookupError as err:
                log("skipped:", err)
                complete = False
                continue
            done.append(key)
            with open(STATE + ".new", "w") as f:
                json.dump(done, f)
            os.replace(STATE + ".new", STATE)
    return new_etag if complete else None


def main():
    missing = [k for k in ("NC_URL", "NC_USER", "NC_APP_PASSWORD", "TAGS") if not E.get(k)]
    if missing:
        sys.exit("Fill in .env first: " + ", ".join(missing))
    tags = {}
    for entry in E["TAGS"].split(","):
        tag, _, target = entry.partition("=")
        if not target.strip():
            sys.exit(f"TAGS: {entry!r} needs the form tag=Board")
        tags[tag.strip().lstrip("#").lower()] = target.strip()
    try:
        with open(STATE) as f:
            done = json.load(f)
    except FileNotFoundError:
        done = []
    log("watching for", ", ".join(f"#{t} -> {b}" for t, b in tags.items()))
    etag = None
    while True:
        try:
            etag = check(tags, done, etag)
        except (urllib.error.URLError, OSError, ValueError, KeyError) as err:
            log("failed, trying again:", err)
        if "--once" in sys.argv:
            break
        time.sleep(EVERY)


if __name__ == "__main__":
    main()
