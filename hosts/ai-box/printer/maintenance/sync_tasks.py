"""Makes the printer's maintenance tasks in Bambuddy match the declared ones (./default.nix).

Usage: sync_tasks.py <Bambuddy's API URL> <printer serial> <tasks.json>

Tasks are matched by name; a missing one is created, one not declared is left alone, and only
what differs is written. Nothing here records a task as done: that takes a person's word.
"""

import json
import sys
import urllib.request
from pathlib import Path

type Row = dict[str, str | float | bool | None]


def call(method: str, url: str, body: Row | None = None) -> bytes:
    data = None if body is None else json.dumps(body).encode()
    headers = {"Content-Type": "application/json"}
    request = urllib.request.Request(url, data, headers, method=method)
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def sync(api: str, serial: str, tasks: dict[str, dict[str, Row]]) -> None:
    def write(method: str, path: str, body: Row) -> Row:
        print(method, path, body)
        row: Row = json.loads(call(method, f"{api}/maintenance/{path}", body))
        return row

    printers: list[Row] = json.loads(call("GET", f"{api}/printers/"))
    printer = next((p["id"] for p in printers if p["serial_number"] == serial), None)
    if printer is None:
        sys.exit(f"Bambuddy has no printer {serial} yet")
    # A task is a type (name, guide), shared by all printers, and an item: that type on one printer.
    types: list[Row] = json.loads(call("GET", f"{api}/maintenance/types"))
    url = f"{api}/maintenance/printers/{printer}"
    items: list[Row] = json.loads(call("GET", url))["maintenance_items"]
    type_named = {t["name"]: t for t in types}
    item_of = {i["maintenance_type_id"]: i for i in items}
    for name, task in tasks.items():
        about, due = task["about"], task["due"]
        kind = type_named.get(name) or write("POST", "types", {"name": name, **about})
        if not about.items() <= kind.items():
            write("PATCH", f"types/{kind['id']}", about)
        item = item_of.get(kind["id"]) or write(
            "POST", f"printers/{printer}/assign/{kind['id']}", {}
        )
        # An item just assigned has no interval_hours yet, so it is always set.
        if not due.items() <= item.items():
            want: Row = {
                "custom_interval_hours": due["interval_hours"],
                "custom_interval_type": due["interval_type"],
                "enabled": due["enabled"],
            }
            write("PATCH", f"items/{item['id']}", want)


if __name__ == "__main__":
    sync(sys.argv[1], sys.argv[2], json.loads(Path(sys.argv[3]).read_text()))
