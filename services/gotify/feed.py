"""Gotify messages as an RSS feed, e.g. for Tiny Tiny RSS. Standard library only.

Serves the newest 100 messages at /rss/FEED_TOKEN; every other address gives 404.
Each item is titled "application: title", so you see which server or app sent it.
"""
import html, json, os, re, urllib.request
from datetime import datetime
from email.utils import format_datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

E = os.environ
GOTIFY = E.get("GOTIFY_INTERNAL", "http://gotify").rstrip("/")
PUBLIC = E.get("URL", GOTIFY).rstrip("/")
TOKEN = E.get("GOTIFY_CLIENT_TOKEN", "")
PATH = "/rss/" + E["FEED_TOKEN"]


def get(path):
    req = urllib.request.Request(GOTIFY + path, headers={"X-Gotify-Key": TOKEN})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.load(r)


def date(text):
    # Gotify gives nanoseconds, Python reads at most microseconds
    text = re.sub(r"(\.\d{6})\d+", r"\1", text).replace("Z", "+00:00")
    return datetime.fromisoformat(text)


def feed():
    apps = {a["id"]: a["name"] for a in get("/application")}
    items = []
    for m in get("/message?limit=100")["messages"]:
        body = "<p>" + html.escape(m["message"]).replace("\n", "<br>") + "</p>"
        items.append(
            "<item>"
            f"<title>{html.escape(apps.get(m['appid'], 'Gotify') + ': ' + m['title'])}</title>"
            f"<link>{html.escape(PUBLIC)}/#/messages/{m['appid']}</link>"
            f'<guid isPermaLink="false">gotify-{m["id"]}</guid>'
            f"<pubDate>{format_datetime(date(m['date']))}</pubDate>"
            f"<description>{html.escape(body)}</description>"
            "</item>")
    return ('<?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel>'
            f"<title>Gotify</title><link>{html.escape(PUBLIC)}</link>"
            "<description>Messages of the servers and apps</description>"
            + "".join(items) + "</channel></rss>")


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.split("?")[0] != PATH:
            self.send_error(404)
            return
        try:
            body = feed().encode()
        except Exception as err:
            print("gotify:", repr(err), flush=True)
            self.send_error(502)
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/rss+xml; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):  # the address contains the secret
        pass


if __name__ == "__main__":
    if not TOKEN:
        raise SystemExit("set GOTIFY_CLIENT_TOKEN (Gotify > Clients) in .env")
    ThreadingHTTPServer(("", 8080), Handler).serve_forever()
