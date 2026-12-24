"""Check local guide links against the pages emitted by gleam docs build."""
from html.parser import HTMLParser
from pathlib import Path
import tomllib
from urllib.parse import unquote, urlsplit


class Page(HTMLParser):
    def __init__(self, path):
        super().__init__()
        self.targets = set()
        self.links = []
        self.feed(path.read_text(encoding="utf-8"))
        self.close()

    def handle_starttag(self, tag, attrs):
        fields = dict(attrs)
        if fields.get("id"):
            self.targets.add(fields["id"])
        if tag == "a" and fields.get("href"):
            self.links.append(fields["href"])


def find_broken_links(root, path, pages):
    for href in pages[path].links:
        link = urlsplit(href)
        if link.scheme or link.netloc:
            continue
        target = (path.parent / unquote(link.path)).resolve() if link.path else path
        if link.path.endswith("/"):
            target = (target / "index.html").resolve()
        if not target.is_relative_to(root) or not target.is_file():
            yield href
        elif link.fragment:
            if target not in pages:
                pages[target] = Page(target)
            if unquote(link.fragment) not in pages[target].targets:
                yield href


def main():
    with Path("gleam.toml").open("rb") as source:
        package = tomllib.load(source)
    root = (Path("build/dev/docs") / package["name"]).resolve()
    guides = [(root / item["path"]).resolve() for item in package["documentation"]["pages"]]
    pages = {path: Page(path) for path in guides}
    failures = [
        f"{path.relative_to(root)} -> {link}"
        for path in guides
        for link in find_broken_links(root, path, pages)
    ]
    if failures:
        raise SystemExit("Broken local guide links\n" + "\n".join(failures))
    print("Verified local links and section targets in the rendered guides")


if __name__ == "__main__":
    main()
